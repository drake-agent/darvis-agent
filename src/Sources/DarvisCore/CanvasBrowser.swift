import Foundation
import CoreGraphics

public enum CanvasBrowserURL {
    public static func resolve(_ raw: String, searchWhenPlainText: Bool = true) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"),
                  let host = url.host, !host.isEmpty else { return nil }
            return url
        }
        if let colon = trimmed.firstIndex(of: ":"),
           !trimmed[..<colon].contains(where: { $0 == "/" || $0 == " " || $0 == "." }) {
            let prefix = String(trimmed[..<colon]).lowercased()
            if prefix != "localhost" { return nil }
        }
        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
            let isLocal = lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/")
                || lower.hasPrefix("127.0.0.1")
            if isLocal {
                return URL(string: "http://" + trimmed)
            }
            if looksLikeHost(trimmed) {
                return URL(string: "https://" + trimmed)
            }
        }
        guard searchWhenPlainText else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.google.com"
        components.path = "/search"
        components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    public static func resolveAgentURL(_ raw: String) -> URL? {
        resolve(raw, searchWhenPlainText: false)
    }

    public static func displayHost(of url: URL) -> String {
        let host = (url.host ?? url.absoluteString).lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func looksLikeHost(_ value: String) -> Bool {
        let head = String(value.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        guard !head.isEmpty, head.contains("."), !head.hasPrefix("."), !head.hasSuffix(".") else { return false }
        let parts = head.split(separator: ".")
        guard parts.count >= 2, let tld = parts.last, tld.count >= 2, tld.allSatisfy({ $0.isLetter || $0.isNumber || $0 == ":" }) else {
            return false
        }
        return true
    }
}

public struct CanvasBrowserElement: Codable, Equatable, Sendable, Identifiable {
    public var ref: String
    public var tag: String
    public var role: String
    public var label: String
    public var placeholder: String?
    public var value: String?
    public var href: String?
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var disabled: Bool
    public var isEditable: Bool
    public var isSensitive: Bool

    public var id: String { ref }

    public init(ref: String, tag: String, role: String = "", label: String, placeholder: String? = nil,
                value: String? = nil, href: String? = nil, x: Double = 0, y: Double = 0, width: Double = 0,
                height: Double = 0, disabled: Bool = false, isEditable: Bool = false, isSensitive: Bool = false) {
        self.ref = ref; self.tag = tag; self.role = role; self.label = label
        self.placeholder = placeholder; self.value = value; self.href = href
        self.x = x; self.y = y; self.width = width; self.height = height
        self.disabled = disabled; self.isEditable = isEditable; self.isSensitive = isSensitive
    }

    public var centerX: Double { x + width / 2 }
    public var centerY: Double { y + height / 2 }
}

public struct CanvasBrowserPageSnapshot: Codable, Equatable, Sendable {
    public var tileID: UUID
    public var url: String
    public var title: String
    public var text: String
    public var elements: [CanvasBrowserElement]
    public var linkCount: Int
    public var actionCount: Int
    public var hasSensitiveField: Bool
    public var atEnd: Bool
    public var scrollY: Double
    public var viewportWidth: Double
    public var viewportHeight: Double

    public init(tileID: UUID, url: String, title: String, text: String, elements: [CanvasBrowserElement] = [],
                linkCount: Int = 0, actionCount: Int = 0, hasSensitiveField: Bool = false,
                atEnd: Bool = false, scrollY: Double = 0, viewportWidth: Double = 1080, viewportHeight: Double = 720) {
        self.tileID = tileID; self.url = url; self.title = title; self.text = text
        self.elements = elements; self.linkCount = linkCount; self.actionCount = actionCount
        self.hasSensitiveField = hasSensitiveField; self.atEnd = atEnd; self.scrollY = scrollY
        self.viewportWidth = viewportWidth; self.viewportHeight = viewportHeight
    }

    public var countsSummary: String {
        "동작 \(actionCount) · 링크 \(linkCount)"
    }

    public func agentDescription(maxTextChars: Int = 4500, maxElements: Int = 70) -> String {
        var lines: [String] = [
            "tile_id: \(tileID.uuidString)",
            "title: \(title.isEmpty ? "(untitled)" : title)",
            "url: \(url)",
            "scroll_y: \(Int(scrollY)) at_end: \(atEnd) actions: \(actionCount) links: \(linkCount)"
        ]
        if hasSensitiveField {
            lines.append("warning: sensitive_login_or_password_field_visible")
        }
        let shownElements = Array(elements.prefix(maxElements))
        if !shownElements.isEmpty {
            lines.append("\nINTERACTIVE ELEMENTS:")
            for el in shownElements {
                var parts: [String] = ["[\(el.ref)]", el.role.isEmpty ? el.tag : "\(el.tag)/\(el.role)"]
                if !el.label.isEmpty { parts.append("\"\(el.label.prefix(90))\"") }
                if let placeholder = el.placeholder, !placeholder.isEmpty { parts.append("placeholder=\"\(placeholder.prefix(60))\"") }
                if let value = el.value, !value.isEmpty { parts.append("value=\"\(value.prefix(60))\"") }
                if el.isEditable { parts.append("(editable)") }
                if el.disabled { parts.append("(disabled)") }
                if let href = el.href, !href.isEmpty { parts.append("-> \(href.prefix(100))") }
                lines.append(parts.joined(separator: " "))
            }
        }
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanText.isEmpty {
            lines.append("\nVISIBLE TEXT:")
            lines.append(String(cleanText.prefix(maxTextChars)))
        }
        return lines.joined(separator: "\n")
    }
}

public struct CanvasBrowserCursorState: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case idle, moving, clicking, typing, scrolling, reading
    }
    public var normalizedX: Double
    public var normalizedY: Double
    public var kind: Kind
    public var label: String?
    public var pulseID: UUID

    public init(normalizedX: Double, normalizedY: Double, kind: Kind, label: String? = nil, pulseID: UUID = UUID()) {
        self.normalizedX = min(max(normalizedX, 0.02), 0.98)
        self.normalizedY = min(max(normalizedY, 0.02), 0.98)
        self.kind = kind
        self.label = label
        self.pulseID = pulseID
    }
}

