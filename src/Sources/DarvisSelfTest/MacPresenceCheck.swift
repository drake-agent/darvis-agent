import Foundation
import DarvisCore
import DarvisHost

private final class ProbeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var frontCalls = 0
    private(set) var focusPIDs: [Int32] = []
    func nextFront() -> Int { lock.withLock { frontCalls += 1; return frontCalls } }
    func focused(_ pid: Int32) { lock.withLock { focusPIDs.append(pid) } }
    var pids: [Int32] { lock.withLock { focusPIDs } }
}

private final class ProbeReturns: @unchecked Sendable {
    private let lock = NSLock()
    private var returned: Set<String> = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private static let fast: Set<String> = ["focus", "clipboard"]
    func mark(_ probe: String) {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            returned.insert(probe)
            guard returned.isSuperset(of: Self.fast) else { return [] }
            defer { waiting = [] }
            return waiting
        }
        ready.forEach { $0.resume() }
    }
    func has(_ probe: String) -> Bool { lock.withLock { returned.contains(probe) } }
    private var asked: [Duration] = []
    func waited(_ deadline: Duration) { lock.withLock { asked.append(deadline) } }
    var deadlines: [Duration] { lock.withLock { asked } }
    func fastAnswered() async {
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in
                if returned.isSuperset(of: Self.fast) { return true }
                waiting.append(next)
                return false
            }
            if ready { next.resume() }
        }
    }
}

private final class SettingReads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

private struct FakeMomentProbes: MomentProbing, @unchecked Sendable {
    var app: MomentApp? = MomentApp(name: "Safari", bundleID: "com.apple.Safari", pid: 42)
    var switchTo: MomentApp?
    let log = ProbeLog()
    let returns = ProbeReturns()
    var focusValue: MomentFocus? = MomentFocus(windowTitle: "ESPN - Scores", selectedText: "Shohei Ohtani hits 50th", secure: false)
    var clip: String? = "https://www.espn.com/mlb"
    var event: MomentEvent? = MomentEvent(title: "팀 회의", start: Date().addingTimeInterval(25 * 60))
    var focusDelay: Duration = .zero
    var eventDelay: Duration = .zero
    var clipDelay: Duration = .zero

    func frontApp() async -> MomentApp? {
        guard log.nextFront() > 1 else { return app }
        returns.mark("focus")
        return switchTo ?? app
    }
    func focus(pid: Int32) async -> MomentFocus? {
        log.focused(pid)
        if focusDelay > .zero { try? await Task.sleep(for: focusDelay) }
        return focusValue
    }
    func clipboard() async -> String? { if clipDelay > .zero { try? await Task.sleep(for: clipDelay) }; returns.mark("clipboard"); return clip }
    func nextEvent(within: TimeInterval) async -> MomentEvent? {
        if eventDelay > .zero { try? await Task.sleep(for: eventDelay) }
        returns.mark("nextEvent")
        return event
    }
}

final class FakeHandle: WalkHandle, @unchecked Sendable {
    let token: UUID
    init(token: UUID) { self.token = token }
}

actor FakePresence: MacPresenceDriver {
    nonisolated let homeDirectory = "/Users/test"
    var trusted = true
    var calendar = true
    var elements: [UIElementInfo] = [UIElementInfo(role: "AXButton", title: "새 채팅", id: 0), UIElementInfo(role: "AXButton", title: "Send", id: 1),
                                     UIElementInfo(role: "AXTextField", title: "메시지", id: 2), UIElementInfo(role: "AXButton", title: "설정", enabled: false, id: 3),
                                     UIElementInfo(role: "AXLink", title: "Scores", id: 4), UIElementInfo(role: "AXButton", title: "새 채팅 보관함", id: 5),
                                     UIElementInfo(role: "AXCell", title: "Delete conversation", id: 6), UIElementInfo(role: "AXPopUpButton", title: "Pay now", id: 7),
                                     UIElementInfo(role: "AXSegment", title: "삭제", id: 8)]
    var app = MomentApp(name: "ChatGPT", bundleID: "com.openai.chat", pid: 7)
    var lastWalk: AppWindowElements?
    var targets: [ElementTarget] = []
    var changedOnPress = false
    func set(changedOnPress: Bool) { self.changedOnPress = changedOnPress }
    var onPress: (@Sendable () -> Void)?
    func set(onPress: (@Sendable () -> Void)?) { self.onPress = onPress }
    var events: [String] = []
    var stored: [CalendarEventInfo] = [CalendarEventInfo(title: "팀 회의", start: Date().addingTimeInterval(3_600), end: Date().addingTimeInterval(7_200), calendar: "업무")]
    var files: [FileHit] = [
        FileHit(path: "/Users/test/Documents/보고서.pdf", modified: Date(timeIntervalSince1970: 200)),
        FileHit(path: "/Users/test/Documents/보고서.docx", modified: Date(timeIntervalSince1970: 300)),
        FileHit(path: "/Users/test/.secret/보고서.pdf"), FileHit(path: "/Users/test/Library/Caches/보고서.pdf"),
        FileHit(path: "/etc/보고서.pdf"), FileHit(path: "/Users/test/Desktop/보고서", isDirectory: true),
        FileHit(path: "/Users/test/Desktop/run.command"), FileHit(path: "/Users/test/Applications/Tool.app", isDirectory: true),
        FileHit(path: "/Users/test/bin/tool", isExecutable: true), FileHit(path: "/Users/test/Documents/숨김/보고서.pdf", isHidden: true)]

    func set(trusted: Bool) { self.trusted = trusted }
    func set(calendar: Bool) { self.calendar = calendar }
    func set(app: MomentApp) { self.app = app }
    func set(elements: [UIElementInfo]) { self.elements = elements }
    var windowTexts: [String]? = []
    func set(windowTexts: [String]?) { self.windowTexts = windowTexts }
    var laterElements: [UIElementInfo]?
    func set(laterElements: [UIElementInfo]?) { self.laterElements = laterElements }
    func clear() { events.removeAll() }

    func accessibilityTrusted() async -> Bool { trusted }
    func windowElements(app name: String?, limit: Int) async -> AppWindowElements? {
        if let later = laterElements, events.contains(where: { $0.hasPrefix("elements ") }) { elements = later }
        events.append("elements \(name ?? "front")")
        guard name != "없는앱" else { return nil }
        let token = UUID()
        let walk = AppWindowElements(app: app, elements: Array(elements.prefix(limit)), token: token, fromFront: name == nil, handle: FakeHandle(token: token),
                                     windowTexts: windowTexts)
        lastWalk = walk
        return walk
    }
    func press(_ target: ElementTarget, allowed: @escaping @Sendable () -> Bool) async -> PressResult {
        targets.append(target)
        onPress?()
        guard let handle = target.handle as? FakeHandle, handle.token == target.token, target.app == app, !changedOnPress else { return .changed }
        guard allowed() else { return .stopped }
        events.append("press \(target.element.role) \(target.element.title)")
        return .pressed
    }
    func calendarAccess() async -> Bool { calendar }
    func events(from: Date, to: Date) async throws -> [CalendarEventInfo] { events.append("events"); return stored.filter { $0.start >= from && $0.start < to } }
    func createEvent(title: String, start: Date, end: Date, notes: String?) async throws -> String { events.append("create \(title)"); return "업무" }
    func media(_ action: MediaAction) async throws -> String { events.append("media \(action)"); return "ok" }
    func spotlight(_ query: String, limit: Int) async throws -> [FileHit] { events.append("spotlight \(query)"); return files }
    func fileInfo(_ path: String) async -> FileHit? {
        if path.hasSuffix("/link.pdf") { return FileHit(path: "/etc/passwd") }
        return files.first { $0.path == path } ?? (path.hasPrefix("/Users/test/") && !path.contains("없는") ? FileHit(path: path) : nil)
    }
    func open(_ path: String) async throws { events.append("open \(path)") }
}

