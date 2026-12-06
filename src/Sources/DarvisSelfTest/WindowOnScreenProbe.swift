import AppKit
import CoreGraphics

@MainActor func windowServerShowsWindows(within limit: Duration = .seconds(5)) -> Bool {
    let probe = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160), styleMask: [.titled], backing: .buffered, defer: false)  // design-ok:
    probe.center()
    probe.level = .floating
    probe.isReleasedWhenClosed = false
    probe.makeKeyAndOrderFront(nil)
    defer { probe.close() }
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if probe.isVisible && probe.occlusionState.contains(.visible) { return true }
        if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
    }
    if probe.isVisible && probe.occlusionState.contains(.visible) { return true }
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    print("window probe: not on screen after \(limit) (ordered in \(probe.isVisible), occlusion \(probe.occlusionState.rawValue), on console \(session[kCGSessionOnConsoleKey] ?? "?"), screen locked \(session["CGSSessionScreenIsLocked"] ?? "no"))")
    return false
}
