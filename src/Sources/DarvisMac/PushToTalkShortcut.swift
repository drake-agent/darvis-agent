import AppKit
import Carbon
import DarvisCore
import DarvisUI

@MainActor
final class PushToTalkShortcut {
    typealias Role = TalkShortcut.Role
    private var hotKeys: [Role: EventHotKeyRef] = [:]
    private var routed = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var monitors: [Any] = []
    private let model: DarvisViewModel
    private let onBegin: () -> Void
    private let pointing: (() -> PointingSession?)?
    private var held: Role?
    private var detector = ModifierHoldDetector(pairs: [:])
    private var arming: Task<Void, Never>?
    private(set) var current: [Role: TalkShortcut] = [:]
    private(set) var usesLetterFallback = false

    init(model: DarvisViewModel, onBegin: @escaping () -> Void = {}, pointing: (() -> PointingSession?)? = nil) {
        self.model = model
        self.onBegin = onBegin
        self.pointing = pointing
    }

    func install() -> Bool {
        guard installHandler() else { return false }
        if observers.isEmpty {
            observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification)
            observe(NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification)
            observe(NotificationCenter.default, NSApplication.didResignActiveNotification)
        }
        let voice = register(TalkShortcut.load(.voice), role: .voice)
        _ = register(TalkShortcut.load(.point), role: .point)
        _ = register(TalkShortcut.load(.dictate), role: .dictate)
        return voice == noErr
    }

    static var canWatchModifiers: Bool { AXIsProcessTrusted() }

    @discardableResult
    func register(_ shortcut: TalkShortcut, role: Role) -> OSStatus {
        guard installHandler() else { return OSStatus(eventInternalErr) }
        suspend(role)
        if shortcut.isModifierOnly {
            guard Self.canWatchModifiers else {
                guard role == .voice else { return OSStatus(eventInternalErr) }
                let status = registerHotKey(TalkShortcut.legacyLetter, role: role)
                usesLetterFallback = status == noErr
                return status
            }
            current[role] = shortcut
            updateMonitors()
            return noErr
        }
        if role == .voice { usesLetterFallback = false }
        let status = registerHotKey(shortcut, role: role)
        if status == noErr { current[role] = shortcut }
        return status
    }

    private func registerHotKey(_ shortcut: TalkShortcut, role: Role) -> OSStatus {
        var registered: EventHotKeyRef?
        let status = HotKeyRegistry.register(Self.hotKeyID(role), keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, &registered)
        if status == noErr { hotKeys[role] = registered }
        return status
    }

    func suspend(_ role: Role) {
        if let hotKey = hotKeys.removeValue(forKey: role) { UnregisterEventHotKey(hotKey) }
        current[role] = nil
        if role == .voice { usesLetterFallback = false }
        updateMonitors()
        if held == role { release() }
    }

    private func updateMonitors() {
        let pairs = current.compactMapValues { $0.isModifierOnly ? $0.modifiers : nil }
        detector = ModifierHoldDetector(pairs: pairs)
        arming?.cancel(); arming = nil
        if pairs.isEmpty { monitors.forEach(NSEvent.removeMonitor); monitors = []; return }
        guard monitors.isEmpty else { return }
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
        monitors = [global, local].compactMap { $0 }
    }

    static func mask(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= TalkShortcut.command }
        if flags.contains(.shift) { mask |= TalkShortcut.shift }
        if flags.contains(.option) { mask |= TalkShortcut.option }
        if flags.contains(.control) { mask |= TalkShortcut.control }
        return mask
    }

    private func handle(_ event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        let outcome: ModifierHoldDetector.Event?
        if event.type == .flagsChanged { outcome = detector.flagsChanged(Self.mask(event.modifierFlags), at: now) }
        else { outcome = detector.keyDown(at: now) }
        apply(outcome)
        if let due = detector.dueAt, arming == nil {
            arming = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, due - ProcessInfo.processInfo.systemUptime)))
                guard let self, !Task.isCancelled else { return }
                self.arming = nil
                self.apply(self.detector.tick(at: ProcessInfo.processInfo.systemUptime))
            }
        } else if detector.dueAt == nil { arming?.cancel(); arming = nil }
    }

    func interruptArming() {
        apply(detector.keyDown(at: ProcessInfo.processInfo.systemUptime))
        arming?.cancel(); arming = nil
    }

    private func apply(_ event: ModifierHoldDetector.Event?) {
        switch event {
        case .arm?: if held == nil, !model.showCodexPrompt, !model.showSettings { model.armMicrophone() }
        case .cancel?: model.disarmMicrophone()
        case .begin(let role)?: press(role)
        case .end?: release()
        case nil: break
        }
    }

    static func hotKeyID(_ role: Role) -> HotKeyRegistry.ID {
        switch role {
        case .voice: .talk
        case .point: .point
        case .dictate: .dictate
        }
    }

    private func installHandler() -> Bool {
        guard !routed else { return true }
        guard HotKeyRegistry.installHandler() else { return false }
        for role in Role.allCases {
            HotKeyRegistry.route(Self.hotKeyID(role), release: { [weak self] in self?.release() }) { [weak self] in self?.press(role) }
        }
        routed = true
        return true
    }

    func press(_ role: Role = .voice) {
        guard held == nil, !model.showCodexPrompt, !model.showSettings else { return }
        held = role; onBegin()
        model.beginPushToTalk(pointing: role.points ? pointing?() : nil, talkKey: true, dictate: role.dictates)
    }

    func release() {
        guard held != nil else { return }
        held = nil; model.endPushToTalk()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if name == NSApplication.didResignActiveNotification { self?.model.appResignedActive(name.rawValue) }
                else { self?.model.stopListening(reason: name.rawValue) }
            }
        }
        observers.append((center, token))
    }

    deinit {
        for hotKey in hotKeys.values { UnregisterEventHotKey(hotKey) }
        for (center, token) in observers { center.removeObserver(token) }
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
    }
}

