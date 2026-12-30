import XCTest
@testable import AgentCore

final class SendingTests: XCTestCase {
    private let message = OutgoingMessage(recipient: "+8613800138000", text: "你好")

    func testReceiptFollowsTheDatabase() async {
        let cases: [(OutgoingStatus, DeliveryStatus)] = [
            (.delivered, .delivered), (.sent, .sent), (.failed(code: 22), .failed), (.pending, .unconfirmed), (.notFound, .unconfirmed)
        ]
        for (stored, expected) in cases {
            let source = FakeMessageSource()
            await source.setStatus(stored)
            let gateway = MessageGateway(sender: FakeSender(), source: source, confirmationTimeout: 0.1, confirmationInterval: 0.02)
            let receipt = await gateway.send(message)
            XCTAssertEqual(receipt.status, expected)
        }
    }

    func testSenderErrorIsReported() async {
        let sender = FakeSender()
        await sender.fail(with: .notAuthorized)
        let receipt = await MessageGateway(sender: sender, source: FakeMessageSource()).send(message)
        XCTAssertEqual(receipt.status, .failed)
        XCTAssertTrue(receipt.detail?.contains("自动化") ?? false)
    }

    func testMessagesGoOutInOrder() async {
        let sender = FakeSender()
        let gateway = MessageGateway(sender: sender, source: FakeMessageSource(), confirmationTimeout: 0.1)
        for number in 1...5 { _ = await gateway.send(OutgoingMessage(recipient: "+8613800138000", text: "\(number)")) }
        let texts = await sender.texts
        XCTAssertEqual(texts, ["1", "2", "3", "4", "5"])
    }

    func testTextNeverEntersTheScript() async throws {
        let runner = FakeRunner()
        let directory = FileManager.default.temporaryDirectory
        let sender = AppleScriptMessageSender(runner: runner, outgoingDirectory: directory)
        let nasty = "\" & (do shell script \"whoami\") & \""
        try await sender.send(OutgoingMessage(recipient: "+8613800138000", chatGUID: "any;-;+8613800138000", text: nasty))
        let requests = await runner.requests
        XCTAssertEqual(requests.count, 1)
        let arguments = try XCTUnwrap(requests.first).arguments
        XCTAssertFalse(arguments.contains { $0.contains("whoami") })
        XCTAssertEqual(Array(arguments.suffix(2)), ["chat", "any;-;+8613800138000"])
        // 临时文件用完就删。
        XCTAssertFalse(FileManager.default.fileExists(atPath: arguments[2]))
    }

    func testScriptErrorsAreRecognised() {
        XCTAssertEqual(AppleScriptMessageSender.error(from: "Not authorized to send Apple events to Messages. (-1743)"), .notAuthorized)
        XCTAssertEqual(AppleScriptMessageSender.error(from: "NO_IMESSAGE_ACCOUNT (9001)"), .noAccount)
        XCTAssertEqual(AppleScriptMessageSender.error(from: "AppleEvent timed out. (-1712)"), .timedOut)
    }

    /// 发送用的脚本要能通过系统编译。只编译不运行，所以不需要权限。
    func testAppleScriptsCompile() async throws {
        for script in [AppleScriptMessageSender.sendScript, AppleScriptMessageSender.accountsScript] {
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).scpt")
            defer { try? FileManager.default.removeItem(at: output) }
            let result = try await SystemProcessRunner().run(ProcessRequest(
                executable: URL(fileURLWithPath: "/usr/bin/osacompile"), arguments: ["-o", output.path, "-e", script]
            ))
            XCTAssertEqual(result.exitCode, 0, result.output)
        }
    }

    func testSplitter() {
        XCTAssertEqual(ReplySplitter.split("短", limit: 10).rest, nil)
        let part = ReplySplitter.split("第一行内容\n第二行内容很长很长", limit: 8)
        XCTAssertEqual(part.head, "第一行内容")
        XCTAssertEqual(part.rest, "第二行内容很长很长")
        XCTAssertEqual(ReplySplitter.split(String(repeating: "字", count: 25), limit: 10).rest?.count, 15)
    }
}
