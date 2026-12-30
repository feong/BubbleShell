import AgentCore
import AppKit
import CoreServices

/// 两项系统授权：读"信息"的消息库，控制"信息"来发送。
extension AppModel {
    var readingLoss: AccessLoss { initialAccess.readingLoss(build: AppIdentity.build) }

    var sendingLoss: AccessLoss { initialAccess.sendingLoss(build: AppIdentity.build) }

    var canSend: Bool {
        if case .granted(let accounts) = messagesAccess { return accounts > 0 }
        return false
    }

    var shouldMoveApp: Bool { AccessGuidance.shouldMoveToApplications(Bundle.main.bundlePath) }

    /// 收消息用不用得上：打开了才需要读"信息"的消息库。
    var needsReading: Bool { settings.messaging.isReceiving }

    /// 第一次打开收消息时，放好自带的指令，再带着去授权。
    func receivingTurnedOn() {
        if settings.contacts.isEmpty { settingsTab = .messaging }
        addMessageCommands()
        if settings.messaging.opensMessagesAtLaunch { openMessagesInBackground() }
        receiving = ReceivingStatus()
        hasDecidedGuide = false
        // 刚打开，就算以前点过"以后再说"也要再问一次。
        accessRecord.postponedBuild = nil
        lookUpMessagesAccess()
    }

    /// 每次读消息库的结果有变化时调用。
    func receivingChanged(_ status: ReceivingStatus) {
        receiving = status
        guard needsReading, status.lastPoll != nil else { return }
        if status.canRead, accessRecord.readingBuild != AppIdentity.build { accessRecord.readingBuild = AppIdentity.build }
        guard !hasDecidedGuide else { return }
        hasDecidedGuide = true
        if accessRecord.shouldOpenGuide(build: AppIdentity.build, canRead: status.canRead) { openGuide() }
    }

    // MARK: 引导

    func openGuide() {
        isGuideShown = true
        MainWindow.show()
        accessRecord.isGuideOpen = true
        lookUpMessagesAccess()
    }

    /// 系统默认在有弹窗时不让退出。授权时系统设置会要求退出 app，所以要放开。
    func allowQuittingWithGuide() {
        for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
    }

    func closeGuide() {
        isGuideShown = false
        accessRecord.isGuideOpen = false
        accessRecord.postponedBuild = (!needsReading || receiving.canRead) && canSend ? nil : AppIdentity.build
    }

    /// 退出后再打开。等旧的完全退出才开新的，免得两份同时收消息。
    func relaunch() {
        save()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = """
        app="$1"; pid="$2"; shift 2
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        exec /usr/bin/open "$@" "$app"
        """
        let kept = ProcessInfo.processInfo.environment
            .filter { $0.key.hasPrefix("BUBBLESHELL_") }
            .flatMap { ["--env", "\($0.key)=\($0.value)"] }
        process.arguments = ["-c", script, "relaunch", Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)] + kept
        do {
            try process.run()
            allowQuittingWithGuide()
            NSApp.terminate(nil)
        } catch {
            alertMessage = "没能自动重新打开，请先退出，再从“应用程序”里打开 BubbleShell。"
        }
    }

    func openReadingSettings(_ style: PermissionStyle) { open(AccessGuidance.readingSettings(style)) }

    func openAutomationSettings() { open(AccessGuidance.automationSettings) }

    private func open(_ url: URL?) {
        if let url { NSWorkspace.shared.open(url) }
    }

    func openMessages() { openMessages(inBackground: false) }

    /// "信息"开着才能收到新消息。
    func openMessagesInBackground() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: Self.messagesID).isEmpty else { return }
        openMessages(inBackground: true)
    }

    private func openMessages(inBackground: Bool) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.messagesID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !inBackground
        configuration.hides = inBackground
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    // MARK: 控制"信息"

    nonisolated static let messagesID = "com.apple.MobileSMS"

    /// 看系统记着的结果，不会弹窗。"信息"没在运行时查不到，所以多试几次。
    func lookUpMessagesAccess() {
        guard !isLookingUpAccess else { return }
        isLookingUpAccess = true
        Task {
            defer { isLookingUpAccess = false }
            for _ in 0..<15 {
                guard messagesAccess == .unknown else { return }
                switch await Task.detached(operation: { Self.recordedAutomationStatus() }).value {
                case 0:
                    checkMessagesAccess()
                    return
                case -1743:
                    // 以前拒绝过，或者在系统设置里关掉了。
                    messagesAccess = .denied
                    return
                case -1744:
                    // 系统还没问过。等用户点按钮再问，不突然弹窗。
                    return
                default:
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
    }

    nonisolated private static func recordedAutomationStatus() -> Int {
        let target = NSAppleEventDescriptor(bundleIdentifier: messagesID)
        return withExtendedLifetime(target) {
            guard let description = target.aeDesc else { return -600 }
            return Int(AEDeterminePermissionToAutomateTarget(description, AEEventClass(typeWildCard), AEEventID(typeWildCard), false))
        }
    }

    /// 向"信息"问一次账号数。第一次会弹出系统授权窗口。
    func checkMessagesAccess() {
        messagesAccess = .checking
        Task {
            do {
                messagesAccess = .granted(accounts: try await sender.checkAccess())
                if accessRecord.sendingBuild != AppIdentity.build { accessRecord.sendingBuild = AppIdentity.build }
            } catch SendError.notAuthorized {
                messagesAccess = .denied
            } catch {
                messagesAccess = .problem(error.localizedDescription)
            }
        }
    }

    /// 拒绝过一次后系统不会再问。清掉 BubbleShell 自己的这条记录，让它重新问。
    func askAboutMessagesAgain() {
        messagesAccess = .checking
        Task {
            _ = try? await SystemProcessRunner().run(ProcessRequest(
                executable: URL(fileURLWithPath: "/usr/bin/tccutil"),
                arguments: ["reset", "AppleEvents", AppIdentity.bundleID],
                timeout: 10
            ))
            checkMessagesAccess()
        }
    }
}
