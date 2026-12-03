import Foundation

public enum DictationStyle: String, Codable, CaseIterable, Sendable {
    case passthrough
    case terse
    case casual
    case polite

    public var title: String {
        switch self {
        case .passthrough: "그대로"
        case .terse: "짧은 지시문"
        case .casual: "반말 캐주얼"
        case .polite: "존댓말"
        }
    }
}

public struct DictationStyleRule: Codable, Equatable, Identifiable, Sendable {
    public var bundleID: String
    public var name: String
    public var style: DictationStyle
    public var id: String { bundleID.lowercased() }

    public init(bundleID: String, name: String, style: DictationStyle) {
        self.bundleID = bundleID
        self.name = name
        self.style = style
    }
}

public struct DictationStyles: Codable, Equatable, Sendable {
    public static let storageKey = "darvis.dictationStyles.v2"

    public private(set) var rules: [DictationStyleRule]

    public init(rules: [DictationStyleRule]) {
        self.rules = []
        for rule in rules { upsert(rule) }
    }

    public static var seed: DictationStyles {
        DictationStyles(rules: [
            DictationStyleRule(bundleID: "com.apple.Terminal", name: "터미널", style: .terse),
            DictationStyleRule(bundleID: "com.googlecode.iterm2", name: "iTerm2", style: .terse),
            DictationStyleRule(bundleID: "com.mitchellh.ghostty", name: "Ghostty", style: .terse),
            DictationStyleRule(bundleID: "com.panic.Prompt3", name: "Prompt", style: .terse),
            DictationStyleRule(bundleID: "com.anthropic.claudefordesktop", name: "Claude", style: .terse),
            DictationStyleRule(bundleID: "com.kakao.KakaoTalkMac", name: "카카오톡", style: .casual),
            DictationStyleRule(bundleID: "com.apple.mail", name: "Mail", style: .polite),
        ])
    }

    public static func load(_ defaults: UserDefaults = .standard) -> DictationStyles {
        guard let data = defaults.data(forKey: storageKey) else { return seed }
        guard let saved = try? JSONDecoder().decode(DictationStyles.self, from: data) else { return seed }
        return saved
    }

    public func save(_ defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    public func style(bundleID: String?) -> DictationStyle {
        guard let key = bundleID?.lowercased(), !key.isEmpty else { return .passthrough }
        return rules.first { $0.id == key }?.style ?? .passthrough
    }

    public mutating func upsert(_ rule: DictationStyleRule) {
        var rule = rule
        rule.bundleID = rule.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.bundleID.isEmpty else { return }
        if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { rule.name = rule.bundleID }
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.append(rule) }
    }

    public mutating func setStyle(_ style: DictationStyle, for bundleID: String) {
        guard let index = rules.firstIndex(where: { $0.id == bundleID.lowercased() }) else { return }
        rules[index].style = style
    }

    public mutating func remove(_ bundleID: String) {
        rules.removeAll { $0.id == bundleID.lowercased() }
    }

    private enum CodingKeys: String, CodingKey { case rules }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(rules: try container.decode([DictationStyleRule].self, forKey: .rules))
    }
}

public protocol DictationStyler: Sendable {
    func restyle(_ text: String, as style: DictationStyle) async throws -> String
}

public enum DictationRestyle {
    public static let timeLimit: Duration = .seconds(3)

    public static func run(_ heard: String, as style: DictationStyle, styler: any DictationStyler,
                           limit: Duration = timeLimit) async -> String {
        guard style != .passthrough, !heard.isEmpty else { return heard }
        let race = FirstAnswer()
        let result: String? = await withCheckedContinuation { continuation in
            race.attach(continuation)
            let work = Task { race.resolve(try? await styler.restyle(heard, as: style)) }
            Task { try? await Task.sleep(for: limit); race.resolve(nil); work.cancel() }
        }
        guard let result else { return heard }
        return accepted(result, heard: heard) ?? heard
    }

    private final class FirstAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        func attach(_ continuation: CheckedContinuation<String?, Never>) { lock.withLock { self.continuation = continuation } }
        func resolve(_ value: String?) {
            let pending = lock.withLock { () -> CheckedContinuation<String?, Never>? in
                defer { continuation = nil }
                return continuation
            }
            pending?.resume(returning: value)
        }
    }

    public static func accepted(_ output: String, heard: String) -> String? {
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("“", "”"), ("'", "'"), ("「", "」")]
        where text.count > 2 && text.hasPrefix(open) && text.hasSuffix(close) && !heard.hasPrefix(open) {
            text = String(text.dropFirst(open.count).dropLast(close.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, text.count <= heard.count * 2 + 20 else { return nil }
        guard protectedTokens(heard).allSatisfy(text.contains) else { return nil }
        return text
    }

    public static func protectedTokens(_ text: String) -> [String] {
        let pattern = "[./~-]*[A-Za-z0-9](?:[A-Za-z0-9_./:@#%+=~?&-]*[A-Za-z0-9/])?|\\.\\.+/?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
}

@MainActor
public final class DictationQueue {
    private var tail: Task<Void, Never>?

    public init() {}

    public func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await work()
        }
    }
}

public struct DictationFrontApp: Equatable, Sendable {
    public var processID: Int32
    public var bundleID: String?

    public init(processID: Int32, bundleID: String?) {
        self.processID = processID
        self.bundleID = bundleID
    }
}

public enum DictationTypeResult: Sendable { case typed, passwordField, noField, appSwitched }

@MainActor
public struct DictationDelivery {
    public static let passwordMessage = "비밀번호 칸 · 받아쓰기 건너뜀"
    public static let clipboardMessage = "입력 칸 없음 · 받아쓴 글 복사됨 · ⌘V로 붙여 넣기"

    public var frontApp: () -> DictationFrontApp?
    public var ownProcessID: Int32
    public var rules: () -> DictationStyles
    public var styler: any DictationStyler
    public var limit: Duration
    public var type: (String, DictationFrontApp?) async -> DictationTypeResult
    public var toDraft: (String) -> Void
    public var copy: (String) -> Void
    public var report: (String) -> Void

    public init(frontApp: @escaping () -> DictationFrontApp?, ownProcessID: Int32, rules: @escaping () -> DictationStyles,
                styler: any DictationStyler, limit: Duration = DictationRestyle.timeLimit,
                type: @escaping (String, DictationFrontApp?) async -> DictationTypeResult, toDraft: @escaping (String) -> Void,
                copy: @escaping (String) -> Void, report: @escaping (String) -> Void) {
        self.frontApp = frontApp
        self.ownProcessID = ownProcessID
        self.rules = rules
        self.styler = styler
        self.limit = limit
        self.type = type
        self.toDraft = toDraft
        self.copy = copy
        self.report = report
    }

    public func enqueue(_ heard: String, on queue: DictationQueue) {
        let target = frontApp()
        queue.enqueue { await deliver(heard, to: target) }
    }

    public func deliver(_ heard: String) async {
        await deliver(heard, to: frontApp())
    }

    public func deliver(_ heard: String, to target: DictationFrontApp?) async {
        if target?.processID == ownProcessID { toDraft(heard); return }
        let style = rules().style(bundleID: target?.bundleID)
        let text = await DictationRestyle.run(heard, as: style, styler: styler, limit: limit)
        if frontApp()?.processID != target?.processID {
            copy(text); report(Self.clipboardMessage); return
        }
        switch await type(text, target) {
        case .typed: return
        case .passwordField: report(Self.passwordMessage)
        case .noField, .appSwitched: copy(text); report(Self.clipboardMessage)
        }
    }
}