public struct CanvasBrowserTile: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var url: URL
    public var title: String
    public var host: String
    public var isLoading: Bool
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var origin: CGPoint
    public var size: CGSize
    public var parentNoteID: UUID?
    public var parentTileID: UUID?
    public var isActiveByAgent: Bool
    public var needsLogin: Bool
    public var cursor: CanvasBrowserCursorState?
    public var lastSummary: String?

    public static let defaultSize = CGSize(width: 720, height: 460)
    public static let minSize = CGSize(width: 420, height: 300)
    public static let maxSize = CGSize(width: 1360, height: 920)

    public init(id: UUID = UUID(), url: URL, title: String = "", isLoading: Bool = true,
                canGoBack: Bool = false, canGoForward: Bool = false,
                origin: CGPoint = .zero, size: CGSize = CanvasBrowserTile.defaultSize,
                parentNoteID: UUID? = nil, parentTileID: UUID? = nil,
                isActiveByAgent: Bool = false, needsLogin: Bool = false,
                cursor: CanvasBrowserCursorState? = nil, lastSummary: String? = nil) {
        self.id = id
        self.url = url
        self.title = title.isEmpty ? CanvasBrowserURL.displayHost(of: url) : title
        self.host = CanvasBrowserURL.displayHost(of: url)
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.origin = origin
        self.size = size
        self.parentNoteID = parentNoteID
        self.parentTileID = parentTileID
        self.isActiveByAgent = isActiveByAgent
        self.needsLogin = needsLogin
        self.cursor = cursor
        self.lastSummary = lastSummary
    }

    public var nodeID: String { "browser-tile-\(id.uuidString)" }
    public var frame: CGRect { CGRect(origin: origin, size: size) }
}

