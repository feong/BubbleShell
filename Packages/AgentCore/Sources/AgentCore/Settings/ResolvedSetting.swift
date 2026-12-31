import Foundation

/// 几个脚本共用的一个值，在设置窗口里填一次。只交给声明了同名设置项的脚本。
public struct SharedVariable: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case text, number, duration, folder, secret

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .text: return "文字"
            case .number: return "数字"
            case .duration: return "时长"
            case .folder: return "文件夹"
            case .secret: return "密钥"
            }
        }
    }

    public var id: UUID
    public var name: String
    /// 是什么，给人看的。
    public var note: String
    public var kind: Kind
    /// 密钥的这里是空的，内容在钥匙串里。
    public var value: String

    public init(id: UUID = UUID(), name: String = "", note: String = "", kind: Kind = .text, value: String = "") {
        self.id = id
        self.name = name
        self.note = note
        self.kind = kind
        self.value = value
    }

    /// 填它的时候和脚本的设置项用一样的控件、一样的检查。
    public var setting: ScriptSetting {
        let kind: ScriptSetting.Kind
        switch self.kind {
        case .text: kind = .text
        case .number: kind = .number
        case .duration: kind = .duration
        case .folder: kind = .folder
        case .secret: kind = .secret
        }
        return ScriptSetting(name: name, kind: kind, question: note.isEmpty ? name : note)
    }
}

/// 一个设置项现在用的是什么。
public struct ResolvedSetting: Equatable, Sendable, Identifiable {
    public enum Source: Equatable, Sendable {
        /// 在这个脚本里单独填的。
        case own
        case shared
        /// 默认值，或者可以不填。
        case standard
        /// 必须填，还没填。
        case missing
    }

    public var id: String { setting.name }
    public var setting: ScriptSetting
    public var source: Source
    /// 存在钥匙串里的是 nil，要用时再去取。
    public var value: String?
    /// 填过的不合适了，说明原因和现在用的是什么。填过的还留着。
    public var problem: String?
}

extension AppSettings {
    /// 填了内容的共用变量。清空了的当作没有。
    public func sharedVariable(_ name: String) -> SharedVariable? {
        variables.first { $0.name == name && ($0.kind == .secret || !$0.value.isEmpty) }
    }

    /// 单独填的最先，其次是共用的，再其次是默认值。
    public func resolve(_ setting: ScriptSetting, of script: String) -> ResolvedSetting {
        let mine = self[script: script]
        let shared = sharedVariable(setting.name)
        guard setting.kind != .secret else {
            if mine.secrets.contains(setting.name) { return ResolvedSetting(setting: setting, source: .own) }
            if let shared { return ResolvedSetting(setting: setting, source: .shared, value: shared.kind == .secret ? nil : shared.value) }
            return ResolvedSetting(setting: setting, source: setting.isOptional ? .standard : .missing, value: setting.isOptional ? "" : nil)
        }
        var problem: String?
        if let text = mine.values[setting.name], !text.isEmpty || setting.kind == .text && setting.fallback != nil {
            do { return ResolvedSetting(setting: setting, source: .own, value: try setting.value(from: text)) } catch {
                problem = "填的“\(text)”不合适，\(error.localizedDescription)"
            }
        }
        if let shared {
            if shared.kind == .secret {
                problem = problem ?? "共用的 \(shared.name) 是密钥，脚本里声明成 secret 才能用。"
            } else {
                do { return ResolvedSetting(setting: setting, source: .shared, value: try setting.value(from: shared.value), problem: problem) } catch {
                    problem = problem ?? "共用的“\(shared.value)”不合适，\(error.localizedDescription)"
                }
            }
        }
        guard let fallback = setting.fallback else { return ResolvedSetting(setting: setting, source: .missing, problem: problem) }
        return ResolvedSetting(setting: setting, source: .standard, value: fallback, problem: problem.map { problem in
            problem + (fallback.isEmpty ? "现在当作没填。" : "现在用的是默认值“\(fallback)”。")
        })
    }

    public func resolve(_ script: ScriptInfo) -> [ResolvedSetting] { script.settings.map { resolve($0, of: script.fileName) } }

    /// 必须填还没填的。有的话，这个脚本不会运行。
    public func missingSettings(of script: ScriptInfo) -> [ScriptSetting] {
        resolve(script).filter { $0.source == .missing }.map(\.setting)
    }

    /// 以前填过，现在脚本里没有了的，或者从密钥改成了普通的、从普通的改成了密钥。不自动删，由用户清除。
    public func leftoverSettings(of script: ScriptInfo) -> [String] {
        let mine = self[script: script.fileName]
        let secrets = Set(script.settings.filter { $0.kind == .secret }.map(\.name))
        let plain = Set(script.settings.map(\.name)).subtracting(secrets)
        return Set(mine.values.keys).subtracting(plain).union(mine.secrets.subtracting(secrets)).sorted()
    }

    /// 哪些脚本在用一个共用变量：声明了同名的，又没有单独填。
    public func users(of variable: SharedVariable, in scripts: [ScriptInfo]) -> [ScriptInfo] {
        scripts.filter { script in
            script.settings.contains { $0.name == variable.name && resolve($0, of: script.fileName).source == .shared }
        }
    }

    // MARK: 跟着设置项的定时

    /// 间隔跟着哪个设置项。nil 表示那个设置项没有了，或者不是时长。
    public func followed(_ schedule: ScriptSchedule, in script: ScriptInfo) -> ScriptSetting? {
        script.settings.first { $0.name == schedule.follows && $0.kind == .duration }
    }

    /// 把跟着设置项的定时改成设置项现在的间隔。设置项没有了的，保持原来的间隔。
    public mutating func followSettings(of scripts: [ScriptInfo]) {
        for script in scripts {
            guard let schedules = self.scripts[script.fileName]?.schedules else { continue }
            for (index, schedule) in schedules.enumerated() {
                guard let setting = followed(schedule, in: script), let value = resolve(setting, of: script.fileName).value,
                      let seconds = ScheduleParser.duration(value)
                else { continue }
                let spec = ScheduleSpec.every(seconds: max(ScheduleParser.minimumInterval, seconds))
                if schedule.spec != spec { self.scripts[script.fileName]?.schedules[index].spec = spec }
            }
        }
    }
}
