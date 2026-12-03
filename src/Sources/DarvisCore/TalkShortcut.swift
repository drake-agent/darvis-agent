import Foundation

public struct TalkShortcut: Equatable, Sendable {
    public static let command: UInt32 = 0x100, shift: UInt32 = 0x200, option: UInt32 = 0x800, control: UInt32 = 0x1000
    public static let allModifiers = command | shift | option | control
    public static let modifiersOnly: UInt32 = 0xFFFF
    public static let storageKey = "darvis.talkShortcut"
    public static let standard = TalkShortcut(modifiers: control | option)
    public static let legacyLetter = TalkShortcut(keyCode: 2, modifiers: control | option, key: "D")
    public static let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]

    public enum Role: String, CaseIterable, Sendable {
        case voice, point, dictate
        public var storageKey: String {
            switch self {
            case .voice: TalkShortcut.storageKey
            case .point: "darvis.pointShortcut"
            case .dictate: "darvis.dictateShortcut"
            }
        }
        public var standard: TalkShortcut {
            switch self {
            case .voice: TalkShortcut.standard
            case .point: TalkShortcut(modifiers: control | shift)
            case .dictate: TalkShortcut(modifiers: option | command)
            }
        }
        public var title: String {
            switch self {
            case .voice: "말하기"
            case .point: "가리키며 말하기"
            case .dictate: "받아쓰기"
            }
        }
        public var points: Bool { self == .point }
        public var dictates: Bool { self == .dictate }
    }

    public let keyCode: UInt32
    public let modifiers: UInt32
    public let key: String

    public init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.allModifiers
        self.key = key
    }

    public init(modifiers: UInt32) { self.init(keyCode: Self.modifiersOnly, modifiers: modifiers, key: "") }

    public var isModifierOnly: Bool { keyCode == Self.modifiersOnly }

    public var stored: String { isModifierOnly ? "mod:\(modifiers)" : "\(keyCode):\(modifiers):\(key)" }

    public init?(stored: String) {
        if stored.hasPrefix("mod:"), let mask = UInt32(stored.dropFirst(4)) {
            self.init(modifiers: mask)
            guard acceptable else { return nil }
            return
        }
        let parts = stored.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let code = UInt32(parts[0]), let mask = UInt32(parts[1]), !parts[2].isEmpty, code < 128 else { return nil }
        self.init(keyCode: code, modifiers: mask, key: String(parts[2]))
        guard acceptable else { return nil }
    }

    public var display: String {
        var text = ""
        if modifiers & Self.control != 0 { text += "⌃" }
        if modifiers & Self.option != 0 { text += "⌥" }
        if modifiers & Self.shift != 0 { text += "⇧" }
        if modifiers & Self.command != 0 { text += "⌘" }
        return text + key
    }

    public var spoken: String {
        var parts: [String] = []
        if modifiers & Self.control != 0 { parts.append("Ctrl") }
        if modifiers & Self.option != 0 { parts.append("Option") }
        if modifiers & Self.shift != 0 { parts.append("Shift") }
        if modifiers & Self.command != 0 { parts.append("Command") }
        if !key.isEmpty { parts.append(key) }
        return parts.joined(separator: " + ")
    }

    public static func modifierCount(_ mask: UInt32) -> Int { (mask & allModifiers).nonzeroBitCount }

    public var acceptable: Bool {
        if isModifierOnly { return Self.modifierCount(modifiers) == 2 }
        return modifiers & (Self.command | Self.option | Self.control) != 0 || Self.functionKeys.contains(keyCode)
    }

    public static func load(_ role: Role, _ defaults: UserDefaults = .standard) -> TalkShortcut {
        let migrated = "darvis.talkShortcut.modifierHolds"
        if !defaults.bool(forKey: migrated) {
            if defaults.string(forKey: storageKey) == legacyLetter.stored { defaults.removeObject(forKey: storageKey) }
            defaults.set(true, forKey: migrated)
        }
        let loaded = defaults.string(forKey: role.storageKey).flatMap(TalkShortcut.init(stored:)) ?? role.standard
        guard let index = Role.allCases.firstIndex(of: role), index > 0 else { return loaded }
        let earlier = Role.allCases[..<index].map { load($0, defaults) }
        guard earlier.contains(loaded) else { return loaded }
        let defaults = [role.standard] + Role.allCases.map(\.standard)
        return defaults.first { !earlier.contains($0) } ?? loaded
    }

    public func save(_ role: Role, _ defaults: UserDefaults = .standard) {
        if self == role.standard { defaults.removeObject(forKey: role.storageKey) } else { defaults.set(stored, forKey: role.storageKey) }
    }
}

public struct ModifierHoldDetector: Sendable {
    public enum Event: Equatable, Sendable {
        case arm(TalkShortcut.Role)
        case cancel
        case begin(TalkShortcut.Role), end(TalkShortcut.Role)
    }
    public static let delay: TimeInterval = 0.2

    private enum State: Equatable { case idle, arming(TalkShortcut.Role, mask: UInt32, since: TimeInterval), blocked, active(TalkShortcut.Role, mask: UInt32) }
    private var state: State = .idle
    public var pairs: [TalkShortcut.Role: UInt32]

    public init(pairs: [TalkShortcut.Role: UInt32]) { self.pairs = pairs }

    public var isActive: Bool { if case .active = state { return true }; return false }
    public var dueAt: TimeInterval? { if case .arming(_, _, let since) = state { return since + Self.delay }; return nil }

    public mutating func flagsChanged(_ raw: UInt32, at time: TimeInterval) -> Event? {
        let mask = raw & TalkShortcut.allModifiers
        switch state {
        case .idle:
            if let role = pairs.first(where: { $0.value == mask })?.key { state = .arming(role, mask: mask, since: time); return .arm(role) }
        case .arming(_, let pair, _):
            guard mask != pair else { return nil }
            state = mask == 0 ? .idle : .blocked
            return .cancel
        case .blocked:
            if mask == 0 { state = .idle }
        case .active(let role, let pair):
            if mask & pair != pair {
                state = mask == 0 ? .idle : .blocked
                return .end(role)
            }
        }
        return nil
    }

    public mutating func keyDown(at time: TimeInterval) -> Event? {
        guard case .arming = state else { return nil }
        state = .blocked
        return .cancel
    }

    public mutating func tick(at time: TimeInterval) -> Event? {
        guard case .arming(let role, let pair, let since) = state, time - since >= Self.delay - 0.001 else { return nil }
        state = .active(role, mask: pair)
        return .begin(role)
    }

    public mutating func reset() { state = state == .idle ? .idle : .blocked }
}

public struct AccessibilityGrantWatch: Sendable {
    private var trusted: Bool

    public init(trusted: Bool) { self.trusted = trusted }

    public mutating func update(trusted: Bool) -> Bool {
        defer { self.trusted = trusted }
        return !self.trusted && trusted
    }
}

extension PointingMarkers {
    public static func needsPointerCrop(picturesSaved: Int, drewStroke: Bool, cursorOverDarvis: Bool) -> Bool {
        picturesSaved == 0 && !drewStroke && !cursorOverDarvis
    }
}
