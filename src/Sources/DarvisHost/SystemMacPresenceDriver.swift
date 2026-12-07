#if os(macOS)
import AppKit
import ApplicationServices
import EventKit
import DarvisCore

public enum MacCalendar {
    public static let store = EKEventStore()

    public static var hasFullAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    public static var statusText: String {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: "연결됨"
        case .writeOnly: "쓰기만 허용됨"
        case .denied, .restricted: "거부됨 — 시스템 설정에서 켜 주세요"
        case .notDetermined: "연결 안 됨"
        @unknown default: "알 수 없음"
        }
    }

    public static func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    @MainActor public static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
    }

    static let savedKey = "darvis.calendar.saved"
    public static func recordSaved(_ identifier: String?, defaults: UserDefaults = .standard) {
        guard let identifier, !identifier.isEmpty else { return }
        var saved = defaults.stringArray(forKey: savedKey) ?? []
        saved.removeAll { $0 == identifier }
        saved.append(identifier)
        defaults.set(Array(saved.suffix(200)), forKey: savedKey)
    }

    public static func isDarvisSaved(_ identifier: String, defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: savedKey) ?? []).contains(identifier)
    }

    static func events(from: Date, to: Date) -> [EKEvent] {
        guard hasFullAccess else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate)
    }
}

public final class SystemMacPresenceDriver: MacPresenceDriver, @unchecked Sendable {
    package let queue = DispatchQueue(label: "app.darvis.presence.ax")
    private let fast: SystemFastIntentDriver
    static let messagingTimeout: Float = 0.25
    static let walkBudget: TimeInterval = 1.5

    public init(fast: SystemFastIntentDriver = SystemFastIntentDriver()) { self.fast = fast }

    public var homeDirectory: String { FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path }

