import XCTest
@testable import AgentCore

final class ScriptDocumentTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func file(_ name: String, _ data: Data, permissions: Int = 0o644) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        return url
    }

    private func permissions(_ url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    func testSavingKeepsPermissionsEncodingAndLineEndings() throws {
        let url = try file("a.sh", Data([0xEF, 0xBB, 0xBF]) + Data("echo 一\r\necho 二\r\n".utf8), permissions: 0o751)
        var document = try ScriptDocument(opening: url)
        XCTAssertEqual(document.savedText, "echo 一\necho 二\n")
        XCTAssertFalse(document.hasChangedOnDisk)
        try document.save("echo “三”\necho -- 四\n")
        XCTAssertEqual(try Data(contentsOf: url), Data([0xEF, 0xBB, 0xBF]) + Data("echo “三”\r\necho -- 四\r\n".utf8))
        XCTAssertEqual(try permissions(url), 0o751)
        XCTAssertFalse(document.hasChangedOnDisk)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["a.sh"])
    }

    func testOldChineseEncodingIsKept() throws {
        let encoding = String.Encoding(rawValue: 0x8000_0632)
        let original = try XCTUnwrap("echo 你好\n".data(using: encoding))
        let url = try file("旧.sh", original)
        var document = try ScriptDocument(opening: url)
        XCTAssertEqual(document.savedText, "echo 你好\n")
        try document.save("echo 你好啊\n")
        XCTAssertEqual(try Data(contentsOf: url), "echo 你好啊\n".data(using: encoding))
    }

    func testChangesMadeElsewhereAreNotOverwritten() throws {
        let url = try file("a.sh", Data("1\n".utf8), permissions: 0o755)
        var document = try ScriptDocument(opening: url)
        try Data("别处改的\n".utf8).write(to: url)
        XCTAssertTrue(document.hasChangedOnDisk)
        XCTAssertThrowsError(try document.save("2\n")) { XCTAssertEqual($0 as? ScriptDocumentError, .changedOnDisk) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "别处改的\n")
        try document.save("2\n", overwriting: true)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "2\n")

        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try document.save("3\n")) { XCTAssertEqual($0 as? ScriptDocumentError, .removed) }
        try document.save("3\n", overwriting: true)
        XCTAssertEqual(try permissions(url), 0o700)
    }

    func testLinkedScriptKeepsItsLink() throws {
        let url = try file("真的.sh", Data("1\n".utf8), permissions: 0o755)
        let link = directory.appendingPathComponent("替身.sh")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        var document = try ScriptDocument(opening: link)
        try document.save("2\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "2\n")
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    func testBinaryAndMissingFilesAreRefused() throws {
        let binary = try file("程序", Data([0xCF, 0xFA, 0, 0, 1]))
        XCTAssertThrowsError(try ScriptDocument(opening: binary))
        XCTAssertThrowsError(try ScriptDocument(opening: directory.appendingPathComponent("没有"))) {
            XCTAssertEqual($0 as? ScriptDocumentError, .removed)
        }
    }
}

final class SyntaxHighlighterTests: XCTestCase {
    private func tokens(_ language: ScriptLanguage, _ text: String) -> [String] {
        SyntaxHighlighter(language).tokens(in: text).map { "\($0.kind.rawValue):\((text as NSString).substring(with: $0.range))" }
    }

    func testShell() {
        XCTAssertEqual(
            tokens(.shell, "#!/bin/bash\nif [ $# -gt 10 ]; then\n  echo \"# 不是注释 $x\" # 是注释\nfi"),
            ["comment:#!/bin/bash", "keyword:if", "variable:$#", "number:10", "keyword:then", "keyword:echo",
             "string:\"# 不是注释 $x\"", "comment:# 是注释", "keyword:fi"]
        )
        XCTAssertEqual(tokens(.shell, "a=${#name} --done"), ["variable:${#name}"])
        // 没写完的引号一直到最后，不会卡住。
        XCTAssertEqual(tokens(.shell, "echo 'abc\n"), ["keyword:echo", "string:'abc\n"])
    }

    func testOtherLanguages() {
        XCTAssertEqual(tokens(.python, "def f():\n    \"\"\"说明 # x\"\"\"\n    return 0x1F"), ["keyword:def", "string:\"\"\"说明 # x\"\"\"", "keyword:return", "number:0x1F"])
        XCTAssertEqual(tokens(.javaScript, "const a = `x\n${b}` // 注释"), ["keyword:const", "string:`x\n${b}`", "comment:// 注释"])
        XCTAssertEqual(tokens(.appleScript, "tell application \"信息\" -- 注释"), ["keyword:tell", "keyword:application", "string:\"信息\"", "comment:-- 注释"])
        XCTAssertEqual(tokens(.ruby, "puts @a, $b"), ["keyword:puts", "variable:@a", "variable:$b"])
        XCTAssertEqual(tokens(.plain, "if 1 # x"), [])
    }

    func testLanguageComesFromTheFirstLineThenTheName() {
        XCTAssertEqual(ScriptLanguage(fileName: "a.sh", firstLine: "#!/usr/bin/env python3"), .python)
        XCTAssertEqual(ScriptLanguage(fileName: "a", firstLine: "#!/bin/zsh"), .shell)
        XCTAssertEqual(ScriptLanguage(fileName: "a.js", firstLine: "x"), .javaScript)
        XCTAssertEqual(ScriptLanguage(fileName: "a.txt", firstLine: ""), .plain)
    }
}
