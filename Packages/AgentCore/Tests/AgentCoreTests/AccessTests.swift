import XCTest
@testable import AgentCore

final class AccessTests: XCTestCase {
    func testStyleFollowsSystemVersion() {
        XCTAssertEqual(PermissionStyle(major: 14, minor: 6), .simpleSwitch)
        XCTAssertEqual(PermissionStyle(major: 27, minor: 2), .simpleSwitch)
        XCTAssertEqual(PermissionStyle(major: 27, minor: 3), .folderChoice)
        XCTAssertEqual(PermissionStyle(major: 28, minor: 0), .folderChoice)
    }

    func testReasonForLosingAccess() {
        var record = AccessRecord()
        XCTAssertEqual(record.readingLoss(build: "b"), .neverGranted)
        record.readingBuild = "a"
        XCTAssertEqual(record.readingLoss(build: "b"), .afterUpdate)
        XCTAssertEqual(record.readingLoss(build: "a"), .revoked)
        XCTAssertEqual(record.sendingLoss(build: "a"), .neverGranted)
        record.sendingBuild = "a"
        XCTAssertEqual(record.sendingLoss(build: "b"), .afterUpdate)
    }

    func testGuideOpensOnlyWhenItHelps() {
        var record = AccessRecord()
        XCTAssertTrue(record.shouldOpenGuide(build: "a", canRead: false))
        XCTAssertFalse(record.shouldOpenGuide(build: "a", canRead: true))
        record.postponedBuild = "a"
        XCTAssertFalse(record.shouldOpenGuide(build: "a", canRead: false))
        // 更新后权限失效，再提醒一次。
        XCTAssertTrue(record.shouldOpenGuide(build: "b", canRead: false))
        // 做到一半重新打开，接着显示。
        record.isGuideOpen = true
        XCTAssertTrue(record.shouldOpenGuide(build: "a", canRead: true))
    }

    func testRecordSurvivesMissingFields() throws {
        let record = try JSONDecoder().decode(AccessRecord.self, from: Data("{}".utf8))
        XCTAssertEqual(record, AccessRecord())
    }

    func testStepsMatchTheChoice() {
        func steps(_ style: PermissionStyle, _ scope: ReadingScope, replacing: Bool = false) -> String {
            AccessGuidance.readingSteps(style: style, scope: scope, isReplacing: replacing).joined(separator: "\n")
        }
        let folder = steps(.folderChoice, .messagesFolder)
        XCTAssertTrue(folder.contains("选取文件夹"))
        XCTAssertTrue(folder.contains("~/Library/Messages"))
        XCTAssertFalse(folder.contains("绕过系统保护"))
        XCTAssertFalse(folder.contains("删掉"))
        let everything = steps(.folderChoice, .wholeMac)
        XCTAssertTrue(everything.contains("绕过系统保护"))
        XCTAssertFalse(everything.contains("~/Library/Messages"))
        XCTAssertTrue(steps(.folderChoice, .messagesFolder, replacing: true).contains("删掉"))
        XCTAssertTrue(steps(.simpleSwitch, .messagesFolder, replacing: true).contains("删掉"))
        XCTAssertFalse(steps(.simpleSwitch, .messagesFolder).contains("选取文件夹"))
    }

    func testSettingsLinks() {
        XCTAssertTrue(AccessGuidance.readingSettings(.simpleSwitch)?.absoluteString.hasSuffix("?Privacy_AllFiles") ?? false)
        // 新系统不支持直达，带上反而可能打不开。
        XCTAssertNotNil(AccessGuidance.readingSettings(.folderChoice))
        XCTAssertFalse(AccessGuidance.readingSettings(.folderChoice)?.absoluteString.contains("AllFiles") ?? true)
        XCTAssertNotNil(AccessGuidance.automationSettings)
    }

    func testLocationsThatLoseAccess() {
        func location(_ path: String, isReadOnly: Bool = false, isDownloaded: Bool = true) -> AppLocation {
            AppLocation(path: path, home: "/Users/me", isReadOnly: isReadOnly, isDownloaded: isDownloaded)
        }
        XCTAssertEqual(location("/Applications/BubbleShell.app"), .settled)
        XCTAssertEqual(location("/Users/me/Applications/BubbleShell.app"), .settled)
        XCTAssertEqual(location("/private/var/folders/x/T/AppTranslocation/ABC/d/BubbleShell.app"), .temporary)
        XCTAssertEqual(location("/Volumes/BubbleShell/BubbleShell.app", isReadOnly: true), .temporary)
        XCTAssertEqual(location("/Volumes/BubbleShell/BubbleShell.app", isReadOnly: true, isDownloaded: false), .temporary)
        XCTAssertEqual(location("/Users/me/Downloads/BubbleShell.app"), .misplaced)
        // 从源码编译的，放哪里都不提醒，哪怕代码就在“下载”里。
        XCTAssertEqual(location("/Users/me/Downloads/BubbleShell/dist/BubbleShell.app", isDownloaded: false), .settled)
        XCTAssertEqual(location("/Volumes/外接硬盘/BubbleShell.app", isDownloaded: false), .settled)
    }

    /// 浏览器下载的文件，系统会加一个记号。
    func testRecognizesDownloadedApps() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/BubbleShell.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        XCTAssertEqual(AppLocation(of: app), .settled)
        let mark = Data("0081;00000000;Safari;".utf8)
        let status = mark.withUnsafeBytes { setxattr(app.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }
        XCTAssertEqual(status, 0)
        XCTAssertEqual(AppLocation(of: app), .misplaced)
    }
}