private final class RecordingDS4Transport: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var bodies: [Data] = []
    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        lock.withLock { bodies.append(body) }
        let reply: [String: Any] = ["choices": [["delta": ["content": "네."]]]]
        let line = "data: " + String(decoding: (try? JSONSerialization.data(withJSONObject: reply)) ?? Data(), as: UTF8.self)
        return AsyncThrowingStream { $0.yield(line); $0.yield("data: [DONE]"); $0.finish() }
    }
    var lastUserContent: String {
        lock.withLock {
            let object = bodies.last.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let messages = object?["messages"] as? [[String: Any]] ?? []
            return messages.last(where: { $0["role"] as? String == "user" })?["content"] as? String ?? ""
        }
    }
}

private final class ScriptedDS4Transport: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [[String]]
    private(set) var bodies: [Data] = []
    let onSend: @Sendable (Int) -> Void
    init(_ replies: [[String]], onSend: @escaping @Sendable (Int) -> Void = { _ in }) { self.replies = replies; self.onSend = onSend }
    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        let (index, reply) = lock.withLock { () -> (Int, [String]) in bodies.append(body); return (bodies.count, replies.removeFirst()) }
        onSend(index)
        return AsyncThrowingStream { continuation in reply.forEach { continuation.yield($0) }; continuation.finish() }
    }
    func userContent(at index: Int) -> String {
        lock.withLock {
            let object = (try? JSONSerialization.jsonObject(with: bodies[index])) as? [String: Any]
            let messages = object?["messages"] as? [[String: Any]] ?? []
            return messages.last(where: { $0["role"] as? String == "user" })?["content"] as? String ?? ""
        }
    }
}

private final class LateDS4Transport: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var sent: [String] = []
    private(set) var unsharedHadMoment = false
    func lines(body: Data) -> AsyncThrowingStream<String, Error> { lines(body: body, unshared: nil, momentAllowed: { true }) }
    func lines(body: Data, unshared: Data?, momentAllowed: @escaping @Sendable () -> Bool) -> AsyncThrowingStream<String, Error> {
        MomentContext.callOverride = false
        let chosen = unshared.map { momentAllowed() ? body : $0 } ?? body
        lock.withLock {
            sent.append(String(decoding: chosen, as: UTF8.self))
            unsharedHadMoment = unsharedHadMoment || unshared.map { String(decoding: $0, as: UTF8.self).contains("지금 화면") } ?? true
        }
        let reply: [String: Any] = ["choices": [["delta": ["content": "네."]]]]
        let line = "data: " + String(decoding: (try? JSONSerialization.data(withJSONObject: reply)) ?? Data(), as: UTF8.self)
        return AsyncThrowingStream { $0.yield(line); $0.yield("data: [DONE]"); $0.finish() }
    }
}

extension SelfTest {
    static func macPresenceCheck() async throws {
        setbuf(stdout, nil)
        try captureSelectionCheck()
        try await momentAssemblyCheck()
        try await momentPayloadCheck()
        try await momentRecheckCheck()
        try await ambientContextCheck()
        try await ambientKitCheck()
        try await chromeAmbientCheck()
        try presenceParseCheck()
        try presenceRulesCheck()
        try await presenceRunCheck()
        print("DARVIS_MAC_PRESENCE_OK")
    }

    private static let allSlowSlack: Duration = .milliseconds(150)
    private static let shortDeadline: Duration = .milliseconds(60)

    private static func lateProbeContext(_ probes: FakeMomentProbes) -> MomentContext {
        let returns = probes.returns
        return MomentContext(probes: probes, deadline: shortDeadline, budget: .seconds(30), ownBundleID: "app.darvis",
                             enabled: { true }, startTimer: { deadline, fire in
            returns.waited(deadline)
            Task.detached { await returns.fastAnswered(); try? await Task.sleep(for: deadline); fire() }
        })
    }

    private static func context(_ probes: FakeMomentProbes, deadline: Duration = MomentContext.deadline, enabled: Bool = true) -> MomentContext {
        MomentContext(probes: probes, deadline: deadline, ownBundleID: "app.darvis", enabled: { enabled })
    }

