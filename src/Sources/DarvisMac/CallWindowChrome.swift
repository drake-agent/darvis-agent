import AppKit
import AVFoundation
import OSLog
import Carbon
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

final class CallNSWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class CallPillPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

struct CallPillRoot: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let controller: CallWindowController

    var body: some View {
        CallPillView(model: model, call: call, onCard: { controller.toggleLiteCard($0) },
                     onMute: { controller.toggleMute() }, onEnd: { controller.close() })
            .ignoresSafeArea()
    }
}

struct CallRoot: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let controller: CallWindowController
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String

    var body: some View {
        CallShell(call: call, faceState: model.characterState, color: DarvisCharacterColor.body(colorHex)) {
            CallWindowView(model: model, call: call, onMute: { controller.toggleMute() },
                           onShareScreen: { controller.toggleShareScreen() }, onEnd: { controller.close() }) {
                CallWorkPanel(model: model, call: call)
            }
        }
        .ignoresSafeArea()
    }
}

@MainActor
final class CallHotKey {
    static let shared = CallHotKey()
    static let label = "⌃⌥C"
    static let keyCode = UInt32(kVK_ANSI_C)
    static let modifiers = UInt32(controlKey | optionKey)
    private var hotKey: EventHotKeyRef?
    private var routed = false
    private(set) var registered = false
    var onPress: () -> Void = {}

    func install() -> Bool {
        guard hotKey == nil else { return true }
        if !routed {
            guard HotKeyRegistry.installHandler() else { return false }
            HotKeyRegistry.route(.call) { [weak self] in self?.fire(from: "carbon") }
            routed = true
        }
        let status = HotKeyRegistry.register(.call, keyCode: Self.keyCode, modifiers: Self.modifiers, &hotKey)
        registered = status == noErr
        if !registered { hotKey = nil }
        log.notice("call hot key ⌃⌥C registration status \(status, privacy: .public)")
        installMonitors()
        return registered
    }

    private let log = Logger(subsystem: "app.darvis", category: "CallHotKey")
    private var lastFired = Date.distantPast
    private var monitors: [Any] = []

    func fire(from source: String) {
        guard Date().timeIntervalSince(lastFired) > 0.4 else { return }
        lastFired = Date()
        log.notice("call hot key pressed (\(source, privacy: .public))")
        onPress()
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let matches: (NSEvent) -> Bool = { event in
            event.keyCode == UInt16(kVK_ANSI_C) && !event.isARepeat
                && event.modifierFlags.intersection([.control, .option, .command, .shift]) == [.control, .option]
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard matches(event) else { return }
            MainActor.assumeIsolated { self?.fire(from: "monitor") }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard matches(event) else { return event }
            self?.fire(from: "local monitor")
            return nil
        }) { monitors.append(local) }
    }
}
