import Foundation
import DarvisCore

public struct MomentApp: Sendable, Equatable {
    public let name: String
    public let bundleID: String
    public let pid: Int32?
    public init(name: String, bundleID: String, pid: Int32? = nil) { self.name = name; self.bundleID = bundleID; self.pid = pid }
}

public struct MomentFocus: Sendable, Equatable {
    public let windowTitle: String?
    public let selectedText: String?
    public let secure: Bool
    public init(windowTitle: String?, selectedText: String?, secure: Bool) {
        self.windowTitle = windowTitle; self.selectedText = selectedText; self.secure = secure
    }
}

public struct MomentEvent: Sendable, Equatable {
    public let title: String
    public let start: Date
    public init(title: String, start: Date) { self.title = title; self.start = start }
}

public protocol MomentProbing: Sendable {
    func frontApp() async -> MomentApp?
    func focus(pid: Int32) async -> MomentFocus?
    func clipboard() async -> String?
    func nextEvent(within: TimeInterval) async -> MomentEvent?
    func ambient(bundleID: String, pid: Int32) async -> AmbientRead?
}

extension MomentProbing {
    public func ambient(bundleID: String, pid: Int32) async -> AmbientRead? { nil }
}

public struct MomentSnapshot: Sendable, Equatable {
    public var frontApp: MomentApp?
    public var windowTitle: String?
    public var selectedText: String?
    public var clipboard: String?
    public var nextEvent: MomentEvent?
    public var ambient: AmbientSummary?
    public var capturedAt: Date
    public var dropped: [String] = []
    public var elapsedMilliseconds = 0

    public init(frontApp: MomentApp? = nil, windowTitle: String? = nil, selectedText: String? = nil, clipboard: String? = nil,
                nextEvent: MomentEvent? = nil, capturedAt: Date = Date()) {
        self.frontApp = frontApp; self.windowTitle = windowTitle; self.selectedText = selectedText
        self.clipboard = clipboard; self.nextEvent = nextEvent; self.capturedAt = capturedAt
    }

    public var minutesUntilNextEvent: Int? {
        nextEvent.map { max(0, Int(($0.start.timeIntervalSince(capturedAt) / 60).rounded())) }
    }

    public var payload: [String: Any] {
        var result: [String: Any] = [:]
        if let frontApp { result["frontApp"] = ["name": frontApp.name, "bundleID": frontApp.bundleID] }
        if let windowTitle { result["windowTitle"] = windowTitle }
        if let selectedText { result["selectedText"] = selectedText }
        if let clipboard { result["clipboard"] = clipboard }
        if let nextEvent, let minutes = minutesUntilNextEvent {
            result["nextEvent"] = ["title": nextEvent.title, "start": Self.clock(nextEvent.start), "minutesUntil": minutes]
        }
        if let ambient, !ambient.isEmpty { result["ambient"] = ambient.payload }
        return result
    }

    public var plainLine: String {
        var parts: [String] = []
        if let frontApp { parts.append("앱 \(frontApp.name)") }
        if let windowTitle { parts.append("창 \"\(windowTitle)\"") }
        if let selectedText { parts.append("선택한 글 \"\(String(selectedText.prefix(300)))\"") }
        if let clipboard { parts.append("방금 복사한 글 \"\(String(clipboard.prefix(200)))\"") }
        if let nextEvent, let minutes = minutesUntilNextEvent { parts.append("다음 일정 \(nextEvent.title) \(Self.clock(nextEvent.start)) (\(minutes)분 뒤)") }
        if let line = ambient?.plainLine, !line.isEmpty { parts.append(line) }
        return parts.isEmpty ? "" : "[지금 화면: " + parts.joined(separator: " · ") + "]"
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

public struct MomentContext: Sendable {
    public static let enabledKey = "darvis.context.enabled"
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static let budget: Duration = .milliseconds(150)
    public static let deadline: Duration = .milliseconds(140)
    public static let clipboardWindow: TimeInterval = 300
    public static let eventWindow: TimeInterval = 12 * 3600
    static let titleLimit = 200, selectedLimit = 2_000, clipboardLimit = 1_000, eventTitleLimit = 200

    static let blockedBundleIDs: Set<String> = ["com.agilebits.onepassword7", "com.agilebits.onepassword-osx", "com.1password.1password",
                                                "com.bitwarden.desktop", "com.apple.keychainaccess", "com.apple.passwords",
                                                "com.dashlane.dashlane", "com.dashlane.dashlanephonefinal", "com.lastpass.lastpassmacdesktop",
                                                "com.lastpass.lastpass", "org.keepassxc.keepassxc", "app.darvis", "app.darvis.guest"]
    static let blockedWords = ["1password", "onepassword", "bitwarden", "dashlane", "lastpass", "keepassxc", "keychain access", "키체인 접근"]

    public static func isBlocked(_ app: MomentApp, ownBundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        let id = String(String.UnicodeScalarView(app.bundleID.unicodeScalars.prefix(256))).lowercased(),
            name = String(String.UnicodeScalarView(app.name.unicodeScalars.prefix(256))).lowercased()
        if blockedBundleIDs.contains(id) || (ownBundleID.map { $0.lowercased() == id } ?? false) { return true }
        if id.hasPrefix("app.darvis") || (id == "com.apple.passwords" || name == "passwords" || name == "암호") { return true }
        return blockedWords.contains { id.contains($0.replacingOccurrences(of: " ", with: "")) || name.contains($0) }
    }

    public static func clipboardRecent(lastChange: Date?, now: Date = Date()) -> Bool {
        guard let lastChange else { return false }
        let age = now.timeIntervalSince(lastChange)
        return age >= 0 && age <= clipboardWindow
    }

    public static func acceptClipboard(tracked: Int?, before: Int, after: Int, typesBefore: [String], typesAfter: [String]) -> Bool {
        guard let tracked, tracked == before, before == after else { return false }
        return !(typesBefore + typesAfter).contains { concealedTypes.contains($0) }
    }
    public static let concealedTypes: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                                                     "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"]

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        settingEnabled(defaults) && (callOverride ?? true)
    }

