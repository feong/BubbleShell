import Foundation

public struct ProcessRequest: Sendable {
    public var executable: URL
    public var arguments: [String]
    /// nil 表示沿用 app 自己的环境变量。
    public var environment: [String: String]?
    public var workingDirectory: URL?
    /// 最长运行多少秒，0 表示不限。
    public var timeout: TimeInterval
    /// 停表用：等用户回答的时间不算在 timeout 里。
    public var clock: RunClock?
    public var maxOutputBytes: Int
    /// 从标准输入交给命令的内容，nil 表示没有输入。
    public var input: Data?
    /// 错误信息单独收，不混进 output。要把输出当数据用时打开。
    public var separatesErrors: Bool
    /// 启动成功后马上调用，参数是进程号。
    public var started: (@Sendable (pid_t) -> Void)?

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 60,
        maxOutputBytes: Int = 200_000,
        input: Data? = nil,
        separatesErrors: Bool = false,
        clock: RunClock? = nil,
        started: (@Sendable (pid_t) -> Void)? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.timeout = timeout
        self.maxOutputBytes = maxOutputBytes
        self.input = input
        self.separatesErrors = separatesErrors
        self.clock = clock
        self.started = started
    }
}

/// 脚本在等用户回答时停表，这段时间不算运行时间。可以同时有几处在等。
public final class RunClock: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = 0
    private var since = Date()
    private var total: TimeInterval = 0

    public init() {}

    public func pause(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        if waiting == 0 { since = now }
        waiting += 1
    }

    public func resume(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        waiting -= 1
        if waiting == 0 { total += now.timeIntervalSince(since) }
    }

    /// 到现在为止一共停了多久。
    public func pausedTime(now: Date = Date()) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return total + (waiting > 0 ? now.timeIntervalSince(since) : 0)
    }
}

public struct ProcessResult: Equatable, Sendable {
    public enum Ending: Equatable, Sendable { case exited, timedOut, cancelled }

    public var exitCode: Int32
    /// 标准输出和标准错误按出现顺序合在一起。要求分开收时只有标准输出。
    public var output: String
    /// 要求分开收时的标准错误，否则是空的。
    public var errorOutput: String
    public var outputWasTruncated: Bool
    public var ending: Ending
    public var duration: TimeInterval

    public init(
        exitCode: Int32, output: String, errorOutput: String = "", outputWasTruncated: Bool = false,
        ending: Ending = .exited, duration: TimeInterval = 0
    ) {
        self.exitCode = exitCode
        self.output = output
        self.errorOutput = errorOutput
        self.outputWasTruncated = outputWasTruncated
        self.ending = ending
        self.duration = duration
    }
}

public protocol ProcessRunning: Sendable {
    /// 运行到结束、超时或所在的 Task 被取消为止。
    func run(_ request: ProcessRequest) async throws -> ProcessResult
}

public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let execution = ProcessExecution(request)
        return try await withTaskCancellationHandler {
            try await execution.run()
        } onCancel: {
            execution.stop(.cancelled)
        }
    }
}

/// 一次进程执行。所有状态都由 lock 保护。
private final class ProcessExecution: @unchecked Sendable {
    private let request: ProcessRequest
    private let process = Process()
    private let pipe = Pipe()
    private let errorPipe: Pipe?
    private let lock = NSLock()

    private var continuation: CheckedContinuation<ProcessResult, Error>?
    private var output = Data()
    private var errorOutput = Data()
    private var truncated = false
    private var ending: ProcessResult.Ending = .exited
    private var started = false
    private var exited = false
    /// 还有几条管道没读完。
    private var openPipes: Int
    private var startDate = Date()

    init(_ request: ProcessRequest) {
        self.request = request
        errorPipe = request.separatesErrors ? Pipe() : nil
        openPipes = request.separatesErrors ? 2 : 1
    }

