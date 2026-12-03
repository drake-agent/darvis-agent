import AppKit
import Carbon
import DarvisCore

@MainActor
final class BlueyStopShortcut {
    private var hotKey: EventHotKeyRef?
    private let onStop: () -> Void

    init(onStop: @escaping () -> Void) { self.onStop = onStop }

    func install() -> Bool {
        guard hotKey == nil else { return true }
        guard HotKeyRegistry.installHandler() else { return false }
        HotKeyRegistry.route(.stop) { [weak self] in self?.onStop() }
        guard HotKeyRegistry.register(.stop, keyCode: ThoughtShortcut.stop.keyCode, modifiers: ThoughtShortcut.stop.modifiers, &hotKey) == noErr else {
            HotKeyRegistry.unroute(.stop)
            return false
        }
        return true
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
    }
}
