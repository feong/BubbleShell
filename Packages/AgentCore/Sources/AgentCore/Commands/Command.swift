import Foundation

public enum Command: Equatable, Sendable {
    case help
    case status
    case top
    case apps
    case addresses
    case shell(String)
    case listScripts
    case runScript(name: String, arguments: [String])
    case listJobs
    case killJob(Int)
    case schedule(ScheduleSpec, action: String)
    case listTasks
    case pauseTask(Int)
    case resumeTask(Int)
    case deleteTask(Int)
    case ask(String)
    case resetConversation
    case more
    /// 不带斜杠的普通消息。
    case plainText(String)
    /// 写法不对，附上该怎么写。
    case invalid(String)

    /// 执行它需要哪一项权限，nil 表示白名单里的人都能用。
    public var requiredPermission: Permission? {
        switch self {
        case .help, .more, .plainText, .invalid: return nil
        case .status, .top, .apps, .addresses: return .query
        case .shell: return .shell
        case .listScripts, .runScript: return .script
        case .listJobs, .killJob: return nil
        case .schedule, .listTasks, .pauseTask, .resumeTask, .deleteTask: return .schedule
        case .ask, .resetConversation: return .ai
        }
    }

    /// 能不能放进定时任务里。
    public var canBeScheduled: Bool {
        switch self {
        case .status, .top, .apps, .addresses, .shell, .runScript, .ask, .plainText: return true
        default: return false
        }
    }
}

public struct CommandParser: Sendable {
    private let fixSmartPunctuation: Bool

    public init(fixSmartPunctuation: Bool = true) { self.fixSmartPunctuation = fixSmartPunctuation }

    public func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> Command {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 中文输入法打出来的是全角斜杠。
        guard let first = text.first, first == "/" || first == "／" else { return .plainText(text) }
        let body = text.dropFirst()
        let name = body.prefix { !$0.isWhitespace }.lowercased()
        let rest = body.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)