@MainActor @Observable
final class TalkShortcutCenter {
    typealias Role = TalkShortcut.Role
    static let shared = TalkShortcutCenter()
    private(set) var current: [Role: TalkShortcut] = Dictionary(uniqueKeysWithValues: Role.allCases.map { ($0, TalkShortcut.load($0)) })
    private(set) var registered: [Role: Bool] = [:]
    private(set) var recording: Role?
    private(set) var message: String?
    private(set) var needsAccessibility = false
    @ObservationIgnored private weak var shortcut: PushToTalkShortcut?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var peakMask: UInt32 = 0
    @ObservationIgnored private var keyPressed = false
    @ObservationIgnored private let windowGuard = ShortcutRecorderGuard()

    func attach(_ shortcut: PushToTalkShortcut, registered voiceRegistered: Bool) {
        self.shortcut = shortcut
        refresh(from: shortcut)
        registered[.voice] = voiceRegistered
        message = voiceRegistered ? nil : "\(display(.voice)) · 다른 앱에서 쓰는 중 · 바꾸기로 다른 조합 정하기"
    }

    private func refresh(from shortcut: PushToTalkShortcut) {
        for role in Role.allCases {
            current[role] = TalkShortcut.load(role)
            registered[role] = shortcut.current[role] != nil || (role == .voice && shortcut.usesLetterFallback)
        }
        needsAccessibility = !PushToTalkShortcut.canWatchModifiers && current.values.contains { $0.isModifierOnly }
    }

    func display(_ role: Role) -> String {
        if role == .voice, shortcut?.usesLetterFallback == true { return TalkShortcut.legacyLetter.display }
        return current[role]?.display ?? role.standard.display
    }

    func isRegistered(_ role: Role) -> Bool { registered[role] ?? false }

    func spoken(_ role: Role) -> String {
        if role == .voice, shortcut?.usesLetterFallback == true { return TalkShortcut.legacyLetter.spoken }
        return (current[role] ?? role.standard).spoken
    }

    func startRecording(_ role: Role) {
        guard recording == nil, shortcut != nil else { return }
        guard let owner = NSApp.keyWindow else { message = "설정 창에서 다시 누르기"; return }
        shortcut?.suspend(role)
        registered[role] = false
        recording = role
        peakMask = 0; keyPressed = false
        message = "\(role.title): 새 조합 누르기 · 수정 키 두 개(⌃⌥) 또는 ⌘·⌥·⌃+키 또는 F키 · esc 취소"
        windowGuard.begin(owner: owner) { [weak self] in self?.cancelRecording() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.recording != nil else { return event }
            guard self.windowGuard.accepts(event) else { self.cancelRecording(); return event }
            self.capture(event)
            return nil
        }
    }

