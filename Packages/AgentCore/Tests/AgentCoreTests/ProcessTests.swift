import XCTest
@testable import AgentCore

/// 真的启动进程，在 macOS 上跑。
final class ProcessTests: XCTestCase {
    private let runner = SystemProcessRunner()

    private func shell(_ line: String, timeout: TimeInterval = 20, maxOutputBytes: Int = 200_000) -> ProcessRequest {
        ProcessRequest(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", line], timeout: timeout, maxOutputBytes: maxOutputBytes
        )
    }

    func testCollectsOutputAndExitCode() async throws {
        let result = try await runner.run(shell("echo 你好; echo oops >&2; exit 3"))
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertEqual(result.output, "你好\noops\n")
        XCTAssertEqual(result.ending, .exited)
    }

    func testTimeoutStopsTheWholeGroup() async throws {
        let start = Date()
        let result = try await runner.run(shell("sleep 30 & echo $!; wait", timeout: 0.5))
        XCTAssertEqual(result.ending, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        // 脚本自己启动的程序也要一起停下。
        let child = try XCTUnwrap(Int32(result.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(kill(child, 0), -1)
    }

    func testCancelStopsIt() async throws {
        let task = Task { try await SystemProcessRunner().run(self.shell("sleep 30")) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        let result = try await task.value
        XCTAssertEqual(result.ending, .cancelled)
    }

    func testBackgroundChildDoesNotHoldUpTheReply() async throws {
        let start = Date()
        let result = try await runner.run(shell("sleep 20 & echo started"))
        XCTAssertEqual(result.output, "started\n")
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testLargeOutputIsCapped() async throws {
        let result = try await runner.run(shell("yes | head -c 500000", maxOutputBytes: 1000))
        XCTAssertEqual(result.output.count, 1000)
        XCTAssertTrue(result.outputWasTruncated)
        XCTAssertEqual(result.exitCode, 0)
    }

    func testMissingProgramThrows() async {
        do {
            _ = try await runner.run(ProcessRequest(executable: URL(fileURLWithPath: "/nonexistent")))
            XCTFail("应该报错")
        } catch {}
    }

    func testJobsCanBeListedAndKilled() async throws {
        let jobs = JobManager(runner: runner)
        let job = try await jobs.start(title: "睡觉", owner: "a", limit: 1, request: shell("sleep 30"))
        do {
            _ = try await jobs.start(title: "再来", owner: "a", limit: 1, request: shell("true"))
            XCTFail("应该超出上限")
        } catch { XCTAssertEqual(error as? JobError, .tooMany(1)) }
        let running = await jobs.list()
        XCTAssertEqual(running.map(\.title), ["睡觉"])
        _ = await jobs.kill(job.id)
        let result = try await job.task.value
        XCTAssertEqual(result.ending, .cancelled)
        let left = await jobs.list()
        XCTAssertTrue(left.isEmpty)
    }

    func testSystemInspectorReadsRealValues() async {
        let summary = await SystemInspector().summary()
        XCTAssertTrue(summary.contains("macOS"))
        XCTAssertTrue(summary.contains("内存："))
        XCTAssertTrue(summary.contains("磁盘："))
        XCTAssertTrue(NetworkInterfaces.current().contains { $0.address == "127.0.0.1" && $0.maskBytes == [255, 0, 0, 0] })
    }
}