public struct CanvasBrowserNote: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var prompt: String
    public var createdAt: Date
    public var origin: CGPoint

    public static let size = CGSize(width: 248, height: 152)

    public init(id: UUID = UUID(), prompt: String, createdAt: Date = Date(), origin: CGPoint = .zero) {
        self.id = id
        self.prompt = prompt
        self.createdAt = createdAt
        self.origin = origin
    }

    public var nodeID: String { "browser-note-\(id.uuidString)" }
    public var frame: CGRect { CGRect(origin: origin, size: Self.size) }
}

public enum CanvasBrowserActivityEntry: Identifiable, Equatable, Sendable {
    public enum StepStatus: String, Equatable, Sendable {
        case running, done, failed
    }

    case narration(id: UUID, text: String, at: Date)
    case step(id: UUID, icon: String, title: String, detail: String?, status: StepStatus, tileID: UUID?, at: Date)

    public var id: UUID {
        switch self {
        case .narration(let id, _, _), .step(let id, _, _, _, _, _, _): return id
        }
    }

    public var at: Date {
        switch self {
        case .narration(_, _, let at), .step(_, _, _, _, _, _, let at): return at
        }
    }
}

public enum CanvasBrowserRunState: Equatable, Sendable {
    case idle
    case running(headline: String, startedAt: Date)
    case waitingForLogin(tileID: UUID, host: String, startedAt: Date)
    case completed(headline: String, elapsed: TimeInterval)
    case failed(message: String, elapsed: TimeInterval)
    case cancelled(elapsed: TimeInterval)

    public var isActive: Bool {
        switch self {
        case .running, .waitingForLogin: return true
        default: return false
        }
    }

    public var headline: String {
        switch self {
        case .idle: return ""
        case .running(let headline, _): return headline
        case .waitingForLogin(_, let host, _): return "\(host) 로그인 필요"
        case .completed(let headline, _): return headline
        case .failed(let message, _): return message
        case .cancelled: return "멈춤"
        }
    }

    public var startedAt: Date? {
        switch self {
        case .running(_, let at), .waitingForLogin(_, _, let at): return at
        default: return nil
        }
    }

    public func elapsedSeconds(now: Date) -> Int {
        switch self {
        case .idle: return 0
        case .running(_, let at), .waitingForLogin(_, _, let at):
            return max(0, Int(now.timeIntervalSince(at).rounded(.down)))
        case .completed(_, let elapsed), .failed(_, let elapsed), .cancelled(let elapsed):
            return max(0, Int(elapsed.rounded(.down)))
        }
    }
}

public struct CanvasBrowserEdge: Hashable, Sendable {
    public var fromNodeID: String
    public var toNodeID: String
    public init(from fromNodeID: String, to toNodeID: String) {
        self.fromNodeID = fromNodeID
        self.toNodeID = toNodeID
    }
}

public enum CanvasBrowserLayout {
    public static let defaultOrigin = CGPoint(x: 64, y: 96)
    public static let columnGap: CGFloat = 56
    public static let rowGap: CGFloat = 72
    public static let tileFooterHeight: CGFloat = 34

    public static func nextNoteOrigin(existingNotes: [CanvasBrowserNote], existingTiles: [CanvasBrowserTile],
                                      existingCanvasMaxY: CGFloat = 0) -> CGPoint {
        let occupiedMaxY = max(
            existingCanvasMaxY,
            max(
                existingNotes.map { $0.frame.maxY }.max() ?? 0,
                existingTiles.map { $0.frame.maxY + tileFooterHeight }.max() ?? 0
            )
        )
        if occupiedMaxY <= 1 {
            return defaultOrigin
        }
        return CGPoint(x: defaultOrigin.x, y: occupiedMaxY + rowGap * 1.5)
    }