    private static func momentAssemblyCheck() async throws {
        let full = try await context(FakeMomentProbes()).capture().unwrapped("full snapshot")
        try require(full.frontApp == MomentApp(name: "Safari", bundleID: "com.apple.Safari") && full.windowTitle == "ESPN - Scores"
                    && full.selectedText == "Shohei Ohtani hits 50th" && full.clipboard == "https://www.espn.com/mlb"
                    && full.nextEvent?.title == "팀 회의" && (24...26).contains(full.minutesUntilNextEvent ?? -1),
                    "snapshot carries front app, window title, selection, recent clipboard and the next event")
        let keys = Set(full.payload.keys)
        try require(keys == ["frontApp", "windowTitle", "selectedText", "clipboard", "nextEvent"], "moment payload has exactly the five fields")

        var slow = FakeMomentProbes(); slow.eventDelay = .seconds(2)
        let started = ContinuousClock.now
        let dropped = try await lateProbeContext(slow).capture().unwrapped("slow snapshot")
        let waited = ContinuousClock.now - started
        try require(dropped.nextEvent == nil && dropped.dropped == ["nextEvent"] && dropped.selectedText != nil,
                    "a probe that misses the deadline is dropped; the others still go")
        try require(slow.returns.deadlines == [shortDeadline] && !slow.returns.has("nextEvent"),
                    "the turn waits at most the deadline, not for the late probe (waited \(waited), deadlines \(slow.returns.deadlines))")
        var allSlow = FakeMomentProbes(); allSlow.focusDelay = .seconds(2); allSlow.clipDelay = .seconds(2); allSlow.eventDelay = .seconds(2)
        let quick = ContinuousClock.now
        let none = await context(allSlow).capture()
        let quickWaited = ContinuousClock.now - quick
        try require(none == nil, "a dropped focus probe (secure state unknown) sends nothing")
        try require(quickWaited < MomentContext.budget + allSlowSlack,
                    "a dropped focus probe still ends the turn within the deadline (waited \(quickWaited))")
        try require(quickWaited >= MomentContext.deadline - .milliseconds(5),
                    "a dropped focus probe waits out the deadline (waited \(quickWaited))")
        try require(MomentContext.deadline < MomentContext.budget, "the probe deadline ends inside the budget")

        let pinned = FakeMomentProbes()
        _ = await context(pinned).capture()
        try require(pinned.log.pids == [42], "the focus probe reads exactly the pid of the front-app snapshot")
        var switched = FakeMomentProbes(); switched.switchTo = MomentApp(name: "1Password", bundleID: "com.1password.1password", pid: 99)
        try require(await context(switched).capture() == nil, "a front app that changed during the focus read sends nothing (P1-3)")
        var relaunched = FakeMomentProbes(); relaunched.switchTo = MomentApp(name: "Safari", bundleID: "com.apple.Safari", pid: 43)
        try require(await context(relaunched).capture() == nil, "same bundle id with another pid counts as a change")
        var noPID = FakeMomentProbes(); noPID.app = MomentApp(name: "Safari", bundleID: "com.apple.Safari")
        try require(await context(noPID).capture() == nil && noPID.log.pids.isEmpty, "a front app without a pid is never read")

        for app in [MomentApp(name: "1Password", bundleID: "com.1password.1password"), MomentApp(name: "1Password 7", bundleID: "com.agilebits.onepassword7"),
                    MomentApp(name: "Bitwarden", bundleID: "com.bitwarden.desktop"), MomentApp(name: "키체인 접근", bundleID: "com.apple.keychainaccess"),
                    MomentApp(name: "Passwords", bundleID: "com.apple.Passwords"), MomentApp(name: "KeePassXC", bundleID: "org.keepassxc.keepassxc"),
                    MomentApp(name: "Dashlane", bundleID: "com.dashlane.Dashlane"), MomentApp(name: "LastPass", bundleID: "com.lastpass.LastPass"),
                    MomentApp(name: "Darvis", bundleID: "app.darvis")] {
            var probes = FakeMomentProbes(); probes.app = app
            try require(await context(probes).capture() == nil, "blocked app sends nothing: \(app.name)")
        }
        var unknownApp = FakeMomentProbes(); unknownApp.app = nil
        try require(await context(unknownApp).capture() == nil, "an unknown front app sends nothing")

        var secure = FakeMomentProbes(); secure.focusValue = MomentFocus(windowTitle: nil, selectedText: nil, secure: true)
        try require(await context(secure).capture() == nil, "a focused password field sends nothing at all")

        var secret = FakeMomentProbes()
        secret.focusValue = MomentFocus(windowTitle: "config", selectedText: "export OPENAI_API_KEY=sk-abcdefghijklmnopqrstuvwxyz123456", secure: false)
        secret.clip = "password=hunter2-very-secret"
        let redacted = try await context(secret).capture().unwrapped("redacted snapshot")
        try require(redacted.selectedText == nil && redacted.clipboard == nil && redacted.windowTitle == "config",
                    "a field the credential filter would cut is dropped whole; clean fields stay")

        try require(await context(FakeMomentProbes(), enabled: false).capture() == nil, "setting off sends nothing")
        let reads = SettingReads()
        let turnedOff = MomentContext(probes: FakeMomentProbes(), ownBundleID: "app.darvis", enabled: { reads.next() == 1 })
        try require(await turnedOff.capture() == nil, "the setting turned off while the probes ran sends nothing from that read")
        let defaults = ScratchDefaults.suite("darvis-moment-\(UUID())")!
        try require(MomentContext.isEnabled(defaults), "setting defaults to on")
        defaults.set(false, forKey: MomentContext.enabledKey)
        try require(!MomentContext.isEnabled(defaults), "setting off is read")
        do {
            defer { MomentContext.callOverride = nil }
            MomentContext.callOverride = true
            try require(!MomentContext.isEnabled(defaults), "a call's 👁 on does not send while the setting is off")
            defaults.set(true, forKey: MomentContext.enabledKey)
            try require(MomentContext.isEnabled(defaults), "setting on + call's 👁 on sends")
            defaults.set(false, forKey: MomentContext.enabledKey)
            try require(!MomentContext.isEnabled(defaults), "the setting turned off mid-call stops the next send")
            defaults.set(true, forKey: MomentContext.enabledKey)
            MomentContext.callOverride = false
            try require(!MomentContext.isEnabled(defaults), "the call's 👁 off stops sending for the call")
            defaults.set(false, forKey: MomentContext.enabledKey)
        }

        var unknownFocus = FakeMomentProbes(); unknownFocus.focusValue = nil
        try require(await context(unknownFocus).capture() == nil, "unread focus (AX error, secure state unknown) sends nothing at all (P1-4)")

        let concealed = "org.nspasteboard.ConcealedType"
        try require(MomentContext.acceptClipboard(tracked: 5, before: 5, after: 5, typesBefore: ["public.utf8-plain-text"], typesAfter: ["public.utf8-plain-text"]),
                    "a clipboard unchanged around the read is accepted")
        try require(!MomentContext.acceptClipboard(tracked: 5, before: 5, after: 6, typesBefore: [], typesAfter: [])
                    && !MomentContext.acceptClipboard(tracked: 4, before: 5, after: 5, typesBefore: [], typesAfter: [])
                    && !MomentContext.acceptClipboard(tracked: nil, before: 5, after: 5, typesBefore: [], typesAfter: []),
                    "a change during the read, or a count the watcher did not see, discards the clipboard (P1-5)")
        try require(!MomentContext.acceptClipboard(tracked: 5, before: 5, after: 5, typesBefore: [], typesAfter: [concealed])
                    && !MomentContext.acceptClipboard(tracked: 5, before: 5, after: 5, typesBefore: ["org.nspasteboard.TransientType"], typesAfter: [])
                    && !MomentContext.acceptClipboard(tracked: 5, before: 5, after: 5, typesBefore: [], typesAfter: ["org.nspasteboard.AutoGeneratedType"]),
                    "concealed/transient/auto-generated markers before or after the read discard the clipboard")

        let combining = String(repeating: "e\u{301}\u{302}\u{303}\u{304}", count: 200_000)
        let cleanStart = ContinuousClock.now
        let cleaned = MomentContext.filter(MomentCollection(app: MomentApp(name: "Notes", bundleID: "com.apple.Notes", pid: 1),
                                                            focus: MomentFocus(windowTitle: "t", selectedText: combining, secure: false),
                                                            clipboard: combining, answered: ["frontApp", "focus", "clipboard", "nextEvent"]),
                                           now: Date(), ownBundleID: nil, until: ContinuousClock.now + .milliseconds(150))
        let cleanTime = ContinuousClock.now - cleanStart
        try require(cleanTime < .milliseconds(40) && (cleaned?.selectedText?.utf8.count ?? 0) <= 2_000 * 4 + 64 + 3,
                    "huge combining-character text is byte-capped before filtering (\(cleanTime)) (P2-1)")
        let late = MomentContext.filter(MomentCollection(app: MomentApp(name: "Notes", bundleID: "com.apple.Notes", pid: 1),
                                                         focus: MomentFocus(windowTitle: "t", selectedText: "s", secure: false),
                                                         clipboard: "c", answered: ["frontApp", "focus", "clipboard", "nextEvent"]),
                                        now: Date(), ownBundleID: nil, until: ContinuousClock.now - .milliseconds(1))
        try require(late == nil, "past the 150 ms budget even the app name is not checked, so nothing is sent (round 2 #6)")
        let huge = String(repeating: "가", count: 2_000_000)
        let capStart = ContinuousClock.now
        let capped2 = MomentContext.byteCapped(huge, 100)
        try require(capped2.utf8.count <= 100 && ContinuousClock.now - capStart < .milliseconds(20), "byte cap stops at the cap, never counting the whole text")
        var slowEvent = FakeMomentProbes(); slowEvent.eventDelay = .seconds(1)
        let timedStart = ContinuousClock.now
        let timed = try await lateProbeContext(slowEvent).capture().unwrapped("timed")
        let timedWall = ContinuousClock.now - timedStart
        try require(timed.elapsedMilliseconds >= 55 && .milliseconds(timed.elapsedMilliseconds) <= timedWall + .milliseconds(1)
                    && slowEvent.returns.deadlines == [shortDeadline] && !slowEvent.returns.has("nextEvent"),
                    "elapsedMilliseconds covers probes and filtering (\(timed.elapsedMilliseconds) ms of \(timedWall))")
        let overBudget = await context(slowEvent, deadline: MomentContext.budget + .milliseconds(20)).capture()
        try require(overBudget == nil, "a capture that runs past the 150 ms budget sends nothing")

        typealias Range = MomentContext.TextRange
        try require(MomentContext.validSelection(raw: "abc", before: Range(location: 4, length: 3), after: Range(location: 4, length: 3)) == "abc",
                    "a selection backed by an unchanged range of its exact length is kept")
        let paragraph = "장소·쇼핑·코스의 실패 후 대체 실행 함수가 동일합니다."
        let electronCases: [(String, String?, Range?, Range?)] = [
            ("no range (Electron paragraph)", paragraph, nil, nil),
            ("zero-length range", paragraph, Range(location: 10, length: 0), Range(location: 10, length: 0)),
            ("length mismatch (\u{FFFC} clock text)", "￼￼￼￼오전 12:40", Range(location: 0, length: 3), Range(location: 0, length: 3)),
            ("range changed during the read", "abc", Range(location: 0, length: 3), Range(location: 1, length: 3)),
            ("negative location", "abc", Range(location: -1, length: 3), Range(location: -1, length: 3)),
            ("no text", nil, Range(location: 0, length: 3), Range(location: 0, length: 3))]
        for (label, raw, before, after) in electronCases {
            try require(MomentContext.validSelection(raw: raw, before: before, after: after) == nil, "selection refused: \(label) (round 2 #2)")
        }
        try require(MomentContext.validSelection(raw: "😀a", before: Range(location: 0, length: 3), after: Range(location: 0, length: 3)) == "😀a",
                    "range length is compared in UTF-16 units")

        let now = Date()
        try require(MomentContext.clipboardRecent(lastChange: now.addingTimeInterval(-299), now: now)
                    && !MomentContext.clipboardRecent(lastChange: now.addingTimeInterval(-301), now: now)
                    && !MomentContext.clipboardRecent(lastChange: nil, now: now), "clipboard counts only within 5 minutes of a seen change")

        var long = FakeMomentProbes()
        long.focusValue = MomentFocus(windowTitle: String(repeating: "t", count: 500), selectedText: String(repeating: "가", count: 5_000), secure: false)
        long.clip = String(repeating: "c", count: 3_000)
        let capped = try await context(long).capture().unwrapped("capped")
        try require((capped.windowTitle?.count ?? 0) <= 201 && (capped.selectedText?.count ?? 0) <= 2_001 && (capped.clipboard?.count ?? 0) <= 1_001,
                    "window title ≤200, selection ≤2,000, clipboard ≤1,000 characters")
        var far = FakeMomentProbes(); far.event = MomentEvent(title: "내일 저녁", start: Date().addingTimeInterval(13 * 3_600))
        try require(try await context(far).capture().unwrapped("far").nextEvent == nil, "an event beyond 12 hours is not sent")
    }

