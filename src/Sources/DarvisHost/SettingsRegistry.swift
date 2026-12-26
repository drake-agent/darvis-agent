import Foundation
import DarvisCore

public enum SettingRisk: String, Sendable {
    case direct
    case confirm
    case critical
}

public struct SettingOption: Sendable, Equatable {
    public let value: String
    public let title: String
    public let aliases: [String]
    public init(_ value: String, _ title: String, aliases: [String] = []) {
        self.value = value; self.title = title; self.aliases = aliases
    }
}

public enum SettingKind: Sendable {
    case toggle(defaultValue: Bool)
    case choice(defaultValue: String)
    case fraction(defaultValue: Double, step: Double, more: [String], less: [String])
    case color(defaultValue: String)
    case languages
    case voice(defaultValue: String)
    case identifier(defaultValue: String)
    case locked(page: String)
}

public struct SettingSpec: Sendable {
    public let id: String
    public let label: String
    public let risk: SettingRisk
    public let kind: SettingKind
    public let key: @Sendable () -> String?
    public let options: @Sendable () -> [SettingOption]
    public let unavailable: String
    public let followUp: (@Sendable (String, SettingsStore) -> [(key: String, value: Any?)])?
    public let aliases: [String]

    public init(id: String, label: String, risk: SettingRisk, kind: SettingKind, key: String?,
                options: [SettingOption] = [], followUp: (@Sendable (String, SettingsStore) -> [(key: String, value: Any?)])? = nil,
                aliases: [String] = []) {
        self.init(id: id, label: label, risk: risk, kind: kind, dynamicKey: { key }, options: { options }, followUp: followUp, aliases: aliases)
    }

    public init(id: String, label: String, risk: SettingRisk, kind: SettingKind, dynamicKey: @escaping @Sendable () -> String?,
                options: @escaping @Sendable () -> [SettingOption] = { [] }, unavailable: String = "지금은 바꿀 수 없어요.",
                followUp: (@Sendable (String, SettingsStore) -> [(key: String, value: Any?)])? = nil, aliases: [String] = []) {
        self.id = id; self.label = label; self.risk = risk; self.kind = kind; self.key = dynamicKey
        self.options = options; self.unavailable = unavailable; self.followUp = followUp; self.aliases = aliases
    }
}

public struct SettingsStore: Sendable {
    public let read: @Sendable (String) -> Any?
    public let write: @MainActor @Sendable (String, Any?) -> Void
    public init(read: @escaping @Sendable (String) -> Any?, write: @escaping @MainActor @Sendable (String, Any?) -> Void) {
        self.read = read; self.write = write
    }

    public static func defaults(_ defaults: UserDefaults) -> SettingsStore {
        nonisolated(unsafe) let store = defaults
        return SettingsStore(read: { store.object(forKey: $0) }, write: { key, value in
            if let value { store.set(value, forKey: key) } else { store.removeObject(forKey: key) }
        })
    }
}

public protocol SettingsChanging: Sendable {
    @MainActor func pin(_ call: SettingsCall) -> SettingsPin?
    func perform(_ call: SettingsCall) async -> String
    func perform(_ pin: SettingsPin) async -> String
}

extension SettingsChanging {
    @MainActor public func confirmation(for call: SettingsCall) -> String? { pin(call).flatMap { $0.asks ? $0.line : nil } }
}

public struct SettingsPin: @unchecked Sendable {
    public let line: String
    public let asks: Bool
    let action: Action

    enum Action {
        case refuse(String, page: String?)
        case change(spec: SettingSpec, key: String, writes: [(key: String, value: Any?)], snapshot: [(key: String, value: Any?)],
                    oneLanguage: Bool?, before: String, after: String)
        case undo(SettingsRegistry.UndoEntry?)
    }
}

final class SettingsSnapshot: @unchecked Sendable {
    private let live: SettingsStore
    private let liveOneLanguage: @Sendable () -> Bool
    private(set) var values: [(key: String, value: Any?)] = []
    private(set) var oneLanguageRead: Bool?

    init(_ live: SettingsStore, oneLanguage: @escaping @Sendable () -> Bool) { self.live = live; liveOneLanguage = oneLanguage }

    func read(_ key: String) -> Any? {
        if let seen = values.first(where: { $0.key == key }) { return seen.value }
        let value = live.read(key)
        values.append((key, value))
        return value
    }

