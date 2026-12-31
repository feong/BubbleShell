import Foundation
import SQLite3

struct SQLiteError: LocalizedError, Equatable {
    let code: Int32
    let message: String
    var errorDescription: String? { message }
}

enum SQLiteValue {
    case integer(Int64)
    case real(Double)
    case text(String)
    case null

    init(_ text: String?) { self = text.map(SQLiteValue.text) ?? .null }
    init(_ number: Double?) { self = number.map(SQLiteValue.real) ?? .null }
    init(_ number: Int64?) { self = number.map(SQLiteValue.integer) ?? .null }
}

/// 查询结果里的一行，只在读取它的闭包里有效。列从 0 数起。
struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }

    func optionalInteger(_ column: Int32) -> Int64? { sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : integer(column) }

    func real(_ column: Int32) -> Double? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
    }

    func text(_ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    func blob(_ column: Int32) -> Data? {
        guard let pointer = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

/// 系统自带 SQLite 的一层薄包装。不是线程安全的，由外面的 actor 保证一次只有一处在用。
final class SQLiteDatabase {
    enum Mode { case readOnly, readWrite }

    private let handle: OpaquePointer

    init(path: String, mode: Mode) throws {
        let flags = mode == .readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        var pointer: OpaquePointer?
        let status = sqlite3_open_v2(path, &pointer, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK, let opened = pointer else {
            let message = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "错误码 \(status)"
            if let pointer { sqlite3_close_v2(pointer) }
            throw SQLiteError(code: status, message: message)
        }
        sqlite3_busy_timeout(opened, 2000)
        handle = opened
    }

    deinit { sqlite3_close_v2(handle) }

    var lastInsertedRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    /// 逐行读取，body 返回 false 就停下。
    func forEach(_ sql: String, _ values: [SQLiteValue] = [], _ body: (SQLiteRow) throws -> Bool) throws {
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &pointer, nil) == SQLITE_OK, let statement = pointer else { throw lastError() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() { try bind(value, to: Int32(offset + 1), in: statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                if try !body(SQLiteRow(statement: statement)) { return }
            case SQLITE_DONE:
                return
            default:
                throw lastError()
            }
        }
    }

    func run(_ sql: String, _ values: [SQLiteValue] = []) throws {
        try forEach(sql, values) { _ in true }
    }

    func all<Value>(_ sql: String, _ values: [SQLiteValue] = [], _ read: (SQLiteRow) -> Value) throws -> [Value] {
        var result: [Value] = []
        try forEach(sql, values) { row in
            result.append(read(row))
            return true
        }
        return result
    }

    func integer(_ sql: String, _ values: [SQLiteValue] = []) throws -> Int64 {
        try all(sql, values) { $0.integer(0) }.first ?? 0
    }

    private func bind(_ value: SQLiteValue, to index: Int32, in statement: OpaquePointer) throws {
        // 让 SQLite 自己复制一份文字，不依赖 Swift 字符串的内存。
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let status: Int32
        switch value {
        case .integer(let number): status = sqlite3_bind_int64(statement, index, number)
        case .real(let number): status = sqlite3_bind_double(statement, index, number)
        case .text(let text): status = sqlite3_bind_text(statement, index, text, Int32(text.utf8.count), copy)
        case .null: status = sqlite3_bind_null(statement, index)
        }
        guard status == SQLITE_OK else { throw lastError() }
    }

    private func lastError() -> SQLiteError {
        SQLiteError(code: sqlite3_errcode(handle), message: String(cString: sqlite3_errmsg(handle)))
    }
}
