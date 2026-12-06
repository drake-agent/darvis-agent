import AppKit
import CoreGraphics
import DarvisHost

@MainActor
final class SystemHumanPresenceSource: HumanPresenceSource {
    static let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                                .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
    private var deliver: (@Sendable (HumanSignal) -> Void)?
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var retry: Timer?
    private var baseline = NSEvent.mouseLocation

    nonisolated func start(_ deliver: @escaping @Sendable (HumanSignal) -> Void) {
        MainActor.assumeIsolated { begin(deliver) }
    }

    private func begin(_ deliver: @escaping @Sendable (HumanSignal) -> Void) {
        self.deliver = deliver
        observe()
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        let onConsole = (session?[kCGSessionOnConsoleKey as String] as? Bool) ?? (session == nil ? false : true)
        deliver(.blocked(.locked, locked))
        deliver(.blocked(.sessionInactive, !onConsole))
        deliver(.blocked(.displaysAsleep, CGDisplayIsAsleep(CGMainDisplayID()) != 0))
        install()
    }

    private func install() {
        guard AXIsProcessTrusted(),
              let global = NSEvent.addGlobalMonitorForEvents(matching: Self.events, handler: { [weak self] event in
                  let signal = Self.signal(event)
                  MainActor.assumeIsolated { self?.seen(signal, event: event) }
              }),
              let local = NSEvent.addLocalMonitorForEvents(matching: Self.events, handler: { [weak self] event in
                  if event.type != .mouseMoved { self?.seen(Self.signal(event), event: event) }
                  return event
              }) else {
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors.removeAll()
            deliver?(.watching(false))
            scheduleRetry()
            return
        }
        monitors = [global, local]
        retry?.invalidate()
        retry = nil
        deliver?(.watching(true))
    }

    private func scheduleRetry() {
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.monitors.isEmpty else { return }
                self.install()
            }
        }
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter, distributed = DistributedNotificationCenter.default()
        let pairs: [(NotificationCenter, Notification.Name, HumanSignal)] = [
            (distributed, .init("com.apple.screenIsLocked"), .blocked(.locked, true)),
            (distributed, .init("com.apple.screenIsUnlocked"), .blocked(.locked, false)),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .blocked(.sessionInactive, true)),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .blocked(.sessionInactive, false)),
            (workspace, NSWorkspace.screensDidSleepNotification, .blocked(.displaysAsleep, true)),
            (workspace, NSWorkspace.screensDidWakeNotification, .blocked(.displaysAsleep, false)),
        ]
        for (center, name, signal) in pairs {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.deliver?(signal) }
            }))
        }
    }

    nonisolated static func signal(_ event: NSEvent) -> HumanSignal {
        let pid = event.cgEvent.map { $0.getIntegerValueField(.eventSourceUnixProcessID) }
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: return .pointerMove(travel: 0, pid: pid)
        case .scrollWheel: return .scroll(pid: pid)
        case .keyDown: return .key(pid: pid)
        default: return .button(pid: pid)
        }
    }

    private func seen(_ signal: HumanSignal, event: NSEvent) {
        let here = NSEvent.mouseLocation
        let own = Int64(ProcessInfo.processInfo.processIdentifier)
        switch signal {
        case .pointerMove(_, let pid):
            if pid == own { baseline = here; return }
            let travel = hypot(here.x - baseline.x, here.y - baseline.y)
            if travel >= HumanPresenceWatch.minimumTravel { baseline = here }
            deliver?(.pointerMove(travel: travel, pid: pid))
        case .button(let pid), .scroll(let pid):
            if pid == own { baseline = here }
            deliver?(signal)
        default:
            deliver?(signal)
        }
    }
}