    public static func settingEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        enabledSetting.value(in: defaults)
    }

    public static var callOverride: Bool? {
        get { overrideLock.withLock { overrideValue } }
        set { overrideLock.withLock { overrideValue = newValue } }
    }
    private static let overrideLock = NSLock()
    nonisolated(unsafe) private static var overrideValue: Bool?

    let probes: any MomentProbing
    let deadline: Duration
    let budget: Duration
    let enabled: @Sendable () -> Bool
    let ownBundleID: String?
    let startTimer: @Sendable (Duration, @escaping @Sendable () -> Void) -> Void

    public init(probes: any MomentProbing, deadline: Duration = MomentContext.deadline, budget: Duration = MomentContext.budget,
                ownBundleID: String? = Bundle.main.bundleIdentifier,
                enabled: @escaping @Sendable () -> Bool = { MomentContext.isEnabled() },
                startTimer: @escaping @Sendable (Duration, @escaping @Sendable () -> Void) -> Void = MomentContext.startTimer) {
        self.probes = probes; self.deadline = deadline; self.budget = budget; self.enabled = enabled; self.ownBundleID = ownBundleID
        self.startTimer = startTimer
    }

    /// Calls `fire` once `deadline` has passed, on a strict zero-leeway dispatch timer: `Task.sleep` overshoots by tens of
    /// milliseconds, more than the gap between `deadline` and `budget`, and the moment would then be dropped as late.
    public static func startTimer(_ deadline: Duration, fire: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + .nanoseconds(Int(deadline / .nanoseconds(1))), leeway: .nanoseconds(0))
        timer.setEventHandler { timer.cancel(); fire() }
        timer.resume()
    }

    public func capture(now: Date = Date()) async -> MomentSnapshot? {
        guard enabled() else { return nil }
        let started = ContinuousClock.now
        let raw = await collect()
        guard enabled() else { return nil }
        var snapshot = Self.filter(raw, now: now, ownBundleID: ownBundleID, until: started + budget)
        snapshot?.elapsedMilliseconds = Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())
        return snapshot
    }

    public func collect() async -> MomentCollection {
        let clock = ContinuousClock(), started = clock.now
        let box = MomentCollector()
        let probes = self.probes, own = ownBundleID
        Task.detached {
            let app = await probes.frontApp()
            box.set { $0.app = app; $0.answered.insert("frontApp") }
            guard let app, let pid = app.pid, !MomentContext.isBlocked(app, ownBundleID: own) else {
                box.set { $0.answered.formUnion(["focus", "ambient"]) }; return
            }
            Task.detached {
                let read = await probes.ambient(bundleID: app.bundleID, pid: pid)
                box.set { $0.ambient = read; $0.answered.insert("ambient") }
            }
            let focus = await probes.focus(pid: pid)
            let again = await probes.frontApp()
            let same = again?.pid == pid && again?.bundleID == app.bundleID
            box.set { $0.focus = focus; $0.frontChanged = !same; $0.answered.insert("focus") }
        }
        Task.detached { let text = await probes.clipboard(); box.set { $0.clipboard = text; $0.answered.insert("clipboard") } }
        Task.detached {
            let event = await probes.nextEvent(within: MomentContext.eventWindow)
            box.set { $0.event = event; $0.answered.insert("nextEvent") }
        }
        await box.wait(for: deadline, startTimer: startTimer)
        var result = box.freeze()
        result.elapsedMilliseconds = Int(((clock.now - started) / .milliseconds(1)).rounded())
        return result
    }

    public static func filter(_ raw: MomentCollection, now: Date, ownBundleID: String?, until: ContinuousClock.Instant? = nil) -> MomentSnapshot? {
        guard raw.answered.contains("frontApp"), let app = raw.app, !isBlocked(app, ownBundleID: ownBundleID) else { return nil }
        guard raw.answered.contains("focus"), let focus = raw.focus, !focus.secure, !raw.frontChanged else { return nil }
        func clean(_ text: String?, limit: Int) -> String? {
            if let until, ContinuousClock.now >= until { return nil }
            let cleaned = MomentContext.clean(text, limit: limit)
            if let until, ContinuousClock.now >= until { return nil }
            return cleaned
        }
        if let until, ContinuousClock.now >= until { return nil }
        var snapshot = MomentSnapshot(frontApp: MomentApp(name: MomentContext.clean(app.name, limit: 120) ?? app.bundleID, bundleID: app.bundleID),
                                      capturedAt: now)
        if let until, ContinuousClock.now >= until { return nil }
        snapshot.windowTitle = clean(focus.windowTitle, limit: titleLimit)
        snapshot.selectedText = clean(focus.selectedText, limit: selectedLimit)
        snapshot.clipboard = clean(raw.clipboard, limit: clipboardLimit)
        if let event = raw.event, event.start >= now.addingTimeInterval(-60), event.start <= now.addingTimeInterval(eventWindow),
           let title = clean(event.title, limit: eventTitleLimit) {
            snapshot.nextEvent = MomentEvent(title: title, start: event.start)
        }
        if let read = raw.ambient, !read.answer.sensitive {
            let summary = AmbientSummary.from(read.answer, appName: snapshot.frontApp?.name ?? app.bundleID, secondHand: read.secondHand,
                                              clean: { clean($0, limit: $1) })
            if !summary.isEmpty, until.map({ ContinuousClock.now < $0 }) ?? true { snapshot.ambient = summary }
        }
        snapshot.dropped = ["frontApp", "focus", "clipboard", "nextEvent", "ambient"].filter { !raw.answered.contains($0) }
        snapshot.elapsedMilliseconds = raw.elapsedMilliseconds
        return snapshot
    }

    package static func clean(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let trimmed = byteCapped(text, limit * 4 + 64).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !SecretText.isSecret(trimmed) else { return nil }
        let printable = String(String.UnicodeScalarView(trimmed.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t"
        }))
        return printable.count > limit ? String(printable.prefix(limit)) + "…" : printable
    }
}

