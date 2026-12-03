import AppKit
import DarvisCore
import DarvisUI

@MainActor func checkShortcutRecorder(to directory: URL, model: DarvisViewModel) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let defaults = UserDefaults.standard
    let keys = [TextGrabController.storageKey, ThoughtShortcut.storageKey] + TalkShortcut.Role.allCases.map(\.storageKey)
    let saved = keys.map { defaults.object(forKey: $0) }
    let before = keys.map { defaults.string(forKey: $0) ?? "" }
    let textGrab = TextGrabShortcutCenter.shared
    let thought = ThoughtShortcutCenter.shared
    let talk = TalkShortcutCenter.shared
    let talkShortcut = PushToTalkShortcut(model: model)
    talk.attach(talkShortcut, registered: talkShortcut.install())
    var cases: [[String: String]] = []

    func window(_ title: String, x: CGFloat) -> NSWindow {
        let window = NSPanel(contentRect: NSRect(x: x, y: 300, width: 320, height: 200), styleMask: [.titled, .closable, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .floating
        return window
    }
    let windowA = window("Shortcut recorder check A", x: 200)
    let windowB = window("Shortcut recorder check B", x: 600)

    var cleaned = false
    func cleanUp() throws {
        guard !cleaned else { return }
        cleaned = true
        textGrab.cancelRecording()
        thought.cancelRecording()
        talk.cancelRecording()
        TextGrabController.shared.unregister()
        for role in TalkShortcut.Role.allCases { talkShortcut.suspend(role) }
        ThoughtHotKey.shared.unregister()
        for (key, value) in zip(keys, saved) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        let after = keys.map { defaults.string(forKey: $0) ?? "" }
        let report: [String: Any] = ["cases": cases, "before": Dictionary(uniqueKeysWithValues: zip(keys, before)),
                                     "after": Dictionary(uniqueKeysWithValues: zip(keys, after)), "unchanged": before == after]
        windowA.close()
        windowB.close()
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("check.json"))
    }
    defer { try? cleanUp() }

    func settle(_ ms: Int = 300) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    func makeKey(_ window: NSWindow) async throws {
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<20 {
            window.makeKeyAndOrderFront(nil)
            if NSApp.keyWindow === window { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PanelCheckError.failed("no key window (active \(NSApp.isActive), key \(NSApp.keyWindow?.title ?? "nil"), \(window.title) key \(window.isKeyWindow))")
    }
    func post(keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags, to window: NSWindow) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: keyCode) else {
            throw PanelCheckError.failed("could not make a key event")
        }
        NSApp.postEvent(event, atStart: false)
    }
    func record(_ name: String, _ pass: Bool, _ detail: String) throws {
        cases.append(["case": name, "result": pass ? "pass" : "fail", "detail": detail])
        guard pass else { throw PanelCheckError.failed("\(name): \(detail)") }
        print("PASS: \(name): \(detail)")
    }

    struct Recorder {
        let name: String
        let key: String
        let start: @MainActor () -> Void
        let cancel: @MainActor () -> Void
        let recording: @MainActor () -> Bool
        let current: @MainActor () -> String
        let message: @MainActor () -> String?
        let control: (code: UInt16, name: String, character: Int)
    }
    let recorders = [
        Recorder(name: "text-grab", key: TextGrabController.storageKey, start: { textGrab.startRecording() }, cancel: { textGrab.cancelRecording() },
                 recording: { textGrab.recording }, current: { textGrab.current.display }, message: { textGrab.message },
                 control: (64, "F17", NSF17FunctionKey)),
        Recorder(name: "thought", key: ThoughtShortcut.storageKey, start: { thought.startRecording() }, cancel: { thought.cancelRecording() },
                 recording: { thought.recording }, current: { thought.current.display }, message: { thought.message },
                 control: (79, "F18", NSF18FunctionKey)),
        Recorder(name: "talk", key: TalkShortcut.Role.voice.storageKey, start: { talk.startRecording(.voice) }, cancel: { talk.cancelRecording() },
                 recording: { talk.recording != nil }, current: { talk.display(.voice) }, message: { talk.message },
                 control: (80, "F19", NSF19FunctionKey)),
    ]

    try await makeKey(windowA)
    windowB.orderFront(nil)
    for recorder in recorders {
        try await makeKey(windowA)
        recorder.start()
        try record("\(recorder.name) r1 start", recorder.recording(), "recording after 바꾸기")
        windowA.close()
        try await settle()
        try record("\(recorder.name) r1 window closed", !recorder.recording(), "recording ended when its window closed")

        try await makeKey(windowA)
        windowB.orderFront(nil)
        let shortcutBefore = recorder.current()
        let storedBefore = defaults.string(forKey: recorder.key)
        recorder.start()
        try record("\(recorder.name) r2 start", recorder.recording(), "recording after 바꾸기")
        try post(keyCode: 9, characters: "v", flags: [.command], to: windowB)
        try await settle()
        let shortcutAfter = recorder.current()
        let storedAfter = defaults.string(forKey: recorder.key)
        try record("\(recorder.name) r2 other window", !recorder.recording() && shortcutAfter == shortcutBefore && storedAfter == storedBefore,
                   "recording \(recorder.recording()), shortcut \(shortcutBefore) -> \(shortcutAfter), saved \(storedBefore ?? "nil") -> \(storedAfter ?? "nil")")

        try await makeKey(windowA)
        recorder.start()
        try record("\(recorder.name) r3 start", recorder.recording(), "recording after 바꾸기")
        let character = String(Character(UnicodeScalar(UInt32(recorder.control.character))!))
        try post(keyCode: recorder.control.code, characters: character, flags: [], to: windowA)
        try await settle()
        let taken = recorder.current().contains(recorder.control.name) || (recorder.message() ?? "").contains(recorder.control.name)
        try record("\(recorder.name) r3 recording window", taken,
                   "current \(recorder.current()), message \(recorder.message() ?? "nil")")
        recorder.cancel()
    }
    try cleanUp()
    print("DARVIS_SHORTCUT_RECORDER_OK")
}
