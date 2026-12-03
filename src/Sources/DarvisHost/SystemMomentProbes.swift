#if os(macOS)
import AppKit
import ApplicationServices
import EventKit
import DarvisCore

public final class SystemMomentProbes: MomentProbing, @unchecked Sendable {
    public static let shared = SystemMomentProbes()
    private let axQueue = DispatchQueue(label: "app.darvis.moment.ax")
    private let calendarQueue = DispatchQueue(label: "app.darvis.moment.calendar")
    private let lock = NSLock()
    private var lastChangeCount: Int?
    private var lastChange: Date?
    private var timer: DispatchSourceTimer?
    static let messagingTimeout: Float = 0.06

    public init() {}

    public func start() {
        lock.withLock {
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            source.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(200))
            source.setEventHandler { [weak self] in self?.tick() }
            timer = source
            source.resume()
        }
    }

    private func tick() {
        let count = NSPasteboard.general.changeCount
        lock.withLock {
            if let last = lastChangeCount, last != count { lastChange = Date() }
            lastChangeCount = count
        }
    }

    public func frontApp() async -> MomentApp? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return MomentApp(name: app.localizedName ?? app.bundleIdentifier ?? "", bundleID: app.bundleIdentifier ?? "", pid: app.processIdentifier)
    }

    public func focus(pid: Int32) async -> MomentFocus? {
        guard AXIsProcessTrusted() else { return nil }
        return await withCheckedContinuation { continuation in
            axQueue.async { continuation.resume(returning: Self.readFocus(pid: pid)) }
        }
    }

    static func readFocus(pid: Int32) -> MomentFocus? {
        let reader = SystemMacPresenceDriver.AXReader(budget: 0.12)
        let app = AXUIElementCreateApplication(pid)
        let (windowError, windowValue) = reader.copy(app, kAXFocusedWindowAttribute)
        var title: String?
        if windowError == .success, let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID() {
            let (titleError, titleValue) = reader.copy(windowValue as! AXUIElement, kAXTitleAttribute)
            if titleError == .success { title = titleValue as? String }
        }
        let (focusError, focusValue) = reader.copy(app, kAXFocusedUIElementAttribute)
        switch focusError {
        case .noValue:
            return MomentFocus(windowTitle: title, selectedText: nil, secure: false)
        case .success:
            break
        default:
            return nil
        }
        guard let focusValue, CFGetTypeID(focusValue) == AXUIElementGetTypeID() else { return nil }
        let focused = focusValue as! AXUIElement
        let (roleError, roleValue) = reader.copy(focused, kAXRoleAttribute)
        guard roleError == .success, let role = roleValue as? String else { return nil }
        let (subroleError, subroleValue) = reader.copy(focused, kAXSubroleAttribute)
        let subrole: String
        switch subroleError {
        case .success: guard let value = subroleValue as? String else { return nil }; subrole = value
        case .noValue, .attributeUnsupported: subrole = ""
        default: return nil
        }
        let secure = ComputerControl.isSecure(ComputerElement(role: role, subrole: subrole))
        guard !secure else { return MomentFocus(windowTitle: nil, selectedText: nil, secure: true) }
        return MomentFocus(windowTitle: title, selectedText: selection(focused, reader: reader), secure: false)
    }

    static func selection(_ focused: AXUIElement, reader: SystemMacPresenceDriver.AXReader) -> String? {
        func range() -> MomentContext.TextRange? {
            let (error, value) = reader.copy(focused, kAXSelectedTextRangeAttribute)
            guard error == .success, let value, CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetType(value as! AXValue) == .cfRange else { return nil }
            var cf = CFRange()
            guard AXValueGetValue(value as! AXValue, .cfRange, &cf) else { return nil }
            return MomentContext.TextRange(location: cf.location, length: cf.length)
        }
        let before = range()
        let (textError, textValue) = reader.copy(focused, kAXSelectedTextAttribute)
        let raw = textError == .success ? textValue as? String : nil
        return MomentContext.validSelection(raw: raw, before: before, after: range())
    }

    public static func selectionDiagnosis() -> [String: Any] {
        guard let app = NSWorkspace.shared.frontmostApplication else { return ["error": "no front app"] }
        let reader = SystemMacPresenceDriver.AXReader(budget: 0.5)
        let (focusError, focusValue) = reader.copy(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute)
        guard focusError == .success, let focusValue, CFGetTypeID(focusValue) == AXUIElementGetTypeID() else {
            return ["focusedElementError": focusError.rawValue]
        }
        let focused = focusValue as! AXUIElement
        let (rangeError, rangeValue) = reader.copy(focused, kAXSelectedTextRangeAttribute)
        var cf = CFRange(location: -9, length: -9)
        if rangeError == .success, let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() { AXValueGetValue(rangeValue as! AXValue, .cfRange, &cf) }
        let (textError, textValue) = reader.copy(focused, kAXSelectedTextAttribute)
        let raw = textValue as? String
        let electron = FileManager.default.fileExists(atPath: (app.bundleURL?.path ?? "") + "/Contents/Frameworks/Electron Framework.framework")
        return ["role": (reader.copy(focused, kAXRoleAttribute).1 as? String) ?? "", "rangeError": rangeError.rawValue,
                "rangeLocation": cf.location, "rangeLength": cf.length, "textError": textError.rawValue,
                "rawSelectedUTF16": raw?.utf16.count ?? -1, "accepted": selection(focused, reader: reader) != nil, "electron": electron]
    }

    public func clipboard() async -> String? {
        let (tracked, changedAt) = lock.withLock { (lastChangeCount, lastChange) }
        guard MomentContext.clipboardRecent(lastChange: changedAt) else { return nil }
        let board = NSPasteboard.general
        guard board.accessBehavior == .alwaysAllow else { return nil }
        let before = board.changeCount
        let typesBefore = (board.types ?? []).map(\.rawValue)
        guard MomentContext.acceptClipboard(tracked: tracked, before: before, after: before, typesBefore: typesBefore, typesAfter: []) else { return nil }
        let text = board.string(forType: .string)
        let typesAfter = (board.types ?? []).map(\.rawValue)
        let after = board.changeCount
        guard MomentContext.acceptClipboard(tracked: tracked, before: before, after: after, typesBefore: typesBefore, typesAfter: typesAfter) else { return nil }
        return text
    }

    public func nextEvent(within: TimeInterval) async -> MomentEvent? {
        guard MacCalendar.hasFullAccess else { return nil }
        return await withCheckedContinuation { continuation in
            calendarQueue.async {
                let now = Date()
                let next = MacCalendar.events(from: now, to: now.addingTimeInterval(within))
                    .filter { !$0.isAllDay && $0.startDate >= now.addingTimeInterval(-60) }
                    .min { $0.startDate < $1.startDate }
                continuation.resume(returning: next.map { MomentEvent(title: $0.title ?? "(제목 없음)", start: $0.startDate) })
            }
        }
    }

    public func ambient(bundleID: String, pid: Int32) async -> AmbientRead? {
        guard let reading = await AmbientContextReader().read(bundleID: bundleID, pid: pid) else { return nil }
        return AmbientRead(answer: reading.answer, secondHand: reading.descriptor.forAppID != nil)
    }
}
#endif
