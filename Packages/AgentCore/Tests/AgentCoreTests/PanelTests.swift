import XCTest
@testable import AgentCore

final class CardParserTests: XCTestCase {
    func testDocumentedExample() throws {
        let card = try CardParser.parse("""
        {
          "title": "磁盘", "icon": "internaldrive", "refresh": 60,
          "items": [
            {"type": "row", "items": [
              {"type": "gauge", "value": 0.72},
              {"type": "stat", "label": "剩余", "value": "138 GB"}
            ]},
            {"type": "chart", "style": "line", "label": "最近 8 天已用", "unit": "%", "values": [58, 60, 61, 64, 66, 70, 71, 72]},
            {"type": "table", "rows": [["照片", "148 GB"], ["Xcode", "96 GB"], ["下载", "41 GB"]]}
          ]
        }
        """)
        XCTAssertEqual(card.title, "磁盘")
        XCTAssertEqual(card.icon, "internaldrive")
        XCTAssertEqual(card.refresh, 60)
        XCTAssertEqual(card.items.count, 3)
        XCTAssertEqual(card.warnings, [])
        XCTAssertEqual(card.items[0], .row([
            .gauge(CardMeter(fraction: 0.72, text: "72%")), .stat(CardStat(label: "剩余", value: "138 GB"))
        ], spacing: nil))
        guard case .chart(let chart) = card.items[1], case .table(let table) = card.items[2] else { return XCTFail("组件不对") }
        XCTAssertEqual(chart.series.first?.values.count, 8)
        XCTAssertEqual(table.rows.first, ["照片", "148 GB"])
    }

    func testEveryComponentIsUnderstood() throws {
        let card = try CardParser.parse("""
        {"items": [
          "一句话",
          {"type": "text", "text": "标题", "size": "title", "bold": true, "color": "#f80", "align": "center"},
          {"type": "stat", "label": "在线", "value": 12.50, "unit": "人", "note": "比昨天多 2", "color": "green"},
          {"type": "progress", "label": "下载", "value": 30, "max": 120, "text": "30 / 120 MB"},
          {"type": "gauge", "value": 2},
          {"type": "chart", "style": "bar", "values": [1, "2", null], "labels": ["一", "二", "三"]},
          {"type": "chart", "style": "pie", "values": [3, 1], "labels": ["用", "空"], "colors": ["blue", "gray"]},
          {"type": "chart", "series": [{"name": "进", "values": [1, 2]}, {"name": "出", "values": [2, 1], "color": "red"}]},
          {"type": "table", "headers": ["名", "数"], "rows": [["a", 1], ["b", true]]},
          {"type": "icon", "icon": "bolt", "label": "电源", "value": "已接通"},
          {"type": "icon", "status": "error", "label": "备份"},
          {"type": "divider"},
          {"type": "grid", "columns": 3, "spacing": 4, "items": ["1", "2"]},
          {"type": "column", "items": [{"type": "row", "items": []}]}
        ]}
        """)
        XCTAssertEqual(card.items.count, 14)
        XCTAssertFalse(card.items.contains { if case .problem = $0 { return true } else { return false } })
        XCTAssertEqual(card.items[0], .text(CardText(text: "一句话")))
        XCTAssertEqual(card.items[2], .stat(CardStat(label: "在线", value: "12.5 人", note: "比昨天多 2", color: .named(.green))))
        XCTAssertEqual(card.items[3], .progress(CardMeter(fraction: 0.25, label: "下载", text: "30 / 120 MB")))
        XCTAssertEqual(card.items[10], .status(CardStatus(icon: "xmark.octagon.fill", label: "备份", color: .named(.red))))
        guard case .chart(let bars) = card.items[5] else { return XCTFail("组件不对") }
        XCTAssertEqual(bars.series.first?.values, [1, 2])
        // 超出范围的仪表盘和跳过的数字，各提醒一次。
        XCTAssertEqual(card.warnings.count, 2)
    }

    func testUnknownPartsOnlyAffectThemselves() throws {
        let card = try CardParser.parse("""
        {"refresh": 1, "color": "reed", "items": [{"type": "video"}, {"text": "没写类型"}, 5, [], {"type": "text", "text": "还在", "size": "huge"}]}
        """)
        XCTAssertEqual(card.items.count, 5)
        XCTAssertEqual(card.items[0], .problem("没有叫“video”的组件。"))
        XCTAssertEqual(card.items[2], .text(CardText(text: "5")))
        XCTAssertEqual(card.items[4], .text(CardText(text: "还在")))
        XCTAssertEqual(card.refresh, CardParser.minimumRefresh)
        XCTAssertEqual(card.warnings.count, 3)
    }