        switch name {
        case "help", "h", "?", "？", "帮助":
            return .help
        case "status", "状态":
            return .status
        case "top", "进程":
            return .top
        case "apps", "应用":
            return .apps
        case "ip", "网络":
            return .addresses
        case "sh", "cmd", "命令":
            let command = fixSmartPunctuation ? ShellText.undoSmartPunctuation(rest) : rest
            return command.isEmpty ? .invalid("用法：/sh 命令，例如 /sh df -h") : .shell(command)
        case "scripts", "脚本":
            return .listScripts
        case "run", "运行":
            return parseRun(rest)
        case "jobs", "运行中":
            return .listJobs
        case "kill", "stop", "停止":
            return withID(rest, usage: "/kill 编号") { .killJob($0) }
        case "at":
            guard let (date, action) = ScheduleParser.moment(rest, now: now, calendar: calendar) else {
                return .invalid("用法：/at 时间 要做的事\n例如 /at 18:30 /run 备份\n或 /at 明天 9:00 开会\n或 /at 2027-01-02 09:00 交报告")
            }
            return makeSchedule(.once(date), action: action, usage: "/at 18:30 要做的事")
        case "in":
            guard let (seconds, action) = leadingDuration(rest) else {
                return .invalid("用法：/in 多久 要做的事\n例如 /in 10m 关火")
            }
            return makeSchedule(.once(now.addingTimeInterval(TimeInterval(seconds))), action: action, usage: "/in 10m 要做的事")
        case "every", "每":
            guard let (seconds, action) = leadingDuration(rest) else {
                return .invalid("用法：/every 多久 要做的事\n例如 /every 1h /status")
            }
            guard seconds >= ScheduleParser.minimumInterval else { return .invalid("间隔最短 1 分钟。") }
            return makeSchedule(.every(seconds: seconds), action: action, usage: "/every 1h 要做的事")
        case "daily", "每天":
            let words = rest.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
            guard let clock = words.first, let (hour, minute) = ScheduleParser.time(clock),
                  let cron = try? CronExpression("\(minute) \(hour) * * *")
            else { return .invalid("用法：/daily 时间 要做的事\n例如 /daily 9:00 /status") }
            return makeSchedule(.cron(cron), action: words.count > 1 ? words[1] : "", usage: "/daily 9:00 要做的事")
        case "cron":
            return parseCron(rest)
        case "tasks", "任务":
            return .listTasks
        case "pause", "暂停":
            return withID(rest, usage: "/pause 编号") { .pauseTask($0) }
        case "resume", "恢复":
            return withID(rest, usage: "/resume 编号") { .resumeTask($0) }
        case "del", "delete", "rm", "删除":
            return withID(rest, usage: "/del 编号") { .deleteTask($0) }
        case "ai", "ask", "问":
            return rest.isEmpty ? .invalid("用法：/ai 你的问题") : .ask(rest)
        case "new", "新对话":
            return .resetConversation
        case "more", "更多":
            return .more
        default:
            return .invalid("没有 /\(name) 这个指令。发 /help 看全部。")
        }
    }

    private func parseRun(_ rest: String) -> Command {
        let text = fixSmartPunctuation ? ShellText.undoSmartPunctuation(rest) : rest
        guard let words = ShellText.splitArguments(text) else { return .invalid("引号没有配对。") }
        guard let name = words.first else { return .invalid("用法：/run 脚本名 参数\n发 /scripts 看有哪些脚本。") }
        return .runScript(name: name, arguments: Array(words.dropFirst()))
    }

    private func parseCron(_ rest: String) -> Command {
        // 五段时间可以带引号，也可以不带。
        let quotes: Set<Character> = ["\"", "'", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}"]
        let words = rest.split(maxSplits: 5, whereSeparator: \.isWhitespace).map(String.init)
        guard words.count == 6 else {
            return .invalid("用法：/cron 分 时 日 月 星期 要做的事\n例如 /cron 0 9 * * 1-5 /status")
        }
        let fields = words.prefix(5).map { word in String(word.filter { !quotes.contains($0) }) }
        do {
            let cron = try CronExpression(fields.joined(separator: " "))
            return makeSchedule(.cron(cron), action: words[5], usage: "/cron 0 9 * * 1-5 要做的事")
        } catch {
            return .invalid(error.localizedDescription)
        }
    }

    private func makeSchedule(_ spec: ScheduleSpec, action: String, usage: String) -> Command {
        guard !action.isEmpty else { return .invalid("还缺要做的事。用法：\(usage)") }
        let inner = parse(action)
        if case .invalid(let reason) = inner { return .invalid("要做的事写得不对。\(reason)") }
        guard inner.canBeScheduled else { return .invalid("这个指令不能放进定时任务。") }
        return .schedule(spec, action: action)
    }

    private func leadingDuration(_ text: String) -> (seconds: Int, rest: String)? {
        let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, let seconds = ScheduleParser.duration(first) else { return nil }
        return (seconds, words.count > 1 ? words[1] : "")
    }

    private func withID(_ text: String, usage: String, _ make: (Int) -> Command) -> Command {
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard let id = Int(digits) else { return .invalid("用法：\(usage)") }
        return make(id)
    }
}

public enum HelpText {
    /// 只列出这个人能用的指令。
    public static func make(for permissions: Set<Permission>, plainTextGoesToAI: Bool) -> String {
        var sections: [String] = []
        if permissions.contains(.query) {
            sections.append("查询\n/status 状态总览\n/top 最占 CPU 的进程\n/apps 打开的 app\n/ip 网络地址")
        }
        if permissions.contains(.shell) {
            sections.append("命令\n/sh 命令")
        }
        if permissions.contains(.script) {
            sections.append("脚本\n/scripts 列出脚本\n/run 脚本名 参数")
        }
        if permissions.contains(.shell) || permissions.contains(.script) {
            sections.append("运行中\n/jobs 正在运行的\n/kill 编号")
        }
        if permissions.contains(.schedule) {
            sections.append("""
            定时
            /at 18:30 要做的事
            /in 10m 要做的事
            /every 1h 要做的事
            /daily 9:00 要做的事
            /cron 0 9 * * 1-5 要做的事
            /tasks 列出，/pause /resume /del 加编号
            """)
        }
        if permissions.contains(.ai) {
            let plain = plainTextGoesToAI ? "，不带斜杠直接发也行" : ""
            sections.append("大模型\n/ai 问题\(plain)\n/new 开始新对话")
        }
        sections.append("/more 看没发完的内容")
        return sections.joined(separator: "\n\n")
    }
}