extension MomentContext {
    public struct TextRange: Sendable, Equatable {
        public let location: Int
        public let length: Int
        public init(location: Int, length: Int) { self.location = location; self.length = length }
    }

    public static func validSelection(raw: String?, before: TextRange?, after: TextRange?) -> String? {
        guard let raw, let before, let after, before == after, before.location >= 0, before.length > 0,
              raw.utf16.count == before.length else { return nil }
        return raw
    }

    package static func byteCapped(_ text: String, _ bytes: Int) -> String {
        var scalars = String.UnicodeScalarView(), used = 0
        for scalar in text.unicodeScalars {
            let size = String(scalar).utf8.count
            guard used + size <= bytes else { break }
            scalars.append(scalar); used += size
        }
        return String(scalars)
    }
}

public struct MomentCollection: Sendable {
    public var app: MomentApp?
    public var focus: MomentFocus?
    public var clipboard: String?
    public var event: MomentEvent?
    public var ambient: AmbientRead?
    public var answered: Set<String> = []
    public var frontChanged = false
    public var elapsedMilliseconds = 0
    public init(app: MomentApp? = nil, focus: MomentFocus? = nil, clipboard: String? = nil, event: MomentEvent? = nil,
                answered: Set<String> = [], frontChanged: Bool = false, elapsedMilliseconds: Int = 0) {
        self.app = app; self.focus = focus; self.clipboard = clipboard; self.event = event
        self.answered = answered; self.frontChanged = frontChanged; self.elapsedMilliseconds = elapsedMilliseconds
    }
}

private final class MomentCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var value = MomentCollection()
    private var frozen = false
    private var continuation: CheckedContinuation<Void, Never>?
    private static let all: Set<String> = ["frontApp", "focus", "clipboard", "nextEvent", "ambient"]

    func set(_ change: (inout MomentCollection) -> Void) {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            guard !frozen else { return nil }
            change(&value)
            guard value.answered == Self.all, let waiting = continuation else { return nil }
            continuation = nil
            return waiting
        }
        waiting?.resume()
    }

    func wait(for deadline: Duration, startTimer: @Sendable (Duration, @escaping @Sendable () -> Void) -> Void) async {
        await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in
                if value.answered == Self.all { return true }
                continuation = waiting
                return false
            }
            if ready { waiting.resume(); return }
            startTimer(deadline) { [weak self] in
                guard let self else { return }
                let late: CheckedContinuation<Void, Never>? = self.lock.withLock {
                    let pending = self.continuation
                    self.continuation = nil
                    return pending
                }
                late?.resume()
            }
        }
    }

    func freeze() -> MomentCollection { lock.withLock { frozen = true; return value } }
}
