import Foundation
import UniformTypeIdentifiers
import DarvisCore

public struct UIElementInfo: Sendable, Equatable {
    public let role: String
    public let title: String
    public let enabled: Bool
    public let id: Int
    public let texts: [String]
    public let axIdentifier: String?
    public init(role: String, title: String, enabled: Bool = true, id: Int = 0, texts: [String] = [], axIdentifier: String? = nil) {
        self.role = role; self.title = title; self.enabled = enabled; self.id = id; self.texts = texts; self.axIdentifier = axIdentifier
    }

    public var allTexts: [String] { [title] + texts }
}

open class WalkHandle: @unchecked Sendable {
    public init() {}
    open func sameWindow(as other: WalkHandle) -> Bool { self === other }
}

public struct AppWindowElements: Sendable, Equatable {
    public let app: MomentApp
    public let elements: [UIElementInfo]
    public let token: UUID
    public let fromFront: Bool
    public let handle: WalkHandle?
    public let windowID: String?
    public let windowTexts: [String]?
    public init(app: MomentApp, elements: [UIElementInfo], token: UUID = UUID(), fromFront: Bool = false, handle: WalkHandle? = nil,
                windowID: String? = nil, windowTexts: [String]? = []) {
        self.app = app; self.elements = elements; self.token = token; self.fromFront = fromFront; self.handle = handle
        self.windowID = windowID; self.windowTexts = windowTexts
    }
    public func isSameWindow(as other: AppWindowElements) -> Bool {
        guard app == other.app else { return false }
        if let h1 = handle, let h2 = other.handle { return h1.sameWindow(as: h2) }
        if handle != nil || other.handle != nil { return false }
        if let w1 = windowID, let w2 = other.windowID { return w1 == w2 }
        return windowID == nil && other.windowID == nil
    }
    public static func == (a: Self, b: Self) -> Bool {
        a.app == b.app && a.elements == b.elements && a.token == b.token && a.fromFront == b.fromFront && a.handle === b.handle
            && a.windowID == b.windowID && a.windowTexts == b.windowTexts
    }
}

public struct ElementTarget: Sendable, Equatable {
    public let token: UUID
    public let app: MomentApp
    public let element: UIElementInfo
    public let requireFront: Bool
    public let handle: WalkHandle?
    public init(token: UUID, app: MomentApp, element: UIElementInfo, requireFront: Bool, handle: WalkHandle? = nil) {
        self.token = token; self.app = app; self.element = element; self.requireFront = requireFront; self.handle = handle
    }
    public static func == (a: Self, b: Self) -> Bool {
        a.token == b.token && a.app == b.app && a.element == b.element && a.requireFront == b.requireFront && a.handle === b.handle
    }
}

public enum PressResult: Sendable, Equatable { case pressed, changed, stopped, failed }

public struct CalendarEventInfo: Sendable, Equatable {
    public let title: String
    public let start: Date
    public let end: Date
    public let allDay: Bool
    public let calendar: String
    public let location: String?
    public init(title: String, start: Date, end: Date, allDay: Bool = false, calendar: String = "", location: String? = nil) {
        self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.calendar = calendar; self.location = location
    }
}

public enum MediaAction: Sendable, Equatable {
    case play, pause, next, previous, volumeUp, volumeDown, mute, setVolume(Int)
    public static let names = ["play", "pause", "next", "previous", "volume_up", "volume_down", "mute", "set_volume"]
}

public enum FileKind: String, CaseIterable, Sendable {
    case document, pdf, image, folder, presentation, spreadsheet, audio, video, text
}

public struct FileHit: Sendable, Equatable {
    public let path: String
    public let isDirectory: Bool
    public let isExecutable: Bool
    public let modified: Date?
    public let isHidden: Bool
    public init(path: String, isDirectory: Bool = false, isExecutable: Bool = false, modified: Date? = nil, isHidden: Bool = false) {
        self.path = path; self.isDirectory = isDirectory; self.isExecutable = isExecutable; self.modified = modified; self.isHidden = isHidden
    }
}

