import Foundation
import DarvisCore

public struct FastMenuItem: Sendable, Equatable {
    public var id: Int
    public var path: [String]
    public var enabled: Bool
    public var menuIndex: Int
    public var title: String { path.last ?? "" }
    public init(id: Int, path: [String], enabled: Bool = true, menuIndex: Int = 1) {
        self.id = id; self.path = path; self.enabled = enabled; self.menuIndex = menuIndex
    }
}

public struct FastWindowState: Sendable, Equatable {
    public var frontmost: Bool
    public var windows: Set<Int>
    public var focusedTitle: String?
    public var content: Int?
    public init(frontmost: Bool, windows: Set<Int> = [], focusedTitle: String? = nil, content: Int? = nil) {
        self.frontmost = frontmost; self.windows = windows; self.focusedTitle = focusedTitle; self.content = content
    }

    public func changed(from before: FastWindowState) -> Bool {
        !windows.subtracting(before.windows).isEmpty || focusedTitle != before.focusedTitle
            || (content != nil && before.content != nil && content != before.content)
    }
}

public struct FastOpenedApp: Sendable, Equatable {
    public var pid: Int32
    public var bundleID: String
    public var wasRunning: Bool
    public init(pid: Int32, bundleID: String, wasRunning: Bool = true) { self.pid = pid; self.bundleID = bundleID; self.wasRunning = wasRunning }
}

public struct FastControl: Sendable, Equatable, Codable {
    public var id: Int
    public var role: String
    public var title: String
    public var description: String
    public var value: String
    public init(id: Int, role: String, title: String = "", description: String = "", value: String = "") {
        self.id = id; self.role = role; self.title = title; self.description = description; self.value = value
    }
    public var texts: [String] { [title, description, value].filter { !$0.isEmpty } }
    static let pressRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXRadioButton", "AXLink", "AXCell", "AXMenuBarItem"]
    var pressable: Bool { Self.pressRoles.contains(role) }
}

public enum ChatGPTWindowMode: String, Sendable, Codable {
    case chatGPT, codex, unknown

    public struct Reading: Sendable, Equatable {
        public var mode: ChatGPTWindowMode
        public var markers: [String]
    }

    public static func read(_ controls: [FastControl]) -> Reading {
        var codex: [String] = [], chat: [String] = []
        for control in controls {
            for text in control.texts {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let lowered = trimmed.lowercased()
                if lowered.contains("astra") || lowered.contains("codex ▾") || lowered.contains("codex▾") { codex.append("\(control.role): \(trimmed)") }
                else if control.pressable, lowered == "codex" || lowered.hasPrefix("codex ") { codex.append("\(control.role): \(trimmed)") }
                else if control.pressable, lowered == "chatgpt" || lowered.hasPrefix("chatgpt ") { chat.append("\(control.role): \(trimmed)") }
            }
        }
        if !codex.isEmpty { return .init(mode: .codex, markers: Array(codex.prefix(8))) }
        if !chat.isEmpty { return .init(mode: .chatGPT, markers: Array(chat.prefix(8))) }
        return .init(mode: .unknown, markers: [])
    }

}

public struct FastWindowText: Sendable {
    public var frame: CGRect
    public var lines: [ScreenTextLine]
    public var png: Data?
    public init(frame: CGRect, lines: [ScreenTextLine], png: Data? = nil) { self.frame = frame; self.lines = lines; self.png = png }
}

public enum ChatGPTScreen {
    public enum Mode: String, Sendable { case chatGPT, codex, unknown }
    public struct Reading: Sendable, Equatable {
        public var mode: Mode
        public var proven: Bool
        public var switcher: CGRect?
        public var markers: [String]
        public var blocked: String? = nil
        public var workTab = false
        public var chatToggle: CGRect? = nil
    }
    public static let corner = CGSize(width: 340, height: 120)
    public static let sidebar: CGFloat = 340

    public static func words(_ text: String) -> [String] {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .split(separator: " ").map(String.init)
    }

    public static func read(_ text: FastWindowText) -> Reading {
        let corner = CGRect(origin: text.frame.origin, size: corner)
        let top = CGRect(x: text.frame.minX + sidebar, y: text.frame.minY, width: max(0, text.frame.width - sidebar), height: 120)
        var codex: [String] = [], chat: [String] = [], switcher: CGRect?, label: Mode = .unknown
        var toggle: [String: CGRect] = [:], composer = false, workModel: String?
        for line in text.lines {
            let tokens = words(line.text)
            let joined = tokens.joined(separator: " ")
            if corner.intersects(line.rect), switcher == nil, tokens.count <= 3 {
                if tokens.contains("codex") { switcher = line.rect; label = .codex; codex.append("switcher: \(line.text)") }
                else if tokens.contains("chatgpt") { switcher = line.rect; label = .chatGPT; chat.append("switcher: \(line.text)") }
            }
            guard line.rect.minX >= text.frame.minX + sidebar else { continue }
            if top.intersects(line.rect), tokens.count == 1, ["chat", "work"].contains(tokens[0]) { toggle[tokens[0]] = line.rect }
            if joined.contains("chatgpt에게") { composer = true; chat.append("composer: \(line.text)") }
            if tokens.count <= 4, joined.contains("이 컴퓨터") || joined.contains("this computer") { codex.append("environment: \(line.text)") }
            if tokens.contains(where: { $0.hasPrefix("gpt") }), tokens.contains(where: { $0.hasPrefix("astr") || $0.hasPrefix("astia") }),
               tokens.count <= 8, workModel == nil {
                workModel = line.text
                codex.append("model: \(line.text)")
            }
        }
        if toggle.count == 2 { chat.append("toggle: Chat | Work") }
        let mode: Mode = label == .codex ? .codex : label == .chatGPT ? .chatGPT : (codex.isEmpty ? .unknown : .codex)
        let workTab = mode == .chatGPT && (workModel != nil || (toggle.count == 2 && !composer))
        let proven = mode == .chatGPT && !workTab && workModel == nil && codex.isEmpty && chat.count >= 2
        return .init(mode: mode, proven: proven, switcher: switcher, markers: mode == .codex || workTab ? codex + chat : chat,
                     blocked: dialog(text), workTab: workTab, chatToggle: toggle["chat"])
    }