    func oneLanguage() -> Bool {
        if let seen = oneLanguageRead { return seen }
        let value = liveOneLanguage()
        oneLanguageRead = value
        return value
    }

    var store: SettingsStore { SettingsStore(read: { self.read($0) }, write: { _, _ in }) }
}

public enum SettingsCall: Sendable, Equatable {
    case change(setting: String, value: String)
    case undo
    case options(setting: String)
}

public final class SettingsRegistry: SettingsChanging, @unchecked Sendable {
    public let specs: [SettingSpec]
    private let store: SettingsStore
    private let oneLanguage: @Sendable () -> Bool
    private let reduceTransparency: @Sendable () -> Bool
    private let openPage: @MainActor @Sendable (String) -> Void
    private let lock = NSLock()
    private var undoStack: [UndoEntry] = []

    struct UndoEntry {
        let id = UUID()
        let spec: SettingSpec
        let previous: [(key: String, value: Any?)]
        let applied: [(key: String, value: Any?)]
        let before: String
        let after: String
    }

    public init(specs: [SettingSpec], store: SettingsStore, oneLanguage: @escaping @Sendable () -> Bool = { false },
                reduceTransparency: @escaping @Sendable () -> Bool = { false },
                openPage: @escaping @MainActor @Sendable (String) -> Void = { _ in }) {
        self.specs = specs; self.store = store; self.oneLanguage = oneLanguage
        self.reduceTransparency = reduceTransparency; self.openPage = openPage
    }

    public static let maximumUndo = 20

