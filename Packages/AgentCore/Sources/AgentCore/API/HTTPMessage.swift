import Foundation

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    /// 已经解码、不含查询部分的路径。
    public var path: String
    public var query: [String: String]
    /// 名字统一成小写。
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json<Value: Encodable>(_ status: Int, _ value: Value, headers: [String: String] = [:]) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var all = headers
        all["Content-Type"] = "application/json; charset=utf-8"
        return HTTPResponse(status: status, headers: all, body: (try? encoder.encode(value)) ?? Data("{}".utf8))
    }

    public func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var all = headers
        all["Content-Length"] = String(body.count)
        all["Connection"] = "close"
        all["Cache-Control"] = "no-store"
        for (name, value) in all.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        return Data((head + "\r\n").utf8) + body
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 409: return "Conflict"
        case 411: return "Length Required"
        case 413: return "Content Too Large"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 502: return "Bad Gateway"
        default: return "Status"
        }
    }
}

/// 一小块一小块地喂数据，凑齐一个请求后返回。只支持这个接口用得到的部分。
public struct HTTPRequestParser: Sendable {
    public enum Outcome: Equatable, Sendable {
        case needsMore(sendContinue: Bool)
        case request(HTTPRequest)
        case failure(status: Int, message: String)
    }

    public static let maxHeaderBytes = 16 * 1024
    public static let maxBodyBytes = 64 * 1024

    private struct Head: Sendable {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
        var contentLength: Int
    }

    private var buffer = Data()
    private var head: Head?
    private var sentContinue = false

    public init() {}

    public mutating func consume(_ data: Data) -> Outcome {
        buffer.append(data)
        if head == nil {
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                return buffer.count > Self.maxHeaderBytes
                    ? .failure(status: 431, message: "请求头太长")
                    : .needsMore(sendContinue: false)
            }
            guard end.lowerBound - buffer.startIndex <= Self.maxHeaderBytes else {
                return .failure(status: 431, message: "请求头太长")
            }
            switch Self.parseHead(Data(buffer[buffer.startIndex..<end.lowerBound])) {
            case .success(let parsed): head = parsed
            case .failure(let problem): return .failure(status: problem.status, message: problem.message)
            }
            buffer = Data(buffer[end.upperBound...])
        }
        guard let head else { return .failure(status: 400, message: "请求格式不对") }
        guard buffer.count >= head.contentLength else {
            let wantsContinue = !sentContinue && head.headers["expect"]?.lowercased() == "100-continue"
            if wantsContinue { sentContinue = true }
            return .needsMore(sendContinue: wantsContinue)
        }
        return .request(HTTPRequest(
            method: head.method, path: head.path, query: head.query, headers: head.headers,
            body: Data(buffer.prefix(head.contentLength))
        ))
    }

    private struct Problem: Error {
        var status: Int
        var message: String
    }

    private static func parseHead(_ data: Data) -> Result<Head, Problem> {
        guard let text = String(data: data, encoding: .utf8) else {
            return .failure(Problem(status: 400, message: "请求头不是有效文字"))
        }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."), requestLine[1].hasPrefix("/") else {
            return .failure(Problem(status: 400, message: "请求格式不对"))
        }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else {
                return .failure(Problem(status: 400, message: "请求头格式不对"))
            }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // 同一个长度写两遍、又不一样，多半是有人在捣乱。
            if name == "content-length", let existing = headers[name], existing != value {
                return .failure(Problem(status: 400, message: "Content-Length 前后不一致"))
            }
            headers[name] = value
        }

        if headers["transfer-encoding"] != nil {
            return .failure(Problem(status: 411, message: "不支持分块传输，请带上 Content-Length"))
        }
        var length = 0
        if let raw = headers["content-length"] {
            guard let value = Int(raw), value >= 0, raw.allSatisfy({ ("0"..."9").contains($0) }) else {
                return .failure(Problem(status: 400, message: "Content-Length 不对"))
            }
            guard value <= maxBodyBytes else {
                return .failure(Problem(status: 413, message: "内容太大，最多 \(maxBodyBytes / 1024) KB"))
            }
            length = value
        }

        let target = String(requestLine[1])
        guard let components = URLComponents(string: "http://localhost" + target) else {
            return .failure(Problem(status: 400, message: "地址格式不对"))
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return .success(Head(
            method: requestLine[0].uppercased(), path: components.path, query: query, headers: headers, contentLength: length
        ))
    }
}
