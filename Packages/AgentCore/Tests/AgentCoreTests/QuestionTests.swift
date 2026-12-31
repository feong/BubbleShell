import XCTest
@testable import AgentCore

final class ScriptParameterTests: XCTestCase {
    func testDeclarations() throws {
        XCTAssertEqual(try ScriptParameter.parse("天数"), ScriptParameter(name: "天数"))
        XCTAssertEqual(
            try ScriptParameter.parse("folder choice \"备份哪个文件夹？\" 文稿 照片 \"我的 桌面\" default=照片"),
            ScriptParameter(name: "folder", kind: .choice(["文稿", "照片", "我的 桌面"]), question: "备份哪个文件夹？", defaultValue: "照片")
        )
        XCTAssertEqual(
            try ScriptParameter.parse("days number 保留几天？ default=7"),
            ScriptParameter(name: "days", kind: .number, question: "保留几天？", defaultValue: "7")
        )
        XCTAssertEqual(try ScriptParameter.parse("n number 少于多少 GB 就提醒？ default=50").question, "少于多少 GB 就提醒？")
        XCTAssertEqual(try ScriptParameter.parse("note \"写点什么？\" optional").fallback, "")
        XCTAssertNil(try ScriptParameter.parse("push yesno 要上传吗？").fallback)
        for bad in ["", "a nubmer", "a choice 问题 只有一个", "a number 几？ default=很多", "a text \"没配对"] {
            XCTAssertThrowsError(try ScriptParameter.parse(bad), bad)
        }
    }

    func testAnswers() throws {
        let choice = ScriptParameter(name: "a", kind: .choice(["文稿", "Photos"]))
        XCTAssertEqual(try choice.value(from: " photos "), "Photos")
        XCTAssertEqual(try choice.value(from: "１"), "文稿")
        XCTAssertThrowsError(try choice.value(from: "3"))
        let number = ScriptParameter(name: "a", kind: .number)
        XCTAssertEqual(try number.value(from: "１,２00"), "1200")
        XCTAssertThrowsError(try number.value(from: "7; rm -rf ~"))
        let yesNo = ScriptParameter(name: "a", kind: .yesNo)
        XCTAssertEqual(try yesNo.value(from: "好的。"), "yes")
        XCTAssertEqual(try yesNo.value(from: "No"), "no")
        XCTAssertThrowsError(try yesNo.value(from: "也许"))
    }

    func testHeaderIsReadFromTheScript() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        try harness.add("备份.sh", """
        #!/bin/bash
        # 备份一个文件夹
        #
        # @param folder choice "哪个？" 文稿 照片
        # @param days nubmer 几天？
        # @param folder text 重复了

        # 空行后面的注释还算
        echo "$1"
        # @param 正文里的 text 不算
        """)
        let script = try harness.core.library.find("备份")
        XCTAssertEqual(script.summary, "备份一个文件夹")
        XCTAssertEqual(script.parameters.map(\.name), ["folder"])
        XCTAssertEqual(script.problems.count, 2)
        XCTAssertTrue(script.problems[0].hasPrefix("第 5 行"))
    }
}

final class QuestionCenterTests: XCTestCase {
    private let me = "+8613800138000"
    private let folder = ScriptParameter(name: "folder", kind: .choice(["文稿", "照片"]), question: "哪个？")

    /// 开始问，等它登记好再返回。
    private func ask(
        _ center: QuestionCenter, _ kind: Question.Kind, script: String = "a.sh", handle: String?, timeout: TimeInterval = 60
    ) async -> (id: Int, answer: Task<Answer, Never>) {
        let before = await center.questions.count
        let answer = Task { await center.ask(kind, script: script, handle: handle, timeout: timeout) }
        while await center.questions.count == before { await Task.yield() }
        let id = await center.questions.last?.id ?? 0
        return (id, answer)
    }

    func testOnlyTheAskedPersonCanAnswer() async {
        let center = QuestionCenter(file: nil)
        let question = await ask(center, .confirm, handle: me)
        let stranger = await center.receive("是", from: "+8613900139000")
        XCTAssertEqual(stranger, .notAnAnswer)
        let forged = await center.receive("#\(question.id) 是", from: "+8613900139000")
        XCTAssertEqual(forged, .notAnAnswer)
        let command = await center.receive("/status", from: me)
        XCTAssertEqual(command, .notAnAnswer)
        let unclear = await center.receive("今天天气怎么样", from: me)
        guard case .unclear = unclear else { return XCTFail("应该再问一次") }
        let accepted = await center.receive("好的", from: me)
        XCTAssertEqual(accepted, .accepted(note: nil, run: nil))
        let answer = await question.answer.value
        XCTAssertEqual(answer, .value("yes", byPhone: true))
    }