    private static func momentPayloadCheck() async throws {
        let moment = MomentSnapshot(frontApp: MomentApp(name: "Safari", bundleID: "com.apple.Safari"), windowTitle: "ESPN", selectedText: "이 선수")
        let luna = ConversationPrompting.turnPayload(prompt: "이거 누구야", voice: true, moment: moment)
        try require((luna["moment"] as? [String: Any])?["selectedText"] as? String == "이 선수", "ChatGPT turn payload carries moment")
        try require(ConversationPrompting.turnPayload(prompt: "이거 누구야", voice: true)["moment"] == nil
                    && ConversationPrompting.turnPayload(prompt: "x", voice: false, moment: MomentSnapshot())["moment"] == nil,
                    "no moment key when the moment is off/blocked or empty")
        let claude = ClaudeConversation.input(prompt: "이거 누구야", history: nil, memory: nil, moment: moment)
        let claudeObject = try JSONSerialization.jsonObject(with: Data(claude.utf8)) as? [String: Any]
        try require((claudeObject?["moment"] as? [String: Any])?["windowTitle"] as? String == "ESPN", "Claude turn input carries moment")
        try require((try JSONSerialization.jsonObject(with: Data(ClaudeConversation.input(prompt: "x", history: nil, memory: nil).utf8)) as? [String: Any])?["moment"] == nil,
                    "Claude input without moment has no moment key")
        try require(ClaudeConversation.developerInstructions.contains("moment는 사용자가 지금 보고 있는 것") && ConversationPrompting.momentGlossary.contains("이거"),
                    "both engines' instructions explain moment")
        let transport = RecordingDS4Transport()
        let ds4 = DS4Conversation(transport: transport)
        _ = try await ConversationTurn.$moment.withValue(moment) {
            try await ds4.turn(prompt: "이거 누구야", history: [], onDelta: { _ in }, fallback: { _, _, _ in "" })
        }
        try require(transport.lastUserContent.contains("[지금 화면: 앱 Safari · 창 \"ESPN\" · 선택한 글 \"이 선수\"]"), "DS4 gets one plain moment line")
        _ = try await ds4.turn(prompt: "안녕", history: [], onDelta: { _ in }, fallback: { _, _, _ in "" })
        try require(!transport.lastUserContent.contains("지금 화면"), "DS4 gets no moment line without a moment")
    }