    func testRefreshValues() throws {
        func refresh(_ value: String) throws -> TimeInterval? { try CardParser.parse("{\"title\": \"a\", \"refresh\": \(value)}").refresh }
        XCTAssertEqual(try refresh("90"), 90)
        XCTAssertEqual(try refresh("\"90\""), 90)
        XCTAssertEqual(try refresh("0.5"), 5)
        XCTAssertNil(try refresh("0"))
        XCTAssertNil(try refresh("-3"))
        XCTAssertNil(try refresh("null"))
        XCTAssertNil(try refresh("true"))
        XCTAssertNil(try refresh("\"很快\""))
    }

    func testBrokenOutputSaysWhy() {
        func problem(_ output: String) -> String? {
            do {
                _ = try CardParser.parse(output)
                return nil
            } catch { return error.localizedDescription }
        }
        XCTAssertEqual(problem("  \n"), "脚本没有输出内容。")
        XCTAssertTrue(problem("{\"title\": \"a\" \"b\"}")?.contains("不是有效的 JSON") ?? false)
        XCTAssertTrue(problem("{\"items\": [")?.contains("不是有效的 JSON") ?? false)
        XCTAssertTrue(problem("{\"a\": 1}")?.contains("items") ?? false)
        XCTAssertNil(problem("{\"items\": \"不是列表\"}"))
    }

    func testPlainOutputIsShownAsText() throws {
        let card = try CardParser.parse("\u{1B}[31m剩余 20 GB\u{1B}[0m\n")
        XCTAssertEqual(card.items, [.text(CardText(text: "剩余 20 GB", size: .small, isMonospaced: true))])
        XCTAssertNil(CardParser.cardIfPresent(in: "剩余 20 GB"))
        XCTAssertNil(CardParser.cardIfPresent(in: "{坏的"))
    }

    func testDeepAndHugeCardsAreLimited() throws {
        var nested = "\"底\""
        for _ in 0..<50 { nested = "{\"type\": \"row\", \"items\": [\(nested)]}" }
        XCTAssertNoThrow(try CardParser.parse("{\"items\": [\(nested)]}"))
        let many = try CardParser.parse("{\"items\": [\(Array(repeating: "\"x\"", count: 5000).joined(separator: ","))]}")
        XCTAssertEqual(many.items.count, 200)
        XCTAssertEqual(many.warnings.count, 1)
    }

    func testTextVersionForMessages() throws {
        let card = try CardParser.parse("""
        {"title": "磁盘", "value": "正常", "items": [
          {"type": "row", "items": [{"type": "gauge", "label": "已用", "value": 0.7}, {"type": "stat", "label": "剩余", "value": "138 GB", "note": "够用"}]},
          {"type": "divider"},
          {"type": "chart", "values": [1, 3, 2.5], "unit": "%", "label": "走势"},
          {"type": "table", "rows": [["照片", "148 GB"]]}
        ]}
        """)
        XCTAssertEqual(card.plainText, """
        磁盘 正常
        已用：70%
        剩余：138 GB（够用）
        走势：最近 2.5%，最低 1%，最高 3%
        照片  148 GB
        """)
    }
}

final class PanelCenterTests: XCTestCase {
    /// 按顺序给出准备好的输出，用完后一直给最后一个。
    private actor FakeScript {
        private var outputs: [PanelOutput]
        private(set) var runs = 0
        private(set) var changes: [PanelCenter.Change] = []

        init(_ outputs: [PanelOutput]) { self.outputs = outputs }

        func next() -> PanelOutput {
            runs += 1
            return outputs.count > 1 ? outputs.removeFirst() : outputs[0]
        }

        func note(_ change: PanelCenter.Change) { changes.append(change) }
    }

    private func panel(_ script: FakeScript, _ items: [PanelItem]) async -> PanelCenter {
        let center = PanelCenter(run: { _ in await script.next() }, changed: { _, change in await script.note(change) })
        await center.setItems(items)
        return center
    }

    /// 让面板处于看得见的状态，但不启动自己的循环，时间由测试来给。
    private func tick(_ center: PanelCenter, _ now: Date) async {
        await center.activateForTesting()
        for task in await center.tick(now: now) { await task.value }
    }

    func testNextRunUsesTheLatestInterval() async {
        let script = FakeScript([.output("{\"title\": \"a\", \"refresh\": 60}"), .output("{\"title\": \"b\", \"refresh\": 600}")])
        let center = await panel(script, [PanelItem(script: "a.sh")])
        let start = Date()
        await tick(center, start)
        await tick(center, start.addingTimeInterval(30))
        var runs = await script.runs
        XCTAssertEqual(runs, 1)
        await tick(center, start.addingTimeInterval(62))
        runs = await script.runs
        XCTAssertEqual(runs, 2)
        // 这次返回了 600 秒，60 秒后就不该再跑。
        await tick(center, start.addingTimeInterval(200))
        runs = await script.runs
        XCTAssertEqual(runs, 2)
        let card = await center.cards.first
        XCTAssertEqual(card?.card?.title, "b")
        XCTAssertNil(card?.problem)
    }

