import Carbon

@MainActor
enum HotKeyRegistry {
    enum ID: UInt32, CaseIterable {
        case talk = 1, stop = 2, textGrab = 7, thought = 11, call = 13, point = 14, dictate = 15
        case tileNext = 16, tilePrevious = 17, tile = 18, redline = 20, sessions = 21
    }

    nonisolated static let signature: OSType = 0x44525653

    private struct Route {
        let press: () -> Void
        let release: (() -> Void)?
    }

    private static var handler: EventHandlerRef?
    private static var routes: [UInt32: Route] = [:]

    static let holdIDs: Set<UInt32> = [ID.talk.rawValue, ID.point.rawValue, ID.dictate.rawValue]

    static var beforePress: (() -> Void)?

    static func installHandler() -> Bool {
        guard handler == nil else { return true }
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                  identifier.signature == HotKeyRegistry.signature else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            return MainActor.assumeIsolated { HotKeyRegistry.dispatch(identifier.id, pressed: pressed) }
        }, events.count, &events, nil, &handler)
        guard status == noErr else { handler = nil; return false }
        return true
    }

    static func route(_ id: ID, release: (() -> Void)? = nil, press: @escaping () -> Void) {
        routes[id.rawValue] = Route(press: press, release: release)
    }

    static func unroute(_ id: ID) {
        routes[id.rawValue] = nil
    }

    static func register(_ id: ID, keyCode: UInt32, modifiers: UInt32, _ hotKey: inout EventHotKeyRef?) -> OSStatus {
        RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: signature, id: id.rawValue),
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    static func dispatch(_ id: UInt32, pressed: Bool) -> OSStatus {
        guard let route = routes[id] else { return OSStatus(eventNotHandledErr) }
        if pressed {
            if !holdIDs.contains(id) { beforePress?() }
            route.press()
            return noErr
        }
        guard let release = route.release else { return OSStatus(eventNotHandledErr) }
        release()
        return noErr
    }
}

private struct HotKeyInterruptCheckFailed: Error, CustomStringConvertible {
    let description: String
}

@MainActor func checkHotKeyInterrupt(to directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let savedHook = HotKeyRegistry.beforePress
    defer { HotKeyRegistry.beforePress = savedHook }
    var log: [String] = []
    var lines: [String] = []
    var failures: [String] = []
    for id in HotKeyRegistry.ID.allCases {
        HotKeyRegistry.route(id, release: { log.append("release") }, press: { log.append("press") })
    }
    defer { HotKeyRegistry.ID.allCases.forEach(HotKeyRegistry.unroute) }
    HotKeyRegistry.beforePress = { log.append("interrupt") }
    var nonTalk: [String] = []
    var talk: [String] = []
    var nonTalkOK = true
    var talkOK = true
    for id in HotKeyRegistry.ID.allCases {
        log = []
        let status = HotKeyRegistry.dispatch(id.rawValue, pressed: true)
        let hold = HotKeyRegistry.holdIDs.contains(id.rawValue)
        let want = hold ? ["press"] : ["interrupt", "press"]
        lines.append("press \(id): \(log.joined(separator: ",")) status=\(status)")
        if hold { talk.append("\(id)") } else { nonTalk.append("\(id)") }
        guard log != want || status != noErr else { continue }
        failures.append("press \(id): got \(log), want \(want), status \(status)")
        if hold { talkOK = false } else { nonTalkOK = false }
    }
    if nonTalkOK { print("PASS: non-talk presses interrupt once, before the feature: \(nonTalk.joined(separator: " "))") }
    if talkOK { print("PASS: talk ids never interrupt: \(talk.joined(separator: " "))") }
    let afterPresses = failures.count
    for id in HotKeyRegistry.ID.allCases {
        log = []
        let status = HotKeyRegistry.dispatch(id.rawValue, pressed: false)
        lines.append("release \(id): \(log.joined(separator: ",")) status=\(status)")
        if log != ["release"] || status != noErr { failures.append("release \(id): got \(log), status \(status)") }
    }
    if failures.count == afterPresses { print("PASS: releases never interrupt") }
    let afterReleases = failures.count
    HotKeyRegistry.unroute(.stop)
    log = []
    let unrouted = HotKeyRegistry.dispatch(HotKeyRegistry.ID.stop.rawValue, pressed: true)
    lines.append("press unrouted stop: \(log.joined(separator: ",")) status=\(unrouted)")
    if !log.isEmpty || unrouted != OSStatus(eventNotHandledErr) { failures.append("unrouted press: got \(log), status \(unrouted)") }
    HotKeyRegistry.route(.stop, release: { log.append("release") }, press: { log.append("press") })
    if failures.count == afterReleases { print("PASS: an unrouted press does not interrupt and stays unhandled") }
    let afterUnrouted = failures.count
    HotKeyRegistry.beforePress = nil
    for id in HotKeyRegistry.ID.allCases {
        log = []
        let status = HotKeyRegistry.dispatch(id.rawValue, pressed: true)
        lines.append("no hook press \(id): \(log.joined(separator: ",")) status=\(status)")
        if log != ["press"] || status != noErr { failures.append("no hook press \(id): got \(log), status \(status)") }
    }
    if failures.count == afterUnrouted { print("PASS: with no hook every routed press still runs") }
    try lines.joined(separator: "\n").write(to: directory.appendingPathComponent("hotkey-interrupt.txt"), atomically: true, encoding: .utf8)
    guard failures.isEmpty else { throw HotKeyInterruptCheckFailed(description: failures.joined(separator: "\n")) }
}
