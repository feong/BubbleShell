import Foundation

public struct JobInfo: Identifiable, Equatable, Sendable {
    public var id: Int
    public var title: String
    public var owner: String
    public var startedAt: Date
}

public enum JobError: LocalizedError, Equatable {
    case tooMany(Int)

    public var errorDescription: String? {
        switch self {
        case .tooMany(let limit):
            return "已经有 \(limit) 个命令在运行。发 /jobs 查看，发 /kill 编号 停掉一个。"
        }
    }
}

/// 正在运行的命令和脚本，给它们编号，方便在手机上查看和停止。
public actor JobManager {
    private struct Entry {
        var info: JobInfo
        var task: Task<ProcessResult, Error>
    }

    private let runner: ProcessRunning
    private var entries: [Int: Entry] = [:]
    private var nextID = 1

    public init(runner: ProcessRunning) { self.runner = runner }

    /// 启动一个命令，立刻返回编号和等待结果用的 Task。
    public func start(
        title: String, owner: String, limit: Int, request: ProcessRequest
    ) throws -> (id: Int, task: Task<ProcessResult, Error>) {
        guard entries.count < max(1, limit) else { throw JobError.tooMany(limit) }
        let id = nextID
        nextID += 1
        let runner = self.runner
        let task = Task { () throws -> ProcessResult in
            do {
                let result = try await runner.run(request)
                self.remove(id)
                return result
            } catch {
                self.remove(id)
                throw error
            }
        }
        entries[id] = Entry(info: JobInfo(id: id, title: title, owner: owner, startedAt: Date()), task: task)
        return (id, task)
    }

    public func list() -> [JobInfo] {
        entries.values.map(\.info).sorted { $0.id < $1.id }
    }

    public func isRunning(_ id: Int) -> Bool { entries[id] != nil }

    /// 停掉一个命令，返回它的信息；没有这个编号就返回 nil。
    public func kill(_ id: Int) -> JobInfo? {
        guard let entry = entries[id] else { return nil }
        entry.task.cancel()
        return entry.info
    }

    public func killAll() {
        for entry in entries.values { entry.task.cancel() }
    }

    private func remove(_ id: Int) { entries[id] = nil }
}