    private func card(_ title: String, refresh: Int = 0) -> String {
        "{\"title\": \"\(title)\", \"refresh\": \(refresh), \"items\": [\"好\"]}"
    }

    /// 没写 refresh 的不自己刷新，脚本自己运行时才换。
    func testCardsWithoutRefreshWaitForTheScript() async {
        let script = FakeScript([.output(card("a"))])
        let center = await panel(script, [PanelItem(script: "a.sh")])
        let start = Date()
        await tick(center, start)
        await tick(center, start.addingTimeInterval(100_000))
        let runs = await script.runs
        XCTAssertEqual(runs, 1)
        await center.show(card("b"), of: "a.sh")
        let title = await center.cards.first?.card?.title
        XCTAssertEqual(title, "b")
    }

    /// 自己运行完输出了卡片的，告诉外面一次；放上来以后不用再跑，隐藏着的也记得最新的样子，但不刷新。
    func testCardsArriveByThemselves() async {
        let script = FakeScript([.output(card("面板刷的", refresh: 60))])
        let center = await panel(script, [])
        let names = Names()
        await center.setNewcomer { name in Task { await names.add(name) } }
        let start = Date()
        await center.show(card("一", refresh: 60), of: "a.sh", now: start)
        await center.show(card("二", refresh: 60), of: "a.sh", now: start)
        try? await waitUntil { await names.all.count == 1 }
        await center.setItems([PanelItem(script: "a.sh")])
        await tick(center, start.addingTimeInterval(1))
        var runs = await script.runs
        XCTAssertEqual(runs, 0)
        var shown = await center.cards.first
        XCTAssertEqual(shown?.card?.title, "二")

        await center.setItems([PanelItem(script: "a.sh", isHidden: true)])
        await tick(center, start.addingTimeInterval(1000))
        let refused = await center.refresh("a.sh")
        XCTAssertNil(refused)
        await center.show(card("三", refresh: 60), of: "a.sh", now: start.addingTimeInterval(1000))
        runs = await script.runs
        XCTAssertEqual(runs, 0)
        shown = await center.cards.first
        XCTAssertEqual(shown?.card?.title, "三")
        XCTAssertEqual(shown?.item.isHidden, true)
        // 放回来，到点了的马上刷新。
        await center.setItems([PanelItem(script: "a.sh")])
        await tick(center, start.addingTimeInterval(1061))
        shown = await center.cards.first
        XCTAssertEqual(shown?.card?.title, "面板刷的")
        let all = await names.all
        XCTAssertEqual(all, ["a.sh"])
    }

    /// 偶尔一次没输出卡片，留着上一次的，照样到点再来。
    func testOneOddOutputDoesNotReplaceTheCard() async {
        let script = FakeScript([.output(card("a", refresh: 60)), .output("今天没有数据"), .output(""), .output(card("b", refresh: 60))])
        let center = await panel(script, [PanelItem(script: "a.sh")])
        let start = Date()
        await tick(center, start)
        await tick(center, start.addingTimeInterval(61))
        var shown = await center.cards.first
        XCTAssertEqual(shown?.card?.title, "a")
        XCTAssertTrue(shown?.problem?.contains("不是卡片") ?? false)
        await tick(center, start.addingTimeInterval(122))
        shown = await center.cards.first
        XCTAssertEqual(shown?.card?.title, "a")
        await tick(center, start.addingTimeInterval(183))
        shown = await center.cards.first
        XCTAssertEqual(shown?.card?.title, "b")
        XCTAssertNil(shown?.problem)
    }