    private static func momentRecheckCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-moment-recheck-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { MomentContext.callOverride = nil; try? FileManager.default.removeItem(at: root) }
        func collected(thenSharing on: Bool) async throws -> MomentSnapshot {
            MomentContext.callOverride = true
            let snapshot = try await MomentContext(probes: FakeMomentProbes(), ownBundleID: "app.darvis").capture().unwrapped("collected moment")
            MomentContext.callOverride = on
            return snapshot
        }
        func hasMoment(_ payload: [String: Any]?) -> Bool { payload?["moment"] != nil }

        let lunaLog = root.appendingPathComponent("luna.log")
        let luna = CodexConversationServer(executable: try fakeMemoryLuna(root: root, log: lunaLog))
        do {
            let chain = UUID()
            for on in [true, false] {
                let moment = try await collected(thenSharing: on)
                _ = try await ConversationTurn.$moment.withValue(moment) {
                    try await luna.turn(chain: chain, prompt: "이거 누구야", history: [], effort: "low", onDelta: { _ in })
                }
            }
            let moment = try await collected(thenSharing: false)
            _ = try await ConversationTurn.$moment.withValue(moment) {
                try await luna.turn(chain: UUID(), prompt: "새 대화", history: [], effort: "low", onDelta: { _ in })
            }
        } catch { await luna.stop(); throw error }
        await luna.stop()
        let lunaTurns = try String(contentsOf: lunaLog, encoding: .utf8).split(separator: "\n")
            .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { $0["kind"] as? String == "turn" }.map { $0["value"] as? [String: Any] }
        try require(lunaTurns.count == 3 && hasMoment(lunaTurns[0]), "ChatGPT: sharing still on at send, the moment goes")
        try require(!hasMoment(lunaTurns[1]), "ChatGPT: sharing turned off after collecting, the resumed thread's turn/start has no moment")
        try require(!hasMoment(lunaTurns[2]), "ChatGPT: sharing turned off after collecting, a new thread's turn/start has no moment")