    func testTwoQuestionsNeedNumbers() async {
        let center = QuestionCenter(file: nil)
        let first = await ask(center, .confirm, script: "a.sh", handle: me)
        let second = await ask(center, .parameter(folder), script: "b.sh", handle: me)
        let ambiguous = await center.receive("是", from: me)
        guard case .unclear(let explanation) = ambiguous else { return XCTFail("应该要编号") }
        XCTAssertTrue(explanation.contains("a.sh") && explanation.contains("b.sh"))
        let reply = await center.receive("\(second.id) 照片", from: me)
        XCTAssertEqual(reply, .accepted(note: nil, run: nil))
        let photo = await second.answer.value
        XCTAssertEqual(photo, .value("照片", byPhone: true))
        // 另一个是在 iPhone 上答完的，剩下的这个不会弄混，可以不写编号。
        let no = await center.receive("不", from: me)
        guard case .accepted(let note?, _) = no else { return XCTFail("应该收下并说明没有运行") }
        XCTAssertTrue(note.contains("a.sh"))
        let declined = await first.answer.value
        XCTAssertEqual(declined, .declined(byPhone: true))
    }

    func testLateReplyIsNotTakenForTheNextQuestion() async throws {
        let center = QuestionCenter(file: nil)
        let first = await ask(center, .confirm, script: "a.sh", handle: me)
        try await center.answer(first.id, "是")
        let second = await ask(center, .confirm, script: "危险.sh", handle: me)
        // 这个"是"可能是在答刚才那个，要用户说清楚。
        let unclear = await center.receive("是", from: me)
        guard case .unclear = unclear else { return XCTFail("不能直接当成第二个的回答") }
        let late = await center.receive("＃\(first.id) 是", from: me)
        XCTAssertEqual(late, .unclear("#\(first.id) 已经不在等回答了。"))
        let clear = await center.receive("#\(second.id)：是", from: me)
        XCTAssertEqual(clear, .accepted(note: nil, run: nil))
        let answer = await second.answer.value
        XCTAssertEqual(answer, .value("yes", byPhone: true))
    }

    func testTimeoutAndCancellation() async {
        let center = QuestionCenter(file: nil)
        let timedOut = await center.ask(.confirm, script: "a.sh", handle: me, timeout: 0.05)
        XCTAssertEqual(timedOut, .timedOut)
        let late = await center.receive("是", from: me)
        guard case .unclear = late else { return XCTFail("超时后的回答要说明没有运行") }
        let other = await center.receive("你好", from: me)
        XCTAssertEqual(other, .notAnAnswer)

        let question = await ask(center, .confirm, handle: nil)
        question.answer.cancel()
        let cancelled = await question.answer.value
        XCTAssertEqual(cancelled, .declined(byPhone: false))
        let left = await center.questions
        XCTAssertTrue(left.isEmpty)
    }

    func testCancelByWord() async {
        let center = QuestionCenter(file: nil)
        let first = await ask(center, .parameter(ScriptParameter(name: "x")), handle: me)
        let word = await center.receive("取消", from: me)
        guard case .accepted = word else { return XCTFail("应该取消") }
        let answer = await first.answer.value
        XCTAssertEqual(answer, .declined(byPhone: true))

        let second = await ask(center, .confirm, script: "b.sh", handle: me)
        let third = await ask(center, .confirm, script: "c.sh", handle: me)
        let numbered = await center.receive("取消 \(third.id)", from: me)
        guard case .accepted(let note?, _) = numbered else { return XCTFail("应该取消第三个") }
        XCTAssertTrue(note.contains("c.sh"))
        let thirdAnswer = await third.answer.value
        XCTAssertEqual(thirdAnswer, .declined(byPhone: true))
        await center.declineAll(for: me)
        let secondAnswer = await second.answer.value
        XCTAssertEqual(secondAnswer, .declined(byPhone: false))
    }

    func testNumbersContinueAfterRestart() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = await QuestionCenter(file: file).ask(.confirm, script: "a.sh", handle: me, timeout: 0.01)
        let question = await ask(QuestionCenter(file: file), .confirm, handle: me)
        XCTAssertEqual(question.id, 2)
        question.answer.cancel()
    }
}