    /// 重开 app，先画上次的；没写 refresh 的不为了画它再跑一次。
    func testLastCardsAreKeptAcrossRestarts() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let items = [PanelItem(script: "静.sh"), PanelItem(script: "动.sh")]
        let first = PanelCenter(file: file, run: { _ in .failed("不该运行") })
        await first.setItems(items)
        let start = Date()
        await first.show(card("静"), of: "静.sh", now: start)
        await first.show(card("动", refresh: 60), of: "动.sh", now: start)
        let script = FakeScript([.output(card("新", refresh: 60))])
        let second = PanelCenter(file: file, run: { _ in await script.next() })
        await second.setItems(items)
        var titles = await second.cards.map { $0.card?.title }
        XCTAssertEqual(titles, ["静", "动"])
        await tick(second, start.addingTimeInterval(61))
        titles = await second.cards.map { $0.card?.title }
        XCTAssertEqual(titles, ["静", "新"])
        let runs = await script.runs
        XCTAssertEqual(runs, 1)
        // 关掉的还记着，删掉的不留。
        await second.setItems([], all: ["静.sh"])
        let third = PanelCenter(file: file, run: { _ in .failed("没有存下来") })
        await third.setItems(items)
        titles = await third.cards.map { $0.card?.title }
        XCTAssertEqual(titles, ["静", nil])
    }

    func testOnlyRealCardsAreRecognized() {
        XCTAssertTrue(CardParser.recognizes(card("a")))
        XCTAssertTrue(CardParser.recognizes("\n{\"type\": \"gauge\", \"value\": 0.5}\n"))
        for other in ["", "剩余 20 GB", "{}", "{\"title\": \"文章\", \"body\": \"x\"}", "{\"type\": \"user\", \"id\": 3}", "[1, 2]", "{坏的"] {
            XCTAssertFalse(CardParser.recognizes(other), other)
        }
    }

    func testFailureKeepsTheLastResultAndIsReportedOnce() async {
        let good = PanelOutput.output("{\"title\": \"a\", \"refresh\": 60}")
        let script = FakeScript([good, .failed("断网了"), .failed("断网了"), .output("{坏的"), good, good])
        let center = await panel(script, [PanelItem(script: "a.sh")])
        let start = Date()
        await tick(center, start)
        await tick(center, start.addingTimeInterval(61))
        var card = await center.cards.first
        XCTAssertEqual(card?.card?.title, "a")
        XCTAssertEqual(card?.problem, "断网了")
        XCTAssertNotNil(card?.updatedAt)
        for minute in 2...5 { await tick(center, start.addingTimeInterval(TimeInterval(minute * 62))) }
        card = await center.cards.first
        XCTAssertNil(card?.problem)
        let changes = await script.changes
        XCTAssertEqual(changes.count, 3)
        XCTAssertEqual(changes.first, .failed("断网了"))
        XCTAssertEqual(changes.last, .recovered)
    }

    func testDoesNotRunWhenHiddenOrAlreadyRunning() async {
        let gate = AsyncStream<Void>.makeStream()
        let runs = Counter()
        let center = PanelCenter(run: { _ in
            await runs.add()
            for await _ in gate.stream { break }
            return .output("{\"title\": \"a\", \"refresh\": 5}")
        })
        await center.setItems([PanelItem(script: "慢.sh")])
        let hidden = await center.tick()
        XCTAssertTrue(hidden.isEmpty)
        await center.activateForTesting()
        let first = await center.tick()
        XCTAssertEqual(first.count, 1)
        // 上一次还没跑完，到点了也不再开一个，点刷新也不会。
        let second = await center.tick(now: Date().addingTimeInterval(1000))
        XCTAssertTrue(second.isEmpty)
        let manual = await center.refresh("慢.sh")
        XCTAssertNil(manual)
        gate.continuation.yield()
        await first.first?.value
        let count = await runs.value
        XCTAssertEqual(count, 1)
        let isRunning = await center.cards.first?.isRunning
        XCTAssertEqual(isRunning, false)
    }

    func testWaitsForAProperRunOfTheSameScript() async {
        let script = FakeScript([.output("{\"title\": \"a\", \"refresh\": 60}"), .busy, .output("{\"title\": \"b\"}")])
        let center = await panel(script, [PanelItem(script: "a.sh")])
        let start = Date()
        await tick(center, start)
        await tick(center, start.addingTimeInterval(61))
        var card = await center.cards.first
        XCTAssertEqual(card?.card?.title, "a")
        XCTAssertNil(card?.problem)
        await tick(center, start.addingTimeInterval(70))
        card = await center.cards.first
        XCTAssertEqual(card?.card?.title, "b")
        XCTAssertNil(card?.nextRefresh)
    }

    func testRemovedCardDropsLateResults() async {
        let gate = AsyncStream<Void>.makeStream()
        let center = PanelCenter(run: { _ in
            for await _ in gate.stream { break }
            return .output("{\"title\": \"旧\"}")
        })
        await center.setItems([PanelItem(script: "a.sh")])
        await center.activateForTesting()
        let running = await center.tick()
        await center.setItems([])
        await center.setItems([PanelItem(script: "a.sh")])
        gate.continuation.yield()
        await running.first?.value
        let card = await center.cards.first
        XCTAssertNil(card?.card)
        XCTAssertEqual(card?.isRunning, false)
    }
}

private actor Names {
    private(set) var all: [String] = []
    func add(_ name: String) { all.append(name) }
}

actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}