    public static func dialog(_ text: FastWindowText) -> String? {
        text.lines.first { line in
            let lowered = line.text.lowercased()
            return ["종료할까요", "닫을까요", "삭제할까요", "저장할까요", "are you sure", "quit chatgpt", "do you want to quit"].contains { lowered.contains($0) }
        }?.text
    }

    public static func chatGPTEntry(_ text: FastWindowText, switcher: CGRect) -> CGRect? {
        let area = CGRect(x: switcher.minX - 60, y: switcher.maxY - 2, width: 420, height: 360)
        return text.lines.first { line in
            let tokens = words(line.text)
            return tokens.contains("chatgpt") && !tokens.contains("codex") && tokens.count <= 3
                && area.intersects(line.rect) && line.rect.minY > switcher.midY
        }?.rect
    }

    public static func newChatControl(_ text: FastWindowText) -> CGRect? {
        text.lines.first { line in
            let tokens = words(line.text)
            let joined = tokens.joined()
            return (joined.hasSuffix("새채팅") || joined.hasSuffix("newchat")) && tokens.count <= 4 && joined.count <= 10
                && line.rect.minX < text.frame.minX + sidebar && line.rect.minY < text.frame.minY + 260
        }?.rect
    }

    static let greetings: [[String]] = [["준비되면", "시작하세요"], ["오늘은", "무엇을", "해볼까요"]]

    public static func isBlankChat(_ text: FastWindowText) -> Bool {
        guard read(text).proven else { return false }
        let body = CGRect(x: text.frame.minX + sidebar, y: text.frame.minY,
                          width: max(0, text.frame.width - sidebar), height: text.frame.height)
        guard let greeting = text.lines.first(where: { line in
            greetings.contains(words(line.text))
                && abs(line.rect.midX - body.midX) < body.width * 0.2
                && line.rect.midY > body.minY + body.height * 0.2
                && line.rect.midY < body.minY + body.height * 0.6
        }) else { return false }
        return text.lines.contains { line in
            words(line.text) == ["chatgpt에게", "물어보세요"]
                && line.rect.minX >= body.minX
                && line.rect.minY > greeting.rect.maxY
                && line.rect.minY - greeting.rect.maxY < 100
                && line.rect.maxY < body.minY + body.height * 0.65
        }
    }
}

public final class FastIntentTrace: @unchecked Sendable {
    public static let shared = FastIntentTrace()
    public struct Step: Sendable {
        public let ms: Int
        public let step: String
        public let detail: String
        public let lines: [ScreenTextLine]
    }
    private let lock = NSLock()
    private var steps: [Step] = []
    private var started = Date()
    public func begin() { lock.withLock { steps = []; started = Date() } }
    public func add(_ step: String, _ detail: String = "", lines: [ScreenTextLine] = []) {
        lock.withLock { steps.append(.init(ms: Int(Date().timeIntervalSince(started) * 1000), step: step, detail: detail, lines: lines)) }
    }
    public func take() -> [Step] { lock.withLock { defer { steps = [] }; return steps } }
}

public struct FastIntentFailure: Error, Sendable { public let note: String; public init(_ note: String) { self.note = note } }

public protocol FastIntentDriver: AnyObject, Sendable {
    func accessibilityTrusted() -> Bool
    func open(_ app: FastIntentApp) async throws -> FastOpenedApp
    func menuItems(pid: Int32) async -> [FastMenuItem]
    func press(_ item: FastMenuItem, pid: Int32) async -> Bool
    func windowText(pid: Int32) async -> FastWindowText?
    func blockingDialog(pid: Int32) async -> String?
    func click(_ point: CGPoint, pid: Int32) async -> Bool
    func windowState(pid: Int32, content: Bool) async -> FastWindowState
    func runningPlayers() async -> [String]
    func mediaKey(_ command: MediaCommand) async throws
    func volume() async -> Double?
    func setVolume(_ value: Double) async -> Bool
    func isMuted() async -> Bool?
    func setMuted(_ muted: Bool) async -> Bool
}

public enum FastIntentOutcome: Sendable, Equatable {
    case done(String)
    case failed(String)
    case stopped
}
