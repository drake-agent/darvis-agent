import AppKit
import Carbon
import DarvisCore

@MainActor
struct ShortcutTarget {
    let title: String
    let titleObject: String
    let standard: TalkShortcut
    let load: () -> TalkShortcut
    let save: (TalkShortcut) -> Void
    let register: (TalkShortcut) -> OSStatus
    let unregister: () -> Void
    let refusal: (TalkShortcut) -> String?
    var changedNote = ""
}

@MainActor @Observable
class ShortcutRecorder {
    @ObservationIgnored let target: ShortcutTarget
    private(set) var current: TalkShortcut
    var registered = false
    private(set) var recording = false
    private(set) var message: String?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private let windowGuard = ShortcutRecorderGuard()

    init(target: ShortcutTarget) {
        self.target = target
        current = target.load()
    }

    func startRecording() {
        guard !recording else { return }
        guard let owner = NSApp.keyWindow else { message = "설정 창에서 다시 누르기"; return }
        target.unregister()
        registered = false
        recording = true
        message = "\(target.title): 새 조합 누르기 · ⌘·⌥·⌃+키 또는 F키 · esc 취소"
        windowGuard.begin(owner: owner) { [weak self] in self?.cancelRecording() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.recording else { return event }
            guard self.windowGuard.accepts(event) else { self.cancelRecording(); return event }
            self.capture(event)
            return nil
        }
    }

    func cancelRecording() {
        guard recording else { return }
        finishRecording()
        apply(current, announce: false)
    }

    func reset() {
        if recording { finishRecording() }
        apply(target.standard, announce: true)
    }

    func preview(registered: Bool) { self.registered = registered }

    private func capture(_ event: NSEvent) {
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty { cancelRecording(); return }
        let candidate = TalkShortcut(keyCode: UInt32(event.keyCode), modifiers: PushToTalkShortcut.mask(event.modifierFlags),
                                     key: TalkShortcutCenter.keyName(event.keyCode))
        if let refusal = target.refusal(candidate) { message = refusal; return }
        let status = target.register(candidate)
        if status == noErr {
            finishRecording()
            current = candidate
            registered = true
            target.save(candidate)
            message = "\(target.title) 단축키 \(candidate.display)로 바뀜\(target.changedNote)"
        } else {
            message = status == OSStatus(eventHotKeyExistsErr)
                ? "\(candidate.display) · 다른 앱에서 쓰는 중 · 다른 조합 누르기"
                : "\(candidate.display) 단축키 설정 실패(\(status)) · 다른 조합 누르기"
        }
    }

    private func finishRecording() {
        windowGuard.end()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }

    private func apply(_ candidate: TalkShortcut, announce: Bool) {
        if target.register(candidate) == noErr {
            current = candidate
            registered = true
            target.save(candidate)
            message = announce ? "\(target.title) 단축키 기본값으로 돌아감 · \(candidate.display)" : nil
        } else {
            registered = false
            message = "\(candidate.display) · 다른 앱에서 쓰는 중 · 바꾸기로 다른 조합 정하기"
        }
    }
}
