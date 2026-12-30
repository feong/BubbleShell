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

    func testInputReachesTheProgramAndErrorsStaySeparate() async throws {
        let big = String(repeating: "一行\n", count: 50_000)
        var request = shell("cat; echo 警告 >&2", maxOutputBytes: 5_000_000)
        request.input = Data(big.utf8)
        request.separatesErrors = true
        let result = try await runner.run(request)
        XCTAssertEqual(result.output, big)
        XCTAssertEqual(result.errorOutput, "警告\n")
        // 命令不读输入也不会卡住。
        request = shell("true")
        request.input = Data(big.utf8)
        let ignored = try await runner.run(request)
        XCTAssertEqual(ignored.exitCode, 0)
    }

    func testWaitingForAnAnswerDoesNotCountAsRunning() async throws {
        let clock = RunClock()
        var request = shell("sleep 1.5; echo 完成", timeout: 1)
        request.clock = clock
        clock.pause()
        let task = Task { try await self.runner.run(request) }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        clock.resume()
        let result = try await task.value
        XCTAssertEqual(result.output, "完成\n")
        XCTAssertEqual(result.ending, .exited)
    }

    func testZeroMeansNoTimeLimit() async throws {
        let result = try await runner.run(shell("sleep 0.5; echo 完成", timeout: 0))
        XCTAssertEqual(result.output, "完成\n")
    }
}