public protocol MacPresenceDriver: Sendable {
    var homeDirectory: String { get }
    func accessibilityTrusted() async -> Bool
    func windowElements(app: String?, limit: Int) async -> AppWindowElements?
    func windowElements(app: String?, limit: Int, deadline: Deadline?) async -> AppWindowElements?
    func press(_ target: ElementTarget, allowed: @escaping @Sendable () -> Bool) async -> PressResult
    func setValue(_ target: ElementTarget, text: String, allowed: @escaping @Sendable () -> Bool) async -> SetValueResult
    func calendarAccess() async -> Bool
    func events(from: Date, to: Date) async throws -> [CalendarEventInfo]
    func createEvent(title: String, start: Date, end: Date, notes: String?) async throws -> String
    func media(_ action: MediaAction) async throws -> String
    func spotlight(_ query: String, limit: Int) async throws -> [FileHit]
    func fileInfo(_ path: String) async -> FileHit?
    func open(_ path: String) async throws
}

extension MacPresenceDriver {
    public func setValue(_ target: ElementTarget, text: String, allowed: @escaping @Sendable () -> Bool) async -> SetValueResult { .failed }
    public func windowElements(app: String?, limit: Int, deadline: Deadline?) async -> AppWindowElements? {
        if let deadline, deadline.expired { return nil }
        return await windowElements(app: app, limit: limit)
    }
}