    func cancelRecording() {
        guard let role = recording else { return }
        finishRecording()
        apply(current[role] ?? role.standard, role: role, announce: false)
    }

    func reset(_ role: Role) {
        if recording != nil { finishRecording() }
        apply(role.standard, role: role, announce: true)
    }

    private func capture(_ event: NSEvent) {
        guard let role = recording else { return }
        if event.type == .flagsChanged {
            let mask = PushToTalkShortcut.mask(event.modifierFlags)
            peakMask |= mask
            guard mask == 0, peakMask != 0 else { return }
            defer { peakMask = 0; keyPressed = false }
            guard !keyPressed else { return }
            consider(TalkShortcut(modifiers: peakMask), role: role)
            return
        }
        keyPressed = true
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            cancelRecording(); return
        }
        let candidate = TalkShortcut(keyCode: UInt32(event.keyCode), modifiers: PushToTalkShortcut.mask(event.modifierFlags),
                                     key: Self.keyName(event.keyCode))
        consider(candidate, role: role)
    }

    private func consider(_ candidate: TalkShortcut, role: Role) {
        guard candidate.acceptable else {
            message = candidate.isModifierOnly
                ? "수정 키만 쓸 때는 ⌃⌥⇧⌘ 중 정확히 두 개를 함께 눌렀다 떼 주세요."
                : "\(candidate.display)는 글자 입력과 겹쳐요. ⌘·⌥·⌃ 중 하나와 함께 누르거나 F키를 눌러 주세요."
            return
        }
        if let other = Role.allCases.first(where: { $0 != role && candidate == (current[$0] ?? $0.standard) }) {
            message = "\(candidate.display) · ‘\(other.title)’에서 쓰는 중 · 다른 조합 누르기"
            return
        }
        if let refusal = ShortcutConflicts.refusal(candidate, for: .talk) { message = refusal; return }
        guard let shortcut else { finishRecording(); return }
        let status = shortcut.register(candidate, role: role)
        if status == noErr {
            finishRecording()
            current[role] = candidate
            candidate.save(role)
            refresh(from: shortcut)
            message = role.dictates ? "\(role.title) 단축키 \(display(role))로 바뀜 · 누른 채 말하고 놓으면 지금 칸에 입력"
                : "\(role.title) 단축키 \(display(role))로 바뀜 · 누른 채 말하고 놓으면 보냄"
        } else if status == OSStatus(eventHotKeyExistsErr) {
            message = "\(candidate.display) · 다른 앱에서 쓰는 중 · 다른 조합 누르기"
        } else if candidate.isModifierOnly, !PushToTalkShortcut.canWatchModifiers {
            message = "수정 키만 쓰려면 손쉬운 사용 권한 필요 · 설정 → 권한"
        } else {
            message = "\(candidate.display) 단축키 설정 실패(\(status)) · 다른 조합 누르기"
        }
    }

    private func finishRecording() {
        windowGuard.end()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }

    private func apply(_ candidate: TalkShortcut, role: Role, announce: Bool) {
        guard let shortcut else { return }
        if shortcut.register(candidate, role: role) == noErr {
            current[role] = candidate
            candidate.save(role)
            refresh(from: shortcut)
            message = announce ? "\(role.title) 단축키 기본값으로 돌아감 · \(display(role))" : nil
        } else {
            registered[role] = false
            message = "\(candidate.display) 단축키 설정 실패 · 바꾸기로 다른 조합 정하기"
        }
    }

    static func keyName(_ code: UInt16) -> String {
        let special: [UInt16: String] = [49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 53: "Esc", 117: "⌦",
                                         123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "PgUp", 121: "PgDn"]
        if let name = special[code] { return name }
        let functionNames: [UInt16: Int] = [122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10,
                                            103: 11, 111: 12, 105: 13, 107: 14, 113: 15, 106: 16, 64: 17, 79: 18, 80: 19, 90: 20]
        if let number = functionNames[code] { return "F\(number)" }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "키 \(code)" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return "키 \(code)" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}
