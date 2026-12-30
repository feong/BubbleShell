import Foundation

public struct ProcessRequest: Sendable {
    public var executable: URL
    public var arguments: [String]
    /// nil 表示沿用 app 自己的环境变量。
    public var environment: [String: String]?
    public var workingDirectory: URL?
    public var timeout: TimeInterval
    public var maxOutputBytes: Int

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 60,
        maxOutputBytes: Int = 200_000
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.timeout = timeout
        self.maxOutputBytes = maxOutputBytes
    }
}

public struct ProcessResult: Equatable, Sendable {
    public enum Ending: Equatable, Sendable { case exited, timedOut, cancelled }

    public var exitCode: Int32
    /// 标准输出和标准错误按出现顺序合在一起。
    public var output: String
    public var outputWasTruncated: Bool
    public var ending: Ending
    public var duration: TimeInterval

    public init(
        exitCode: Int32, output: String, outputWasTruncated: Bool = false,
        ending: Ending = .exited, duration: TimeInterval = 0
    ) {
        self.exitCode = exitCode
        self.output = output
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
    private let lock = NSLock()

    private var continuation: CheckedContinuation<ProcessResult, Error>?
    private var output = Data()
    private var truncated = false
    private var ending: ProcessResult.Ending = .exited
    private var started = false
    private var exited = false
    private var reachedEOF = false
    private var startDate = Date()

    init(_ request: ProcessRequest) { self.request = request }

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
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self?.didReachEOF()
            } else {
                self?.append(chunk)
            }
        }
        process.terminationHandler = { [weak self] _ in self?.didExit() }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            take()?.resume(throwing: error)
            return
        }

        lock.lock()
        started = true
        let cancelledDuringLaunch = ending == .cancelled
        lock.unlock()
        if cancelledDuringLaunch { signalAndEscalate() }

        // 这些闭包强引用 self，保证进程结束前对象一直在。
        DispatchQueue.global().asyncAfter(deadline: .now() + request.timeout) { self.stop(.timedOut) }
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

    private func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        let room = request.maxOutputBytes - output.count
        if room > 0 { output.append(chunk.prefix(room)) }
        if chunk.count > room { truncated = true }
    }

    private func didReachEOF() {
        lock.lock()
        reachedEOF = true
        let ready = exited
        lock.unlock()
        if ready { finish() }
    }

    private func didExit() {
        lock.lock()
        exited = true
        let ready = reachedEOF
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
        pipe.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        let result = ProcessResult(
            exitCode: process.terminationStatus,
            output: String(decoding: output, as: UTF8.self),
            outputWasTruncated: truncated,
            ending: ending,
            duration: Date().timeIntervalSince(startDate)
        )
        lock.unlock()
        continuation.resume(returning: result)
    }
}