    func run() async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            begin(continuation)
        }
    }

    private func begin(_ continuation: CheckedContinuation<ProcessResult, Error>) {
        lock.lock()
        if ending == .cancelled {
            lock.unlock()
            continuation.resume(returning: ProcessResult(exitCode: -1, output: "", ending: .cancelled))
            return
        }
        self.continuation = continuation
        startDate = Date()
        lock.unlock()

        process.executableURL = request.executable
        process.arguments = request.arguments
        if let environment = request.environment { process.environment = environment }
        if let directory = request.workingDirectory { process.currentDirectoryURL = directory }
        process.standardOutput = pipe
        process.standardError = errorPipe ?? pipe
        read(pipe, isError: false)
        if let errorPipe { read(errorPipe, isError: true) }
        process.terminationHandler = { [weak self] _ in self?.didExit() }

        do {
            process.standardInput = try request.input.map(Self.fileHandle(containing:)) ?? FileHandle.nullDevice
            try process.run()
        } catch {
            stopReading()
            take()?.resume(throwing: error)
            return
        }

        request.started?(process.processIdentifier)
        lock.lock()
        started = true
        let cancelledDuringLaunch = ending == .cancelled
        lock.unlock()
        if cancelledDuringLaunch { signalAndEscalate() }

        if request.timeout > 0 { watch(after: request.timeout) }
    }

    /// 到点时看看扣掉等待的时间后还剩多少，用完了才停。闭包强引用 self，保证进程结束前对象一直在。
    private func watch(after delay: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            self.lock.lock()
            let isOver = self.exited
            self.lock.unlock()
            guard !isOver else { return }
            let used = Date().timeIntervalSince(self.startDate) - (self.request.clock?.pausedTime() ?? 0)
            let left = self.request.timeout - used
            if left > 0.05 { self.watch(after: max(left, 0.2)) } else { self.stop(.timedOut) }
        }
    }

    private func read(_ pipe: Pipe, isError: Bool) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self?.didReachEOF()
            } else {
                self?.append(chunk, isError: isError)
            }
        }
    }

    private func stopReading() {
        pipe.fileHandleForReading.readabilityHandler = nil
        errorPipe?.fileHandleForReading.readabilityHandler = nil
    }

    /// 输入先写进一个只有自己能读的临时文件，打开后马上删掉。这样不用管命令读得快慢，也不会因为它不读而卡住。
    private static func fileHandle(containing data: Data) throws -> FileHandle {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("BubbleShell-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: file) }
        return try FileHandle(forReadingFrom: file)
    }

    func stop(_ reason: ProcessResult.Ending) {
        lock.lock()
        guard !exited, ending == .exited else {
            lock.unlock()
            return
        }
        ending = reason
        let canSignal = started
        lock.unlock()
        if canSignal { signalAndEscalate() }
    }

    /// 先请进程自己退出，2 秒后还在就强制结束。
    private func signalAndEscalate() {
        send(SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            self.lock.lock()
            let alive = !self.exited
            self.lock.unlock()
            if alive { self.send(SIGKILL) }
        }
    }

    /// 子进程通常自成一个进程组，整组一起结束，这样脚本启动的程序也会停下。
    private func send(_ signal: Int32) {
        let pid = process.processIdentifier
        guard pid > 1 else { return }
        if getpgid(pid) == pid {
            kill(-pid, signal)
        } else {
            kill(pid, signal)
        }
    }

    private func append(_ chunk: Data, isError: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let room = request.maxOutputBytes - (isError ? errorOutput : output).count
        if room > 0 {
            if isError { errorOutput.append(chunk.prefix(room)) } else { output.append(chunk.prefix(room)) }
        }
        if chunk.count > room { truncated = true }
    }

    private func didReachEOF() {
        lock.lock()
        openPipes -= 1
        let ready = exited && openPipes == 0
        lock.unlock()
        if ready { finish() }
    }

    private func didExit() {
        lock.lock()
        exited = true
        let ready = openPipes == 0
        lock.unlock()
        if ready {
            finish()
        } else {
            // 命令留了后台程序时，输出管道会一直开着。主进程结束后最多再等半秒。
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.finish() }
        }
    }

    private func take() -> CheckedContinuation<ProcessResult, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let taken = continuation
        continuation = nil
        return taken
    }

    private func finish() {
        guard let continuation = take() else { return }
        stopReading()
        lock.lock()
        let result = ProcessResult(
            exitCode: process.terminationStatus,
            output: String(decoding: output, as: UTF8.self),
            errorOutput: String(decoding: errorOutput, as: UTF8.self),
            outputWasTruncated: truncated,
            ending: ending,
            duration: Date().timeIntervalSince(startDate)
        )
        lock.unlock()
        continuation.resume(returning: result)
    }
}