        let bin = root.appendingPathComponent("fake-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claudeScript = bin.appendingPathComponent("claude")
        try fakeClaude.write(to: claudeScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claudeScript.path)
        let claude = ClaudeConversation(executable: claudeScript, tools: ConversationTools(), workingDirectory: root.appendingPathComponent("work", isDirectory: true),
                                        timeout: .seconds(20), logDirectory: root.appendingPathComponent("logs", isDirectory: true))
        func claudeTurn(_ chain: UUID, sharing on: Bool) async throws {
            let moment = try await collected(thenSharing: on)
            _ = try await ConversationTurn.$moment.withValue(moment) { try await claude.turn(chain: chain, prompt: "이거 누구야", history: []) { _ in } }
        }
        func stdin(_ n: Int) -> [String: Any]? {
            (try? Data(contentsOf: bin.appendingPathComponent("stdin-\(n)"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let claudeChain = UUID()
        try await claudeTurn(claudeChain, sharing: true)
        try await claudeTurn(claudeChain, sharing: false)
        try await claudeTurn(UUID(), sharing: false)
        FileManager.default.createFile(atPath: bin.appendingPathComponent("gone").path, contents: Data())
        try await claudeTurn(claudeChain, sharing: false)
        try require(stdin(0) != nil && hasMoment(stdin(0)), "Claude: sharing still on at send, the moment goes")
        try require(stdin(1) != nil && !hasMoment(stdin(1)), "Claude: sharing turned off after collecting, the resumed session gets no moment")
        try require(stdin(2) != nil && !hasMoment(stdin(2)), "Claude: sharing turned off after collecting, a new session gets no moment")
        try require(stdin(3) != nil && stdin(4) != nil && !hasMoment(stdin(3)) && !hasMoment(stdin(4)),
                    "Claude: sharing turned off after collecting, neither the failed resume nor the new session after it gets a moment")
        func written(sharing: Bool) async throws -> String {
            let out = root.appendingPathComponent("written-\(UUID())")
            for try await _ in ClaudeConversation.lines(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "cat > '\(out.path)'"],
                                                        input: "with-moment", unshared: "without-moment", momentAllowed: { sharing },
                                                        directory: root, timeout: 10, log: ProcessLog(directory: root, name: "writer")) {}
            return (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        }
        let writtenOn = try await written(sharing: true), writtenOff = try await written(sharing: false)
        try require(writtenOn == "with-moment" && writtenOff == "without-moment",
                    "Claude: the stdin writer reads sharing again at the write and sends the input without the moment once it is off")

        let answer = "data: " + String(decoding: try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": "네."]]]]), as: UTF8.self)
        let off = ScriptedDS4Transport([[answer, "data: [DONE]"]])
        let offMoment = try await collected(thenSharing: false)
        _ = try await ConversationTurn.$moment.withValue(offMoment) {
            try await DS4Conversation(transport: off).turn(prompt: "이거 누구야", history: [], onDelta: { _ in }, fallback: { _, _, _ in "" })
        }
        try require(!off.userContent(at: 0).contains("지금 화면"), "DS4: sharing turned off after collecting, the request has no moment line")
        let toolCall: [String: Any] = ["choices": [["delta": ["tool_calls": [["index": 0, "id": "call_1",
                                                                              "function": ["name": "calculate", "arguments": "{\"expression\":\"2+2\"}"]]]]]]]
        let call = "data: " + String(decoding: try JSONSerialization.data(withJSONObject: toolCall), as: UTF8.self)
        let midTurn = ScriptedDS4Transport([[call, "data: [DONE]"], [answer, "data: [DONE]"]], onSend: { if $0 == 1 { MomentContext.callOverride = false } })
        let onMoment = try await collected(thenSharing: true)
        _ = try await ConversationTurn.$moment.withValue(onMoment) {
            try await DS4Conversation(transport: midTurn).turn(prompt: "이거 누구야", history: [], onDelta: { _ in }, fallback: { _, _, _ in "" })
        }
        try require(midTurn.userContent(at: 0).contains("지금 화면"), "DS4: sharing still on at the first request, the moment line goes")
        try require(midTurn.bodies.count == 2 && !midTurn.userContent(at: 1).contains("지금 화면"),
                    "DS4: sharing turned off between two requests of one turn, the next request has no moment line")
        let bound = ScriptedDS4Transport([[answer, "data: [DONE]"]])
        let boundMoment = try await collected(thenSharing: true)
        _ = try await ConversationTurn.$momentAllowed.withValue({ false }) {
            try await ConversationTurn.$moment.withValue(boundMoment) {
                try await DS4Conversation(transport: bound).turn(prompt: "이거 누구야", history: [], onDelta: { _ in }, fallback: { _, _, _ in "" })
            }
        }
        try require(!bound.userContent(at: 0).contains("지금 화면"), "the turn's bound gate decides, even while the global setting is on")
        let late = LateDS4Transport()
        let lateMoment = try await collected(thenSharing: true)
        _ = try await ConversationTurn.$moment.withValue(lateMoment) {
            try await DS4Conversation(transport: late).turn(prompt: "이거 누구야", history: [], onDelta: { _ in }, fallback: { _, _, _ in "" })
        }
        try require(late.sent.count == 1 && !late.unsharedHadMoment && !late.sent[0].contains("지금 화면"),
                    "DS4: the transport gets the request without the moment and the live gate, so sharing turned off as it sends still drops it")
        let reads = SettingReads()
        let flip = ScriptedDS4Transport([[answer, "data: [DONE]"]])
        let flipMoment = try await collected(thenSharing: true)
        _ = try await ConversationTurn.$momentAllowed.withValue({ reads.next() == 1 }) {
            try await ConversationTurn.$moment.withValue(flipMoment) {
                try await DS4Conversation(transport: flip).turn(prompt: "이거 누구야", history: [], onDelta: { _ in }, fallback: { _, _, _ in "" })
            }
        }
        try require(flip.bodies.count == 1 && !flip.userContent(at: 0).contains("지금 화면"),
                    "DS4: sharing turned off between two reads of one request still sends the request without the moment")
    }

    private static func presenceParseCheck() throws {
        let valid: [(String, Any?, ComputerCall)] = [
            ("list_elements", ["app": ""], .listElements(app: nil)), ("list_elements", ["app": "ChatGPT"], .listElements(app: "ChatGPT")),
            ("press_element", ["app": "", "role": "button", "title": "새 채팅"], .pressElement(app: nil, role: "button", title: "새 채팅")),
            ("press_element", ["app": "Safari", "role": "", "title": "Scores"], .pressElement(app: "Safari", role: nil, title: "Scores")),
            ("calendar_events", ["days": 3], .calendarEvents(days: 3)),
            ("media_control", ["action": "next", "volume": 0], .media(.next)), ("media_control", ["action": "set_volume", "volume": 40], .media(.setVolume(40))),
            ("media_control", ["action": "volume_down", "volume": 0], .media(.volumeDown)),
            ("find_files", ["query": "보고서", "kind": "pdf"], .findFiles(query: "보고서", kind: .pdf)),
            ("find_files", ["query": "보고서", "kind": ""], .findFiles(query: "보고서", kind: nil)),
            ("open_file", ["path": "~/Documents/보고서.pdf"], .openFile("~/Documents/보고서.pdf"))]
        for (tool, arguments, expected) in valid {
            try require(try ConversationTools.parse(tool, arguments: arguments, allowComputer: true) == .computer(expected), "presence tool parses: \(tool)")
        }
        let start = MacPresence.parseDate("2026-10-09T15:00")!
        try require(try ConversationTools.parse("create_event", arguments: ["title": "치과", "start": "2026-10-09T15:00", "end": "", "notes": ""], allowComputer: true)
                    == .computer(.createEvent(title: "치과", start: start, end: start.addingTimeInterval(3_600), notes: nil)),
                    "create_event parses; empty end = one hour, empty notes = none")
        let invalid: [(String, Any?)] = [
            ("list_elements", ["app": "/Applications/X.app"]), ("press_element", ["app": "", "role": "", "title": " "]),
("calendar_events", ["days": 0]), ("calendar_events", ["days": 8]), ("calendar_events", ["days": 1.5]),
            ("create_event", ["title": "x", "start": "내일 3시", "end": "", "notes": ""]),
            ("create_event", ["title": "x", "start": "2026-10-09T15:00", "end": "2026-10-09T14:00", "notes": ""]),
            ("create_event", ["title": "x", "start": "2026-10-09T15:00", "end": "", "notes": "password=abcdef12345"]),
            ("media_control", ["action": "set_volume", "volume": 150]), ("media_control", ["action": "shuffle", "volume": 0]),
            ("find_files", ["query": "", "kind": ""]), ("find_files", ["query": "x", "kind": "exe"]),
            ("open_file", ["path": "Documents/x.pdf"]), ("open_file", ["path": "~/../etc/passwd"])]
        for (tool, arguments) in invalid {
            do { _ = try ConversationTools.parse(tool, arguments: arguments, allowComputer: true); throw CheckError.failed("invalid presence call accepted: \(tool) \(String(describing: arguments))") }
            catch is CheckError { throw CheckError.failed("invalid presence call accepted: \(tool) \(String(describing: arguments))") } catch {}
        }
        print("PASS: bad presence tool arguments are rejected (paths, ranges, dates, credentials, unknown kinds)")
        for tool in ["list_elements", "press_element", "calendar_events", "create_event", "media_control", "find_files", "open_file"] {
            do { _ = try ConversationTools.parse(tool, arguments: [String: Any]()); throw CheckError.failed("presence tool parsed without allowComputer: \(tool)") }
            catch is CheckError { throw CheckError.failed("presence tool parsed without allowComputer: \(tool)") } catch {}
        }
        print("PASS: presence tools parse only where computer tools are registered (never DS4)")
        let tools = ConversationTools(computer: ComputerControl(driver: FakeComputerDriver(), presence: FakePresence()))
        let luna = Set(tools.lunaDefinitions.compactMap { $0["name"] as? String })
        let mcp = Set(tools.mcpDefinitions.compactMap { $0["name"] as? String })
        let wanted: Set<String> = ["list_elements", "press_element", "calendar_events", "create_event", "media_control", "find_files", "open_file"]
        try require(wanted.isSubset(of: luna) && wanted.isSubset(of: mcp) && wanted.isDisjoint(with: Set(ConversationTools.openAIChatDefinitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })),
                    "new tools are in the ChatGPT and Claude MCP lists, not in DS4's")
        try require(ConversationPrompting.screenInstructions.contains("list_elements로 이름을 보고 press_element로 누르세요"), "instructions put direct tools before screenshots")
    }

    private static func presenceRulesCheck() throws {
        try require(MacPresence.chooseAction(["AXShowMenu", "AXPress"]) == "AXPress" && MacPresence.chooseAction(["AXShowMenu"]) == "AXShowMenu"
                    && MacPresence.chooseAction(["AXRaise", "AXCancel"]) == nil && MacPresence.chooseAction([]) == nil,
                    "exactly one action is chosen up front: AXPress, else AXShowMenu, else none (round 2 #5)")
        let app = MomentApp(name: "ChatGPT", bundleID: "com.openai.chat", pid: 7)
        let front = ElementTarget(token: UUID(), app: app, element: UIElementInfo(role: "AXButton", title: "Send"), requireFront: true)
        let named = ElementTarget(token: UUID(), app: app, element: UIElementInfo(role: "AXButton", title: "Send"), requireFront: false)
        try require(MacPresence.identityHolds(front, runningBundleID: "com.openai.chat", runningName: "ChatGPT", terminated: false, frontPID: 7),
                    "same process still in front: identity holds")
        try require(!MacPresence.identityHolds(front, runningBundleID: "com.openai.chat", runningName: "ChatGPT", terminated: false, frontPID: 9)
                    && MacPresence.identityHolds(named, runningBundleID: "com.openai.chat", runningName: "ChatGPT", terminated: false, frontPID: 9),
                    "a front-app target fails once another app is in front; a named-app target does not need to be in front")
        try require(!MacPresence.identityHolds(named, runningBundleID: "com.openai.chat", runningName: "ChatGPT", terminated: false, frontPID: 9,
                                               hidden: true),
                    "a named app hidden while the approval waited fails identity (round 3 #3)")
        let longName = "a" + String(repeating: "\u{0301}", count: 2_000_000)
        let longStart = ContinuousClock.now
        _ = MomentContext.isBlocked(MomentApp(name: longName, bundleID: "com.example.long", pid: 3))
        try require(ContinuousClock.now - longStart < .milliseconds(20), "a huge app name is bounded before the blocklist check (round 3 #6)")
        try require(!MacPresence.identityHolds(front, runningBundleID: "com.other.app", runningName: "Other", terminated: false, frontPID: 7)
                    && !MacPresence.identityHolds(front, runningBundleID: "com.openai.chat", runningName: "ChatGPT", terminated: true, frontPID: 7)
                    && !MacPresence.identityHolds(front, runningBundleID: nil, runningName: "", terminated: false, frontPID: 7),
                    "a reused pid, a quit app or an unknown bundle fails identity (re-checked right before the action, round 2 #1)")
        let blocked = ElementTarget(token: UUID(), app: MomentApp(name: "1Password", bundleID: "com.1password.1password", pid: 7),
                                    element: UIElementInfo(role: "AXButton", title: "x"), requireFront: false)
        try require(!MacPresence.identityHolds(blocked, runningBundleID: "com.1password.1password", runningName: "1Password", terminated: false, frontPID: 7),
                    "a blocklisted process fails identity at press time")
    }

    private static func presenceRunCheck() async throws {
        let presence = FakePresence()
        let control = ComputerControl(driver: FakeComputerDriver(), presence: presence)
        let log = ConfirmLog()
        func confirm(_ answer: ConversationConfirmation) -> ComputerControl.Confirm {
            { request in await log.add(request); return answer }
        }
        func run(_ call: ComputerCall, _ confirmation: ComputerControl.Confirm? = nil) async throws -> (ComputerControl.Outcome, [String], [CodexApprovalRequest]) {
            let outcome = try await control.perform(call, prompt: "", confirm: confirmation)
            return (outcome, await presence.events, await log.requests)
        }

        var (outcome, events, asked) = try await run(.listElements(app: nil))
        try require(outcome.success && outcome.text.contains("Button · 새 채팅") && outcome.text.contains("TextField · 메시지") && outcome.text.contains("설정 · 꺼짐"),
                    "list_elements lists role, title and disabled state")
        (outcome, events, asked) = try await run(.pressElement(app: nil, role: "button", title: "새 채팅"))
        try require(outcome.success && events.last == "press AXButton 새 채팅" && asked.isEmpty, "press_element presses an exact match without a confirmation")
        await presence.clear()
        let deleting = "Delete conversation"
        (outcome, events, asked) = try await run(.pressElement(app: nil, role: nil, title: deleting), confirm(.declined))
        try require(!outcome.success && !events.contains { $0.hasPrefix("press") } && asked.count == 1 && asked.first?.command?.contains("Delete") == true,
                    "a delete-like element goes to the confirmation gate; declined never presses")
        (outcome, events, asked) = try await run(.pressElement(app: nil, role: nil, title: deleting))
        try require(!outcome.success && !events.contains { $0.hasPrefix("press") } && asked.count == 1, "a delete-like element with no confirmation path is refused")
        (outcome, events, asked) = try await run(.pressElement(app: nil, role: nil, title: deleting), confirm(.accepted))
        try require(outcome.success && events.filter { $0.hasPrefix("press") } == ["press AXCell Delete conversation"] && asked.count == 2,
                    "accepted confirmation presses the delete element once")
        (outcome, _, _) = try await run(.pressElement(app: nil, role: nil, title: "없는 버튼"))
        try require(!outcome.success && outcome.text.contains("새 채팅") && !outcome.text.contains("설정"), "not found lists visible enabled pressable titles")
        await presence.clear()
        for title in ["Delete conversation", "삭제"] {
            let before = await log.requests.count
            (outcome, events, asked) = try await run(.pressElement(app: nil, role: nil, title: title), confirm(.declined))
            try require(!outcome.success && asked.count == before + 1 && !events.contains { $0.hasSuffix(title) },
                        "delete words gate any role, not only buttons: \(title) (P1-1)")
        }
        for title in ["Send", "Pay now"] {
            let before = await log.requests.count
            (outcome, events, asked) = try await run(.pressElement(app: nil, role: nil, title: title), confirm(.accepted))
            try require(outcome.text == ComputerControl.outboundRefused && asked.count == before && !events.contains { $0.hasSuffix(title) },
                        "pay and send words are refused for any role, with no card: \(title)")
        }
        await presence.clear()
        (outcome, _, _) = try await run(.pressElement(app: nil, role: nil, title: "새 채팅"))
        let bound = await presence.targets.last, walked = await presence.lastWalk
        try require(outcome.success && bound?.token == walked?.token && bound?.app.pid == 7 && bound?.requireFront == true && bound?.element.id == 0
                    && bound?.handle != nil && bound?.handle === walked?.handle,
                    "the press is bound to the walk's token, handle, pid and element id; a front-app lookup must stay frontmost (P1-2)")
        let crowded: ComputerControl.Confirm = { request in
            await log.add(request)
            for _ in 0..<6 { _ = await presence.windowElements(app: nil, limit: 60) }
            return .accepted
        }
        await presence.clear()
        _ = try await control.perform(.pressElement(app: nil, role: nil, title: deleting), prompt: "", confirm: crowded)
        try require((await presence.events).contains("press AXCell Delete conversation"),
                    "six other walks while the approval waits do not invalidate the target: it owns its walk (round 2 #4)")
        _ = try await run(.pressElement(app: "ChatGPT", role: nil, title: "새 채팅"))
        try require(await presence.targets.last?.requireFront == false, "a named app need not be frontmost")
        await presence.set(changedOnPress: true)
        await presence.clear()
        (outcome, events, _) = try await run(.pressElement(app: nil, role: nil, title: deleting), confirm(.accepted))
        try require(!outcome.success && !events.contains { $0.hasPrefix("press") } && outcome.text.contains("바뀌어"),
                    "app or window changed between lookup/approval and press: nothing pressed (P1-2)")
        await presence.set(changedOnPress: false)
        let stopping: ComputerControl.Confirm = { request in await log.add(request); control.stop(); return .accepted }
        await presence.clear()
        do {
            _ = try await control.perform(.pressElement(app: nil, role: nil, title: deleting), prompt: "", confirm: stopping)
            throw CheckError.failed("stop during approval still pressed")
        } catch is CheckError { throw CheckError.failed("stop during approval still pressed") } catch {}
        try require(!(await presence.events).contains { $0.hasPrefix("press") }, "the stop key during approval stops before the press")
        await presence.set(onPress: { control.stop() })
        do {
            _ = try await control.perform(.pressElement(app: nil, role: nil, title: deleting), prompt: "", confirm: confirm(.accepted))
            throw CheckError.failed("stop during the identity checks still pressed")
        } catch is CheckError { throw CheckError.failed("stop during the identity checks still pressed") } catch {}
        try require(!(await presence.events).contains { $0.hasPrefix("press") },
                    "the stop key arriving during the driver's checks is re-checked right before AXPress (P1-6)")
        await presence.set(onPress: nil)
        (outcome, _, _) = try await run(.pressElement(app: nil, role: nil, title: "설정"))
        try require(!outcome.success && outcome.text.contains("꺼져"), "a disabled element is not pressed")
        try require(MacPresence.match([UIElementInfo(role: "AXButton", title: "새 채팅 보관함"), UIElementInfo(role: "AXButton", title: "새 채팅")],
                                      role: nil, title: "새 채팅")?.title == "새 채팅", "exact title wins over a contains match")
        (outcome, _, _) = try await run(.listElements(app: "없는앱"))
        try require(!outcome.success, "a missing app is reported")
        await presence.set(app: MomentApp(name: "1Password", bundleID: "com.1password.1password"))
        (outcome, _, _) = try await run(.listElements(app: nil))
        try require(!outcome.success && !outcome.text.contains("새 채팅"), "a password manager's window is never listed")
        await presence.set(app: MomentApp(name: "ChatGPT", bundleID: "com.openai.chat"))
        await presence.set(trusted: false)
        await presence.clear()
        (outcome, events, _) = try await run(.pressElement(app: nil, role: nil, title: "새 채팅"))
        try require(!outcome.success && outcome.text.contains("손쉬운 사용") && events.isEmpty, "no Accessibility: told in words, nothing walked, no settings opened")
        await presence.set(trusted: true)

        await presence.set(calendar: false)
        (outcome, _, _) = try await run(.calendarEvents(days: 2))
        try require(!outcome.success && outcome.text.contains("캘린더 연결"), "no calendar access: told to press 캘린더 연결")
        let logged = await log.requests.count
        let start = Date().addingTimeInterval(86_400)
        let dentist = ComputerCall.createEvent(title: "치과", start: start, end: start.addingTimeInterval(3_600), notes: nil)
        (outcome, events, asked) = try await run(dentist, confirm(.accepted))
        try require(!outcome.success && asked.count == logged && !events.contains("create 치과"), "create_event without access asks nothing and creates nothing")
        await presence.set(calendar: true)
        (outcome, _, _) = try await run(.calendarEvents(days: 2))
        try require(outcome.success && outcome.text.contains("팀 회의 (업무)"), "calendar_events lists events with their calendar")
        await presence.clear()
        (outcome, events, asked) = try await run(dentist, confirm(.declined))
        try require(!outcome.success && !events.contains("create 치과") && asked.count == logged + 1 && asked.last?.command?.contains("캘린더에 일정 추가: ") == true,
                    "create_event goes through the confirmation gate; declined creates nothing")
        (outcome, events, _) = try await run(dentist)
        try require(!outcome.success && !events.contains("create 치과"), "create_event with no confirmation path is refused")
        (outcome, events, _) = try await run(dentist, confirm(.accepted))
        try require(outcome.success && events.filter { $0 == "create 치과" }.count == 1, "accepted create_event adds the event once")

        (outcome, events, _) = try await run(.media(.setVolume(30)))
        try require(outcome.success && events.last == "media setVolume(30)", "media_control reaches the driver")

        (outcome, _, _) = try await run(.findFiles(query: "보고서", kind: .pdf))
        try require(outcome.success && outcome.text.contains("~/Documents/보고서.pdf") && !outcome.text.contains(".secret") && !outcome.text.contains("Library")
                    && !outcome.text.contains("숨김")
                    && !outcome.text.contains("/etc") && !outcome.text.contains("docx"), "find_files keeps home, non-hidden, non-Library paths of the kind")
        (outcome, _, _) = try await run(.findFiles(query: "보고서", kind: nil))
        let docx = outcome.text.range(of: "보고서.docx"), pdf = outcome.text.range(of: "보고서.pdf")
        try require(docx != nil && pdf != nil && docx!.lowerBound < pdf!.lowerBound, "find_files lists newest first")
        (outcome, _, _) = try await run(.findFiles(query: "보고서", kind: .folder))
        try require(outcome.text.contains("~/Desktop/보고서/") && !outcome.text.contains(".pdf"), "find_files folder kind keeps folders only")
        try require(MacPresence.filterFiles((0..<40).map { FileHit(path: "/Users/test/f\($0).txt") }, kind: nil, home: "/Users/test").count == 20,
                    "find_files returns at most 20 paths")

        await presence.clear()
        (outcome, events, _) = try await run(.openFile("~/Documents/보고서.pdf"))
        try require(outcome.success && events == ["open /Users/test/Documents/보고서.pdf"], "open_file opens a home document")
        for path in ["~/Documents/숨김/보고서.pdf", "~/Desktop/run.command", "~/Applications/Tool.app", "~/bin/tool", "/etc/hosts", "~/Library/x.pdf", "~/.ssh/id", "~/Documents/link.pdf", "~/없는.pdf"] {
            await presence.clear()
            (outcome, events, _) = try await run(.openFile(path))
            try require(!outcome.success && events.isEmpty, "open_file refuses: \(path)")
        }
        let none = ComputerControl(driver: FakeComputerDriver())
        let unavailable = try await none.perform(.media(.next), prompt: "", confirm: nil)
        try require(!unavailable.success, "without a presence driver the tools say they are unavailable")
    }
}

private extension Optional {
    func unwrapped(_ label: String) throws -> Wrapped {
        guard let value = self else { throw CheckError.failed("missing: \(label)") }
        return value
    }
}
