import Darwin
import Foundation

/// bubble 命令和正在运行的 app 之间的通道：数据目录里的一个 Unix 套接字文件。
/// 只有同一台 Mac 上的同一个用户能连，和局域网接口无关。
public final class ToolSocketServer: @unchecked Sendable {
    private let path: String
    private let handler: @Sendable (ToolRequest, pid_t) async -> ExternalResult
    private let queue = DispatchQueue(label: "BubbleShell.ToolSocket", attributes: .concurrent)
    private var listener: DispatchSourceRead?

    public init(path: String, handler: @escaping @Sendable (ToolRequest, pid_t) async -> ExternalResult) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ToolSocket.lastError() }
        unlink(path)
        let isBound = try ToolSocket.withAddress(path) { bind(descriptor, $0, $1) == 0 }
        guard isBound, chmod(path, 0o600) == 0, listen(descriptor, 16) == 0 else {
            let error = ToolSocket.lastError()
            close(descriptor)
            throw error
        }
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)

        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in
            while true {
                let client = accept(descriptor, nil, nil)
                guard client >= 0 else { return }
                self?.serve(client)
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        listener = source
    }

    public func stop() {
        guard let listener else { return }
        listener.cancel()
        self.listener = nil
        unlink(path)
    }

    private func serve(_ client: Int32) {
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        _ = fcntl(client, F_SETFL, 0)
        ToolSocket.ignoreBrokenPipe(client)
        var user = uid_t.max
        var group = gid_t.max
        guard getpeereid(client, &user, &group) == 0, user == getuid() else {
            close(client)
            return
        }
        // 对方的进程号由系统给出，用来核对它是不是某次运行里的脚本。
        var process: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &process, &length) == 0 else {
            close(client)
            return
        }
        let peer = process
        var patience = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))

        queue.async { [handler, queue] in
            guard let data = ToolSocket.readFrame(client), let request = try? JSONDecoder().decode(ToolRequest.self, from: data) else {
                close(client)
                return
            }
            // 结果发完、也不再盯着对方以后，才能关掉连接。
            let users = DispatchGroup()
            users.enter()
            users.enter()
            let watcher = DispatchSource.makeReadSource(fileDescriptor: client, queue: queue)
            let run = Task {
                let result = await handler(request, peer)
                queue.async {
                    if let answer = try? JSONEncoder().encode(result) { ToolSocket.writeFrame(answer, to: client) }
                    watcher.cancel()
                    users.leave()
                }
            }
            // 对方在等结果时断开，说明那边被停了，这边也停。
            watcher.setEventHandler {
                var byte: UInt8 = 0
                guard recv(client, &byte, 1, MSG_DONTWAIT) == 0 else { return }
                run.cancel()
                watcher.cancel()
            }
            watcher.setCancelHandler { users.leave() }
            watcher.resume()
            users.notify(queue: queue) { close(client) }
        }
    }
}

/// 正在等结果的一次请求。从别的线程上取消时断开连接，app 那边看到断了就把脚本停掉。
final class ToolCall: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32?
    private var hasEnded = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasEnded
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        hasEnded = true
        if let descriptor { shutdown(descriptor, SHUT_RDWR) }
    }

    /// 连接开着的时候才有。关掉以前要先换成 nil，免得断开了别人的。
    fileprivate func use(_ descriptor: Int32?) throws {
        lock.lock()
        defer { lock.unlock() }
        if descriptor != nil, hasEnded { throw CancellationError() }
        self.descriptor = descriptor
    }
}

enum ToolSocketClient {
    /// 连不上时返回 nil，说明 app 没在运行。
    static func send(_ request: ToolRequest, to path: String, call: ToolCall = ToolCall()) throws -> ExternalResult? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ToolSocket.lastError() }
        defer { close(descriptor) }
        ToolSocket.ignoreBrokenPipe(descriptor)
        guard try ToolSocket.withAddress(path, { connect(descriptor, $0, $1) == 0 }) else { return nil }
        try call.use(descriptor)
        defer { try? call.use(nil) }
        guard ToolSocket.writeFrame(try JSONEncoder().encode(request), to: descriptor),
              let data = ToolSocket.readFrame(descriptor)
        else { throw ReasonError("和 BubbleShell 的连接断了。") }
        return try JSONDecoder().decode(ExternalResult.self, from: data)
    }
}

/// 每一段内容前面用 4 个字节写明长度。
private enum ToolSocket {
    private static let maximumLength = 64_000_000

    static func lastError() -> ReasonError { ReasonError(String(cString: strerror(errno))) }

    static func ignoreBrokenPipe(_ descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func withAddress<Output>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Output) throws -> Output {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw ReasonError("数据目录的路径太长。") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func readFrame(_ descriptor: Int32) -> Data? {
        guard let header = read(4, from: descriptor) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length <= maximumLength else { return nil }
        return read(length, from: descriptor)
    }

    @discardableResult
    static func writeFrame(_ data: Data, to descriptor: Int32) -> Bool {
        guard data.count <= maximumLength else { return false }
        let header = Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: data.count >> $0) })
        return (header + data).withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = write(descriptor, buffer.baseAddress! + sent, buffer.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    private static func read(_ length: Int, from descriptor: Int32) -> Data? {
        var data = Data(count: length)
        var received = 0
        while received < length {
            let count = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + received, length - received) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            received += count
        }
        return data
    }
}