public enum MacPresence {
    public static let listLimit = 60
    public static let missingLimit = 15
    public static let fileLimit = 20
    public static let eventLimit = 40
    static let pressRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXRadioButton", "AXLink", "AXCell",
                                          "AXMenuBarItem", "AXCheckBox", "AXTab", "AXDisclosureTriangle", "AXSegment"]
    static let fieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"]
    public static func isListed(_ role: String) -> Bool { pressRoles.contains(role) || fieldRoles.contains(role) }
    public static func isPressable(_ role: String) -> Bool { pressRoles.contains(role) }

    public static func axRole(_ role: String) -> String {
        let trimmed = role.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("AX") { return trimmed }
        let map = ["button": "AXButton", "link": "AXLink", "menuitem": "AXMenuItem", "menu_item": "AXMenuItem", "menubutton": "AXMenuButton",
                   "popupbutton": "AXPopUpButton", "popup": "AXPopUpButton", "checkbox": "AXCheckBox", "radiobutton": "AXRadioButton",
                   "radio": "AXRadioButton", "tab": "AXTab", "cell": "AXCell", "segment": "AXSegment",
                   "textfield": "AXTextField", "text_field": "AXTextField", "textarea": "AXTextArea", "text_area": "AXTextArea",
                   "searchfield": "AXSearchField", "search_field": "AXSearchField", "combobox": "AXComboBox", "combo_box": "AXComboBox",
                   "securetextfield": "AXSecureTextField", "secure_text_field": "AXSecureTextField"]
        return map[trimmed.lowercased().replacingOccurrences(of: " ", with: "")] ?? "AX" + trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    public static func match(_ elements: [UIElementInfo], role: String?, title: String) -> UIElementInfo? {
        let wanted = title.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return nil }
        let roleWanted = role.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : axRole($0) }
        let candidates = elements.filter { isPressable($0.role) && (roleWanted == nil || $0.role == roleWanted) }
        let exact = candidates.filter { $0.title.lowercased() == wanted }
        let partial = candidates.filter { $0.title.lowercased().contains(wanted) }
        for group in [exact, partial] {
            if let enabled = group.first(where: \.enabled) { return enabled }
            if let first = group.first { return first }
        }
        return nil
    }

    public static func chooseAction(_ names: [String]) -> String? {
        if names.contains("AXPress") { return "AXPress" }
        if names.contains("AXShowMenu") { return "AXShowMenu" }
        return nil
    }

    public static func identityHolds(_ target: ElementTarget, runningBundleID: String?, runningName: String, terminated: Bool, frontPID: Int32?,
                                     hidden: Bool = false) -> Bool {
        guard let pid = target.app.pid, !terminated, !hidden, let bundle = runningBundleID, bundle == target.app.bundleID,
              !MomentContext.isBlocked(MomentApp(name: runningName, bundleID: bundle, pid: pid)) else { return false }
        return !target.requireFront || frontPID == pid
    }

    public static func needsApproval(_ element: UIElementInfo) -> Bool {
        if element.title == SecretText.Strict.hiddenLine { return true }
        let text = element.allTexts.joined(separator: " ").lowercased()
        return element.title.trimmingCharacters(in: .whitespaces).isEmpty || ComputerControl.sendWords.contains { text.contains($0) }
    }

    public static func pressableTitles(_ elements: [UIElementInfo]) -> [String] {
        var seen = Set<String>()
        return elements.filter { isPressable($0.role) && $0.enabled && !$0.title.isEmpty }
            .map(safeElementTitle)
            .filter { seen.insert($0).inserted }.prefix(missingLimit).map { $0 }
    }

    public static func describe(_ elements: [UIElementInfo]) -> String {
        elements.prefix(listLimit).map(describeOne).joined(separator: "\n")
    }

    public static func isAllowedPath(_ path: String, home: String) -> Bool {
        let standard = (path as NSString).standardizingPath
        let homePath = (home as NSString).standardizingPath
        guard standard.hasPrefix(homePath + "/") else { return false }
        let relative = standard.dropFirst(homePath.count + 1).split(separator: "/")
        guard let first = relative.first, first != "Library" else { return false }
        return !relative.contains { $0.hasPrefix(".") }
    }

    public static func runsCode(_ hit: FileHit) -> Bool {
        let ext = (hit.path as NSString).pathExtension.lowercased()
        let blocked: Set<String> = ["app", "command", "sh", "zsh", "bash", "tool", "workflow", "terminal", "pkg", "mpkg", "scpt", "scptd",
                                    "applescript", "action", "prefpane", "jar", "py", "rb", "pl", "js", "dmg", "shortcut", "webloc", "inetloc", "fileloc"]
        if blocked.contains(ext) { return true }
        if let type = UTType(filenameExtension: ext),
           [UTType.application, .applicationBundle, .executable, .script, .shellScript, .unixExecutable].contains(where: { type.conforms(to: $0) }) {
            return true
        }
        return !hit.isDirectory && hit.isExecutable
    }

    public static func matches(_ hit: FileHit, kind: FileKind?) -> Bool {
        guard let kind else { return true }
        if kind == .folder { return hit.isDirectory }
        guard !hit.isDirectory, let type = UTType(filenameExtension: (hit.path as NSString).pathExtension) else { return false }
        switch kind {
        case .pdf: return type.conforms(to: .pdf)
        case .image: return type.conforms(to: .image)
        case .presentation: return type.conforms(to: .presentation)
        case .spreadsheet: return type.conforms(to: .spreadsheet)
        case .audio: return type.conforms(to: .audio)
        case .video: return type.conforms(to: .movie)
        case .text: return type.conforms(to: .text)
        case .document: return [UTType.pdf, .presentation, .spreadsheet, .text, .rtf, .rtfd].contains { type.conforms(to: $0) }
                || ["doc", "docx", "pages", "hwp", "hwpx", "key", "numbers", "md"].contains(type.preferredFilenameExtension ?? "")
        case .folder: return hit.isDirectory
        }
    }

    public static func filterFiles(_ hits: [FileHit], kind: FileKind?, home: String) -> [FileHit] {
        let kept = hits.filter { !$0.isHidden && isAllowedPath($0.path, home: home) && matches($0, kind: kind) }
        return Array(kept.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }.prefix(fileLimit))
    }

    public static func parseDate(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let value = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: value) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    public static func eventLine(_ event: CalendarEventInfo) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd (EEE) HH:mm"
        let end = DateFormatter()
        end.locale = Locale(identifier: "en_US_POSIX")
        end.dateFormat = Calendar.current.isDate(event.start, inSameDayAs: event.end) ? "HH:mm" : "yyyy-MM-dd HH:mm"
        let time = event.allDay ? String(formatter.string(from: event.start).prefix(16)) + " 종일" : formatter.string(from: event.start) + "–" + end.string(from: event.end)
        return "\(time) · \(event.title)\(event.calendar.isEmpty ? "" : " (\(event.calendar))")"
    }

    public static func calendarGate(line: String, notes: String?) -> (command: String, label: String) {
        let note = notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !note.isEmpty else { return ("캘린더에 일정 추가: \(line)", line) }
        let shown = note.count > 80 ? String(note.prefix(80)) + "…" : note
        return ("캘린더에 일정 추가: \(line) · 메모: \(shown)", "\(line) · 메모:\(noteDigest(note))")
    }

    static func noteDigest(_ note: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in note.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }
}