    public func spec(_ name: String) -> SettingSpec? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return specs.first { $0.id.caseInsensitiveCompare(wanted) == .orderedSame }
            ?? specs.first { $0.label.caseInsensitiveCompare(wanted) == .orderedSame }
            ?? specs.first { $0.aliases.contains { $0.caseInsensitiveCompare(wanted) == .orderedSame } }
    }

    private var unknownMessage: String {
        "그런 설정은 없어요. 바꿀 수 있는 설정: " + specs.filter { $0.risk != .critical }.map { "\($0.id)(\($0.label))" }.joined(separator: ", ")
    }

    @MainActor public func pin(_ call: SettingsCall) -> SettingsPin? {
        switch call {
        case .change(let name, let value):
            return resolve(name, value)
        case .undo:
            let top = lock.withLock { undoStack.last }
            return SettingsPin(line: top.map { "설정 되돌리기: \($0.spec.label) \($0.after) → \($0.before)" } ?? "",
                               asks: top.map { $0.spec.risk != .confirm } ?? false, action: .undo(top))
        case .options:
            return nil
        }
    }

    public func perform(_ call: SettingsCall) async -> String {
        await MainActor.run { performOnMain(call) }
    }

    public static let followActiveConversationEngine: @Sendable (String, SettingsStore) -> [(key: String, value: Any?)] = { value, store in
        guard let chain = ConversationTurn.chain, let engine = ConversationEngine(rawValue: value) else { return [] }
        var writes: [(key: String, value: Any?)] = [
            (ConversationModelChoice.key(chain), engine.rawValue),
            (ConversationModelChoice.pickedKey(chain), true),
            (ConversationModelChoice.pickedAtKey(chain), 0.0)
        ]
        var superseded = (store.read(ConversationModelChoice.supersededPhoneKey(chain)) as? String ?? "")
            .split(separator: ",").map(String.init)
        if let prior = store.read(ConversationModelChoice.key(chain)) as? String, !prior.isEmpty, prior != engine.rawValue,
           !superseded.contains(prior) {
            superseded.append(prior)
        }
        superseded.removeAll { $0 == engine.rawValue }
        writes.append((ConversationModelChoice.supersededPhoneKey(chain), superseded.isEmpty ? nil : superseded.joined(separator: ",")))
        return writes
    }

    public func perform(_ pin: SettingsPin) async -> String {
        await MainActor.run { applyOnMain(pin) }
    }

    @MainActor func applyOnMain(_ pin: SettingsPin) -> String {
        switch pin.action {
        case .refuse(let message, let page):
            if let page { openPage(page) }
            return message
        case .undo(let top):
            return undo(top)
        case .change(let spec, let key, let writes, let snapshot, let oneLanguage, let before, let after):
            if case .fraction = spec.kind, reduceTransparency() { return Self.transparencyRefusal(spec) }
            guard spec.key() == key, oneLanguage.map({ $0 == self.oneLanguage() }) ?? true,
                  snapshot.allSatisfy({ isSame(store.read($0.key), $0.value) }) else { return ConversationTools.changedMeanwhile }
            let previous = writes.map { write in (key: write.key, value: snapshot.first { $0.key == write.key }?.value) }
            let meaningful = zip(writes, previous).filter { !$0.0.key.hasPrefix("darvis.conversation.engine.pickedAt.") }
            if meaningful.allSatisfy({ isSame($1.value, $0.value) }) || (writes.count == 1 && after == before) {
                return "\(spec.label): 이미 \(before)(으)로 되어 있어요. 바꾸지 않았어요."
            }
            let appliedWrites: [(key: String, value: Any?)] = writes.map { write in
                let value: Any? = write.key.hasPrefix("darvis.conversation.engine.pickedAt.") ? Date().timeIntervalSince1970 : write.value
                store.write(write.key, value)
                return (write.key, value)
            }
            if appliedWrites.contains(where: { $0.key.hasPrefix("darvis.conversation.engine.") }) {
                NotificationCenter.default.post(name: ConversationModelChoice.changed, object: nil)
            }
            lock.withLock {
                undoStack.append(UndoEntry(spec: spec, previous: previous, applied: appliedWrites, before: before, after: after))
                if undoStack.count > Self.maximumUndo { undoStack.removeFirst() }
            }
            return "\(spec.label): \(before) → \(after)"
        }
    }

    @MainActor private func resolve(_ name: String, _ value: String) -> SettingsPin {
        func refuse(_ message: String, page: String? = nil) -> SettingsPin { SettingsPin(line: "", asks: false, action: .refuse(message, page: page)) }
        guard let spec = spec(name) else { return refuse(unknownMessage) }
        if case .locked(let page) = spec.kind {
            return refuse("\(spec.label)은(는) 말로 바꿀 수 없어요. 설정 → \(page) 화면을 열었으니 직접 바꿔 주세요.", page: page)
        }
        guard spec.risk != .critical else { return refuse("\(spec.label)은(는) 말로 바꿀 수 없어요.") }
        guard let key = spec.key() else { return refuse("\(spec.label): \(spec.unavailable)") }
        if case .fraction = spec.kind, reduceTransparency() { return refuse(Self.transparencyRefusal(spec)) }
        let snapshot = SettingsSnapshot(store, oneLanguage: oneLanguage)
        let parsed: Parsed
        switch parse(spec, value, key: key, snapshot: snapshot) {
        case .success(let result): parsed = result
        case .failure(let refusal): return refuse("\(spec.label): 바꾸지 않았어요. \(refusal.message)")
        }
        var writes: [(key: String, value: Any?)] = [(key, parsed.stored)]
        if let followUp = spec.followUp { writes += followUp(parsed.stored.map { "\($0)" } ?? "", snapshot.store) }
        for write in writes { _ = snapshot.read(write.key) }
        let beforeValue: Any?
        if spec.id == "conversation_model", let chain = ConversationTurn.chain,
           let chainEngine = snapshot.read(ConversationModelChoice.key(chain)) as? String, !chainEngine.isEmpty {
            beforeValue = chainEngine
        } else {
            beforeValue = snapshot.read(key)
        }
        let before = storedTitle(spec, beforeValue), after = title(spec, parsed.stored)
        return SettingsPin(line: "설정 바꾸기: \(spec.label) → \(after)", asks: spec.risk == .confirm || after != before,
                           action: .change(spec: spec, key: key, writes: writes, snapshot: snapshot.values,
                                           oneLanguage: snapshot.oneLanguageRead, before: before, after: after))
    }

    private static func transparencyRefusal(_ spec: SettingSpec) -> String {
        "\(spec.label): macOS의 ‘투명도 줄이기’가 켜져 있어 바꿀 수 없어요. 시스템 설정 → 손쉬운 사용 → 디스플레이에서 끌 수 있어요."
    }

    @MainActor public func performOnMain(_ call: SettingsCall) -> String {
        switch call {
        case .change, .undo: return pin(call).map(applyOnMain) ?? ""
        case .options(let name): return describe(name)
        }
    }

    @MainActor private func undo(_ pinned: UndoEntry?) -> String {
        guard lock.withLock({ undoStack.last?.id }) == pinned?.id else { return ConversationTools.changedMeanwhile }
        guard let entry = pinned else { return "되돌릴 설정 변경이 없어요." }
        guard entry.spec.risk != .confirm else {
            return "\(entry.spec.label)은(는) 확인이 필요한 설정이라 되돌리기로는 바꾸지 않았어요. "
                + "되돌리려면 change_setting으로 \(entry.spec.id)를 ‘\(entry.before)’(으)로 바꿔 주세요 (화면에서 확인을 받아요)."
        }
        guard entry.applied.allSatisfy({ isSame(store.read($0.key), $0.value) }),
              lock.withLock({ () -> Bool in
                  guard undoStack.last?.id == entry.id else { return false }
                  undoStack.removeLast()
                  return true
              }) else { return ConversationTools.changedMeanwhile }
        for write in entry.previous { store.write(write.key, write.value) }
        return "\(entry.spec.label): \(entry.after) → \(entry.before) (되돌림)"
    }

    private func describe(_ name: String) -> String {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            return ConversationTools.limited("바꿀 수 있는 설정: " + specs.filter { $0.risk != .critical }.map { "\($0.id)(\($0.label))" }.joined(separator: ", ")
                + ". 말로 못 바꾸는 설정: " + specs.filter { $0.risk == .critical }.map(\.label).joined(separator: ", "))
        }
        guard let spec = spec(name) else { return unknownMessage }
        if case .locked(let page) = spec.kind { return "\(spec.label)은(는) 말로 바꿀 수 없어요. 설정 → \(page)에서 바꿔요." }
        guard spec.key() != nil else { return "\(spec.label): \(spec.unavailable)" }
        let allowed: String
        switch spec.kind {
        case .toggle: allowed = "켜기, 끄기"
        case .choice, .voice: allowed = spec.options().map(\.title).joined(separator: ", ")
        case .fraction(_, let step, let more, let less):
            allowed = "0~100% (\(Int((step * 100).rounded()))% 단위), ‘\(less.first ?? "")’ 또는 ‘\(more.first ?? "")’"
        case .color: allowed = spec.options().map(\.title).joined(separator: ", ") + ", 또는 #RRGGBB 색"
        case .languages:
            allowed = SpeechLanguages.options.map(\.title).joined(separator: ", ") + (oneLanguage() ? " 중 하나 (이 Mac 음성 인식은 한 언어만)" : " 중 하나 이상")
        case .identifier:
            let options = spec.options()
            allowed = options.isEmpty ? "목소리 ID (영문·숫자)" : options.map(\.title).joined(separator: ", ")
        case .locked: allowed = ""
        }
        return ConversationTools.limited("\(spec.label) (\(spec.id)) 지금: \(currentTitle(spec)). 고를 수 있는 값: \(allowed)")
    }

    struct Parsed { let stored: Any? }
    struct Refusal: Error { let message: String }

    func parse(_ spec: SettingSpec, _ raw: String, key: String, snapshot: SettingsSnapshot) -> Result<Parsed, Refusal> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 200 else { return .failure(Refusal(message: "값이 비었거나 너무 길어요.")) }
        switch spec.kind {
        case .toggle:
            guard let on = Self.toggle(value) else { return .failure(Refusal(message: "켜기 또는 끄기로 말해 주세요.")) }
            return .success(Parsed(stored: on))
        case .choice:
            let options = spec.options()
            switch Self.match(value, options) {
            case .one(let option): return .success(Parsed(stored: option.value))
            case .none, .many: return .failure(Refusal(message: "고를 수 있는 값: " + options.map(\.title).joined(separator: ", ")))
            }
        case .fraction(let defaultValue, let step, let more, let less):
            let current = (snapshot.read(key) as? NSNumber)?.doubleValue ?? defaultValue
            guard let target = Self.fraction(value, current: current, defaultValue: defaultValue, step: step, more: more, less: less) else {
                return .failure(Refusal(message: "0~100% 숫자나 ‘\(less.first ?? "")’, ‘\(more.first ?? "")’로 말해 주세요."))
            }
            return .success(Parsed(stored: target))
        case .color:
            let options = spec.options()
            if case .one(let option) = Self.match(value, options) { return .success(Parsed(stored: option.value)) }
            if let hex = Self.hex(value) { return .success(Parsed(stored: hex)) }
            return .failure(Refusal(message: "고를 수 있는 색: " + options.map(\.title).joined(separator: ", ") + ", 또는 #RRGGBB"))
        case .languages:
            return languages(value, key: key, snapshot: snapshot)
        case .voice:
            let options = spec.options()
            switch Self.match(value, options) {
            case .one(let option): return .success(Parsed(stored: option.value))
            case .many(let candidates):
                return .failure(Refusal(message: "여러 목소리가 맞아요. 하나를 골라 주세요: " + candidates.map(\.title).joined(separator: ", ")))
            case .none:
                return .failure(Refusal(message: "맞는 목소리가 없어요. 고를 수 있는 목소리: " + options.map(\.title).joined(separator: ", ")))
            }
        case .identifier:
            let options = spec.options()
            if !options.isEmpty {
                guard case .one(let option) = Self.match(value, options) else {
                    return .failure(Refusal(message: "고를 수 있는 값: " + options.map(\.title).joined(separator: ", ")))
                }
                return .success(Parsed(stored: option.value))
            }
            guard value.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil else {
                return .failure(Refusal(message: "목소리 ID는 영문·숫자·_·- 만 써요."))
            }
            return .success(Parsed(stored: value))
        case .locked:
            return .failure(Refusal(message: "말로 바꿀 수 없어요."))
        }
    }

    private func languages(_ value: String, key: String, snapshot: SettingsSnapshot) -> Result<Parsed, Refusal> {
        let named = Self.languageCodes(in: value)
        guard !named.isEmpty else {
            return .failure(Refusal(message: "고를 수 있는 언어: " + SpeechLanguages.options.map(\.title).joined(separator: ", ")))
        }
        let current = SpeechLanguages.parse(snapshot.read(key) as? String)
        let removing = value.range(of: #"빼|제거|끄|꺼|지워|remove|drop"#, options: [.regularExpression, .caseInsensitive]) != nil
        let adding = !removing && value.range(of: #"추가|더해|켜|넣어|\badd\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        var next: [String]
        if removing {
            next = current.filter { !named.contains($0) }
            guard !next.isEmpty else { return .failure(Refusal(message: "언어는 하나 이상 남아 있어야 해요.")) }
        } else if adding {
            next = snapshot.oneLanguage() ? [named[0]] : current + named.filter { !current.contains($0) }
        } else {
            guard !snapshot.oneLanguage() || named.count == 1 else {
                return .failure(Refusal(message: "‘이 Mac’ 음성 인식은 언어 하나만 알아들어요. 하나만 골라 주세요."))
            }
            next = named
        }
        return .success(Parsed(stored: SpeechLanguages.parse(next.joined(separator: ",")).joined(separator: ",")))
    }

    static func languageCodes(in value: String) -> [String] {
        let names: [String: [String]] = ["ko": ["한국어", "한국말", "korean"], "en": ["영어", "english"], "ja": ["일본어", "japanese"],
                                         "zh": ["중국어", "chinese"], "es": ["스페인어", "spanish"], "fr": ["프랑스어", "french"], "de": ["독일어", "german"]]
        let lowered = value.lowercased()
        let tokens = Set(lowered.split(whereSeparator: { !$0.isLetter }).map(String.init))
        return SpeechLanguages.options.compactMap { option in
            let words = [option.title.lowercased()] + (names[option.code] ?? [])
            return tokens.contains(option.code) || words.contains(where: { lowered.contains($0) }) ? option.code : nil
        }
    }

    static func toggle(_ value: String) -> Bool? {
        let lowered = value.lowercased()
        let tokens = Set(lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let off = lowered.range(of: #"끄|꺼|끔|끈다|비활성|사용 ?안|안 ?써|해제|그만"#, options: .regularExpression) != nil
            || !tokens.isDisjoint(with: ["off", "false", "no", "0", "disable", "disabled"])
        let on = lowered.range(of: #"켜|켬|켠다|활성|사용|써|쓰기"#, options: .regularExpression) != nil
            || !tokens.isDisjoint(with: ["on", "true", "yes", "1", "enable", "enabled"])
        if off { return false }
        return on ? true : nil
    }

    enum Match { case none, one(SettingOption), many([SettingOption]) }

    static func match(_ raw: String, _ options: [SettingOption]) -> Match {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func names(_ option: SettingOption) -> [String] { ([option.value, option.title] + option.aliases).map { $0.lowercased() } }
        let exact = options.filter { names($0).contains(value) }
        if exact.count == 1 { return .one(exact[0]) }
        if exact.count > 1 { return .many(exact) }
        guard value.count >= 2 else { return .none }
        let compact = value.replacingOccurrences(of: " ", with: "")
        let partial = options.filter { option in
            names(option).contains { name in
                guard name.count >= 2 else { return false }
                let squeezed = name.replacingOccurrences(of: " ", with: "")
                return name.contains(value) || value.contains(name) || squeezed.contains(compact) || compact.contains(squeezed)
            }
        }
        if partial.count == 1 { return .one(partial[0]) }
        return partial.isEmpty ? .none : .many(partial)
    }

    static func fraction(_ value: String, current: Double, defaultValue: Double, step: Double, more: [String], less: [String]) -> Double? {
        func snap(_ number: Double) -> Double { ((min(1, max(0, number)) / step).rounded() * step * 1000).rounded() / 1000 }
        let lowered = value.lowercased()
        let digits = lowered.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "퍼센트", with: "")
            .trimmingCharacters(in: .whitespaces)
        if let number = Double(digits), number.isFinite {
            let fraction = lowered.contains("%") || lowered.contains("퍼센트") || number > 1 ? number / 100 : number
            guard (0...1).contains(fraction) else { return nil }
            return snap(fraction)
        }
        if lowered.contains("기본") || lowered.contains("default") { return snap(defaultValue) }
        let fewer = lowered.contains("덜")
        var rest = lowered, up = false, down = false
        for (word, isMore) in (more.map { ($0.lowercased(), true) } + less.map { ($0.lowercased(), false) })
            .sorted(by: { $0.0.count > $1.0.count }) where !word.isEmpty && rest.contains(word) {
            if isMore { up = true } else { down = true }
            rest = rest.replacingOccurrences(of: word, with: " ")
        }
        guard up != down else { return nil }
        let sign: Double = (up ? 1 : -1) * (fewer ? -1 : 1)
        if lowered.contains("최대") || lowered.contains("가장") || lowered.contains("완전") { return sign > 0 ? 1 : 0 }
        return snap(current + sign * 0.15)
    }

    static func hex(_ value: String) -> String? {
        var digits = Substring(value.trimmingCharacters(in: .whitespaces))
        if digits.hasPrefix("#") { digits = digits.dropFirst() }
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + digits.uppercased()
    }

    private func currentTitle(_ spec: SettingSpec) -> String {
        guard let key = spec.key() else { return "없음" }
        return storedTitle(spec, store.read(key))
    }

    private func storedTitle(_ spec: SettingSpec, _ stored: Any?) -> String {
        switch spec.kind {
        case .toggle(let defaultValue): return ((stored as? NSNumber)?.boolValue ?? defaultValue) ? "켬" : "끔"
        case .fraction(let defaultValue, _, _, _):
            return "\(Int((((stored as? NSNumber)?.doubleValue ?? defaultValue) * 100).rounded()))%"
        case .choice(let defaultValue), .voice(let defaultValue), .identifier(let defaultValue), .color(let defaultValue):
            return title(spec, (stored as? String) ?? defaultValue)
        case .languages:
            let codes = SpeechLanguages.parse(stored as? String)
            return codes.compactMap { code in SpeechLanguages.options.first { $0.code == code }?.title }.joined(separator: ", ")
        case .locked: return ""
        }
    }

    private func title(_ spec: SettingSpec, _ stored: Any?) -> String {
        switch spec.kind {
        case .toggle: return ((stored as? Bool) ?? false) ? "켬" : "끔"
        case .fraction: return "\(Int((((stored as? Double) ?? 0) * 100).rounded()))%"
        case .languages:
            return SpeechLanguages.parse(stored as? String).compactMap { code in SpeechLanguages.options.first { $0.code == code }?.title }
                .joined(separator: ", ")
        default:
            let text = (stored as? String) ?? ""
            return spec.options().first { $0.value == text }?.title ?? (text.isEmpty ? "기본" : text)
        }
    }

    private func isSame(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (let a as NSNumber, let b as NSNumber): return a == b
        case (let a as String, let b as String): return a == b
        case (let a as Bool, let b as Bool): return a == b
        default: return false
        }
    }
}