    public func accessibilityTrusted() async -> Bool { AXIsProcessTrusted() }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: work()) } }
    }

    static func runningApp(_ name: String?) -> NSRunningApplication? {
        guard let name, !name.isEmpty else { return NSWorkspace.shared.frontmostApplication }
        let wanted = name.lowercased().replacingOccurrences(of: " ", with: "")
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        func normal(_ text: String?) -> String { (text ?? "").lowercased().replacingOccurrences(of: " ", with: "") }
        return apps.first { normal($0.bundleIdentifier) == wanted || normal($0.localizedName) == wanted }
            ?? apps.first { normal($0.localizedName).contains(wanted) }
    }

    public func windowElements(app: String?, limit: Int) async -> AppWindowElements? {
        await windowElements(app: app, limit: limit, deadline: nil)
    }

    public func windowElements(app: String?, limit: Int, deadline: Deadline?) async -> AppWindowElements? {
        if let deadline, deadline.expired { return nil }
        guard let running = Self.runningApp(app) else { return nil }
        let pid = running.processIdentifier
        let info = MomentApp(name: running.localizedName ?? running.bundleIdentifier ?? "앱", bundleID: running.bundleIdentifier ?? "", pid: pid)
        let fromFront = app?.isEmpty ?? true
        guard !MomentContext.isBlocked(info) else { return AppWindowElements(app: info, elements: [], fromFront: fromFront) }
        switch await onQueue(deadline: deadline, { () -> (Walk, [String]?)? in
            if let deadline, deadline.expired { return nil }
            let effective = deadline.map { $0.capped(at: .seconds(Self.walkBudget)) } ?? Deadline(seconds: Self.walkBudget)
            guard let (window, found, windowTexts) = Self.walk(pid: pid, limit: limit, deadline: effective) else { return nil }
            return (Walk(pid: pid, bundleID: info.bundleID, window: window, elements: found), windowTexts)
        }) {
        case .timedOut, .cancelled:
            return nil
        case .value(let walked):
            let walk = walked?.0
            return AppWindowElements(app: info, elements: walk?.found.map(\.info) ?? [], fromFront: fromFront, handle: walk,
                                     windowTexts: walked.flatMap { $0.1 })
        }
    }

    final class Walk: WalkHandle, @unchecked Sendable {
        let pid: pid_t
        let bundleID: String
        let window: AXUIElement
        let found: [(info: UIElementInfo, element: AXUIElement)]
        init(pid: pid_t, bundleID: String, window: AXUIElement, elements: [(info: UIElementInfo, element: AXUIElement)]) {
            self.pid = pid; self.bundleID = bundleID; self.window = window; self.found = elements
        }
        override func sameWindow(as other: WalkHandle) -> Bool {
            guard let otherWalk = other as? Walk else { return false }
            return pid == otherWalk.pid && bundleID == otherWalk.bundleID && CFEqual(window, otherWalk.window)
        }
    }

    public func press(_ target: ElementTarget, allowed: @escaping @Sendable () -> Bool) async -> PressResult {
        let gate = AppLaunchGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<PressResult, Never>) in
                queue.async {
                    guard let (element, action) = Self.verified(target) else { continuation.resume(returning: .changed); return }
                    var result = PressResult.stopped
                    _ = gate.dispatch {
                        guard allowed() else { return }
                        guard Self.identityHolds(target) else { result = .changed; return }
                        result = AXUIElementPerformAction(element, action as CFString) == .success ? .pressed : .failed
                    }
                    continuation.resume(returning: result)
                }
            }
        } onCancel: { _ = gate.cancel() }
    }

    static func identityHolds(_ target: ElementTarget) -> Bool {
        guard let pid = target.app.pid, let running = NSRunningApplication(processIdentifier: pid) else { return false }
        return MacPresence.identityHolds(target, runningBundleID: running.bundleIdentifier, runningName: running.localizedName ?? "",
                                         terminated: running.isTerminated, frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                         hidden: running.isHidden)
    }

    static func verified(_ target: ElementTarget) -> (AXUIElement, String)? {
        guard let walk = target.handle as? Walk, let pid = target.app.pid, walk.pid == pid, walk.bundleID == target.app.bundleID,
              let entry = walk.found.first(where: { $0.info.id == target.element.id }), entry.info == target.element,
              identityHolds(target) else { return nil }
        let element = entry.element
        var reader = AXReader(budget: 1)
        let root = AXUIElementCreateApplication(pid)
        let liveTexts = Self.texts(of: element, reader: &reader)
        guard let window = Self.primaryWindow(of: root, reader: &reader),
              CFEqual(window, walk.window),
              let own: AXUIElement = reader.get(element, kAXWindowAttribute), CFEqual(own, walk.window),
              reader.get(element, kAXRoleAttribute) as String? == target.element.role,
              Self.safeWalkTitle(from: liveTexts) == target.element.title,
              liveTexts == target.element.texts,
              reader.get(element, kAXEnabledAttribute) as Bool? == true else { return nil }
        let (hiddenError, hiddenValue) = reader.copy(element, "AXHidden")
        switch hiddenError {
        case .success: guard (hiddenValue as? Bool) == false else { return nil }
        case .noValue, .attributeUnsupported: break
        default: return nil
        }
        guard let names = reader.actionNames(element), let action = MacPresence.chooseAction(names) else { return nil }
        return (element, action)
    }

    struct AXReader {
        let deadline: Deadline
        init(budget: TimeInterval) { deadline = Deadline(seconds: budget) }
        init(deadline: Deadline) { self.deadline = deadline }
        var expired: Bool { deadline.remainingSeconds <= 0.01 }
        func arm(_ element: AXUIElement) -> Bool {
            let left = deadline.remainingSeconds
            guard left > 0.01 else { return false }
            AXUIElementSetMessagingTimeout(element, Float(min(Double(SystemMacPresenceDriver.messagingTimeout), left)))
            return true
        }
        mutating func get<T>(_ element: AXUIElement, _ name: String) -> T? {
            guard arm(element) else { return nil }
            return SystemComputerDriver.attribute(element, name)
        }
        func copy(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
            guard arm(element) else { return (.cannotComplete, nil) }
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            return (error, value)
        }
        func actionNames(_ element: AXUIElement) -> [String]? {
            guard arm(element) else { return nil }
            var names: CFArray?
            guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return nil }
            return list
        }
    }

    package static func safeWalkTitle(from rawTexts: [String]) -> String {
        guard let first = rawTexts.first, !first.isEmpty else { return "" }
        if rawTexts.contains(where: SecretText.Strict.trips) || SecretText.Strict.trips(rawTexts.joined(separator: "\n")) {
            return SecretText.Strict.hiddenLine
        }
        let scrubbed = SecretText.scrub(first)
        return String(scrubbed.prefix(120))
    }

    static func title(of element: AXUIElement, reader: inout AXReader) -> String {
        safeWalkTitle(from: texts(of: element, reader: &reader))
    }

    static func texts(of element: AXUIElement, reader: inout AXReader) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute].compactMap { name -> String? in
            let text = (reader.get(element, name) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
    }

    static func walk(pid: pid_t, limit: Int, deadline: Deadline = Deadline(seconds: walkBudget)) -> (AXUIElement, [(info: UIElementInfo, element: AXUIElement)], [String]?)? {
        var reader = AXReader(deadline: deadline)
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = Self.primaryWindow(of: root, reader: &reader) else { return nil }
        var queue = [window], index = 0, found: [(UIElementInfo, AXUIElement)] = [], words: [String] = []
        while index < queue.count, index < 4_000, found.count < limit, !reader.expired {
            let element = queue[index]; index += 1
            if (reader.get(element, "AXHidden") as Bool?) == true { continue }
            let role: String = reader.get(element, kAXRoleAttribute) ?? ""
            if MacPresence.isListed(role) {
                let rawTexts = Self.texts(of: element, reader: &reader)
                let title = Self.safeWalkTitle(from: rawTexts)
                let enabled = (reader.get(element, kAXEnabledAttribute) as Bool?) ?? true
                let axID = (reader.get(element, kAXIdentifierAttribute) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty || MacPresence.fieldRoles.contains(role) {
                    found.append((UIElementInfo(role: role, title: title, enabled: enabled, id: found.count,
                                                texts: rawTexts,
                                                axIdentifier: (axID?.isEmpty == false) ? axID : nil), element))
                }
            } else {
                words += Self.texts(of: element, reader: &reader)
                if role == kAXStaticTextRole || role == "AXHeading", let value = (reader.get(element, kAXValueAttribute) as String?), !value.isEmpty {
                    words.append(value)
                }
            }
            queue.append(contentsOf: (reader.get(element, kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        let complete = index >= queue.count && !reader.expired
        return (window, found, complete ? words : nil)
    }

    public func calendarAccess() async -> Bool { MacCalendar.hasFullAccess }

    public func events(from: Date, to: Date) async throws -> [CalendarEventInfo] {
        await onQueue {
            MacCalendar.events(from: from, to: to).map {
                CalendarEventInfo(title: $0.title ?? "(제목 없음)", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay, calendar: $0.calendar?.title ?? "",
                                  location: $0.location)
            }
        }
    }

    public func createEvent(title: String, start: Date, end: Date, notes: String?) async throws -> String {
        guard MacCalendar.hasFullAccess, let calendar = MacCalendar.store.defaultCalendarForNewEvents else {
            throw DarvisError.unsupported(ComputerControl.calendarMissing)
        }
        let event = EKEvent(eventStore: MacCalendar.store)
        event.title = title; event.startDate = start; event.endDate = end; event.notes = notes; event.calendar = calendar
        do { try MacCalendar.store.save(event, span: .thisEvent, commit: true) }
        catch { throw DarvisError.unsupported("일정을 저장하지 못했어요: \(error.localizedDescription)") } // copy:prompt
        MacCalendar.recordSaved(event.eventIdentifier)
        return calendar.title
    }

    public func media(_ action: MediaAction) async throws -> String {
        switch action {
        case .play, .pause, .next, .previous:
            guard AXIsProcessTrusted() else { throw DarvisError.unsupported(ComputerControl.accessibilityMissing) }
            let players = await fast.runningPlayers()
            guard !players.isEmpty else { return "음악·Spotify 같은 재생 앱이 실행 중이 아니어서 미디어 키를 누르지 않았어요." }
            let command: MediaCommand = action == .next ? .next : action == .previous ? .previous : action == .pause ? .pause : .play
            try await fast.mediaKey(command)
            switch action {
            case .next: return "다음 곡으로 넘겼어요."
            case .previous: return "이전 곡으로 돌렸어요."
            default: return "재생/일시정지 키를 눌렀어요(같은 키라 지금 상태가 바뀌어요)."
            }
        case .volumeUp, .volumeDown:
            guard let current = await fast.volume() else { throw DarvisError.unsupported("출력 볼륨을 읽지 못했어요.") } // copy:prompt
            let up = action == .volumeUp
            let target = min(1, max(0, current + (up ? 0.0625 : -0.0625)))
            guard await fast.setVolume(target) else { throw DarvisError.unsupported("출력 볼륨을 바꾸지 못했어요.") } // copy:prompt
            if up, await fast.isMuted() == true { _ = await fast.setMuted(false) }
            let now = await fast.volume() ?? target
            return "볼륨을 \(Int((now * 100).rounded()))%로 \(up ? "올렸어요" : "낮췄어요")."
        case .mute:
            guard await fast.setMuted(true) else { throw DarvisError.unsupported("음소거를 바꾸지 못했어요.") } // copy:prompt
            return "음소거했어요."
        case .setVolume(let percent):
            guard await fast.setVolume(Double(percent) / 100) else { throw DarvisError.unsupported("출력 볼륨을 바꾸지 못했어요.") } // copy:prompt
            if percent > 0, await fast.isMuted() == true { _ = await fast.setMuted(false) }
            let now = await fast.volume().map { Int(($0 * 100).rounded()) } ?? percent
            return "볼륨을 \(now)%로 맞췄어요."
        }
    }

    public func spotlight(_ query: String, limit: Int) async throws -> [FileHit] {
        try await spotlight(query, limit: limit, mdfind: URL(fileURLWithPath: "/usr/bin/mdfind"), timeout: 5)
    }

    package func spotlight(_ query: String, limit: Int, mdfind: URL, timeout: TimeInterval) async throws -> [FileHit] {
        let home = homeDirectory
        var command = ChildProcess.Command(executable: mdfind, arguments: ["-onlyin", home, query],
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        command.discardsStderr = true
        let (status, output) = await ChildProcess.executeLocal(command, timeout: timeout)
        guard status != -1 else { return [] }
        let paths = output.split(separator: "\n").prefix(limit).map(String.init)
        return paths.compactMap { path in
            guard MacPresence.isAllowedPath(path, home: home) else { return nil }
            return Self.info(path)
        }
    }

    public func fileInfo(_ path: String) async -> FileHit? { Self.info(path) }

    static func info(_ path: String) -> FileHit? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &directory) else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: resolved))?[.modificationDate] as? Date
        return FileHit(path: resolved, isDirectory: directory.boolValue, isExecutable: FileManager.default.isExecutableFile(atPath: resolved),
                       modified: modified, isHidden: hidden(resolved))
    }

    static func hidden(_ path: String) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        var url = URL(fileURLWithPath: path)
        while url.path.hasPrefix(home + "/") {
            if (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) ?? true { return true }
            url.deleteLastPathComponent()
        }
        return false
    }

    public func open(_ path: String) async throws {
        let opened = await MainActor.run { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        guard opened else { throw DarvisError.unsupported("파일을 열지 못했어요.") } // copy:prompt
    }
}
#endif