    public static func nextTileOrigin(forNote note: CanvasBrowserNote?, existingTiles: [CanvasBrowserTile],
                                      size: CGSize = CanvasBrowserTile.defaultSize,
                                      existingCanvasMaxY: CGFloat = 0) -> CGPoint {
        let baseX: CGFloat
        let baseY: CGFloat
        if let note {
            baseX = note.frame.maxX + columnGap
            baseY = note.origin.y
        } else {
            baseX = defaultOrigin.x
            baseY = existingCanvasMaxY > 1 ? existingCanvasMaxY + rowGap * 1.5 : defaultOrigin.y
        }
        let stepX = size.width + columnGap
        let stepY = size.height + tileFooterHeight + rowGap
        let occupied = existingTiles.map { $0.frame.insetBy(dx: -12, dy: -12) }

        for index in 0..<40 {
            let col = index / 2
            let row = index % 2
            let candidate = CGPoint(x: baseX + CGFloat(col) * stepX, y: baseY + CGFloat(row) * stepY)
            let rect = CGRect(origin: candidate, size: size)
            if !occupied.contains(where: { $0.intersects(rect) }) {
                return candidate
            }
        }
        return CGPoint(x: baseX + CGFloat(existingTiles.count) * stepX, y: baseY)
    }

    public static func edges(notes: [CanvasBrowserNote], tiles: [CanvasBrowserTile]) -> [CanvasBrowserEdge] {
        let noteIDs = Set(notes.map(\.id))
        let tileIDs = Set(tiles.map(\.id))
        var result: [CanvasBrowserEdge] = []
        for tile in tiles {
            if let parentTile = tile.parentTileID, tileIDs.contains(parentTile) {
                result.append(CanvasBrowserEdge(from: "browser-tile-\(parentTile.uuidString)", to: tile.nodeID))
            } else if let noteID = tile.parentNoteID, noteIDs.contains(noteID) {
                result.append(CanvasBrowserEdge(from: "browser-note-\(noteID.uuidString)", to: tile.nodeID))
            }
        }
        return result
    }
}

public enum CanvasBrowserDriverError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case tileNotFound
    case elementNotFound(String)
    case loginCancelled
    case actionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "웹 주소 형식 오류"
        case .tileNotFound: return "브라우저 타일 없음"
        case .elementNotFound(let ref): return "요소 없음 · \(ref)"
        case .loginCancelled: return "로그인 취소됨"
        case .actionFailed(let message): return message
        }
    }
}

public protocol CanvasBrowserDriver: Sendable {
    func openPage(url: URL, reason: String) async throws -> CanvasBrowserPageSnapshot
    func readPage(tileID: UUID?) async throws -> CanvasBrowserPageSnapshot
    func click(tileID: UUID?, ref: String, reason: String) async throws -> CanvasBrowserPageSnapshot
    func typeText(tileID: UUID?, ref: String, text: String, submit: Bool, reason: String) async throws -> CanvasBrowserPageSnapshot
    func pressKey(tileID: UUID?, key: String, reason: String) async throws -> CanvasBrowserPageSnapshot
    func scrollPage(tileID: UUID?, direction: String, amount: Int) async throws -> CanvasBrowserPageSnapshot
    func switchPage(tileID: UUID) async throws -> CanvasBrowserPageSnapshot
    func closePage(tileID: UUID) async throws
    func listPages() async -> [(id: UUID, title: String, url: String)]
    func recordNarration(_ text: String) async
    func setHeadline(_ text: String) async
    func beginStep(icon: String, title: String, detail: String?, tileID: UUID?) async -> UUID
    func finishStep(_ id: UUID, title: String?, detail: String?, failed: Bool) async
    func waitForLogin(tileID: UUID, host: String) async throws -> CanvasBrowserPageSnapshot
}
