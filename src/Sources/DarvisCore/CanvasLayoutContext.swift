import Foundation
import CoreGraphics

public struct CanvasLayoutContext: Equatable, Sendable {
    public struct Node: Equatable, Sendable {
        public var id: String
        public var kind: CanvasNodeKind
        public var title: String
        public var line: String?
        public var frame: CGRect
        public var changedAt: Date?

        public init(id: String, kind: CanvasNodeKind, title: String, line: String? = nil, frame: CGRect, changedAt: Date? = nil) {
            self.id = id; self.kind = kind; self.title = title; self.line = line; self.frame = frame; self.changedAt = changedAt
        }
    }

    public struct Pick: Equatable, Sendable {
        public var node: Node
        public var distance: CGFloat
    }

    public var marked: [Pick]
    public var near: [Pick]
    public var recent: [Pick]
    public var left: [Pick]

    public static let nearRadius: CGFloat = 240
    public static let nearCap = 3
    public static let recentRadius: CGFloat = 640
    public static let recentWindow: TimeInterval = 30 * 60
    public static let recentCap = 2
    public static let blockLimit = CanvasBoardBrief.blockLimit
    public static let heading = "캔버스 배치" // copy:prompt

    public static func scrub(_ text: String) -> String {
        let flags = text.replacingOccurrences(of: #"`(--[A-Za-z0-9_-]+)`"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: SecretText.commandFlagInCode, with: "$1 ", options: .regularExpression)
        return SecretText.scrub(SecretText.scrubCommand(flags))
    }

    public var sent: [Pick] { marked + near + recent }

    public static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = max(0, max(a.minX, b.minX) - min(a.maxX, b.maxX))
        let dy = max(0, max(a.minY, b.minY) - min(a.maxY, b.maxY))
        return (dx * dx + dy * dy).squareRoot()
    }

    public static func pick(marked ids: [String], nodes: [Node], now: Date) -> CanvasLayoutContext? {
        let content = nodes.filter { $0.kind != .work }
        var seen = Set<String>(), marked: [Node] = []
        for id in ids where !seen.contains(id) {
            seen.insert(id)
            if let node = content.first(where: { $0.id == id }) { marked.append(node) }
        }
        guard !marked.isEmpty else { return nil }
        var others: [Pick] = []
        for node in content where !seen.contains(node.id) {
            var gap = CGFloat.infinity
            for mark in marked { gap = min(gap, distance(mark.frame, node.frame)) }
            others.append(Pick(node: node, distance: gap))
        }
        others.sort { (a: Pick, b: Pick) -> Bool in a.distance != b.distance ? a.distance < b.distance : a.node.id < b.node.id }
        let near: [Pick] = Array(others.filter { (pick: Pick) -> Bool in pick.distance <= nearRadius }.prefix(nearCap))
        let nearIDs = Set(near.map { (pick: Pick) -> String in pick.node.id })
        var fresh: [Pick] = others.filter { (pick: Pick) -> Bool in
            guard !nearIDs.contains(pick.node.id), pick.distance <= recentRadius, let at = pick.node.changedAt else { return false }
            return now.timeIntervalSince(at) <= recentWindow && at <= now.addingTimeInterval(60)
        }
        fresh.sort { (a: Pick, b: Pick) -> Bool in (a.node.changedAt ?? .distantPast) > (b.node.changedAt ?? .distantPast) }
        let recent: [Pick] = Array(fresh.prefix(recentCap))
        let sentIDs = nearIDs.union(recent.map { (pick: Pick) -> String in pick.node.id })
        return CanvasLayoutContext(marked: marked.map { Pick(node: $0, distance: 0) }, near: near, recent: recent,
                                   left: others.filter { !sentIDs.contains($0.node.id) })
    }

    static func kindWord(_ kind: CanvasNodeKind) -> String {
        switch kind {
        case .turn: "말" // copy:prompt
        case .work: "작업판" // copy:prompt
        case .agent: "작업" // copy:prompt
        case .page: "페이지" // copy:prompt
        case .app: "앱" // copy:prompt
        case .box: "구조도 칸" // copy:prompt
        case .card: "카드" // copy:prompt
        }
    }

    static func entry(_ pick: Pick, now: Date, showsDistance: Bool, showsAge: Bool) -> String {
        let node = pick.node
        var text = "\(kindWord(node.kind)) · \(scrub(node.title.isEmpty ? node.id : node.title))"
        if let line = node.line?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty, line != node.title { text += " — " + scrub(line) }
        var tail: [String] = []
        if showsDistance { tail.append("\(Int(pick.distance.rounded()))pt") }
        if showsAge, let at = node.changedAt { tail.append(age(now.timeIntervalSince(at))) }
        return "- " + cut(text) + (tail.isEmpty ? "" : " (\(tail.joined(separator: ", ")))")
    }

    static func cut(_ text: String) -> String {
        scrub(CanvasBoardBrief.cut(text))
    }

    public static func age(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        return minutes < 1 ? "방금" : "\(minutes)분 전" // copy:prompt
    }

    public func block(now: Date, fitting bytes: Int = CanvasLayoutContext.blockLimit) -> String? {
        fitted(now: now, fitting: bytes)?.block
    }

    public func fitted(now: Date, fitting bytes: Int = CanvasLayoutContext.blockLimit) -> (block: String, context: CanvasLayoutContext)? {
        var near = self.near, recent = self.recent
        func text() -> String {
            var parts = [Self.heading + " (펜으로 찍은 노드 둘레, Alex가 놓은 자리 기준)"] // copy:prompt
            parts.append("찍은 것:\n" + marked.map { Self.entry($0, now: now, showsDistance: false, showsAge: false) }.joined(separator: "\n")) // copy:prompt
            if !near.isEmpty { parts.append("근처:\n" + near.map { Self.entry($0, now: now, showsDistance: true, showsAge: false) }.joined(separator: "\n")) } // copy:prompt
            if !recent.isEmpty { parts.append("최근 바뀜:\n" + recent.map { Self.entry($0, now: now, showsDistance: false, showsAge: true) }.joined(separator: "\n")) } // copy:prompt
            return SecretText.scrub(parts.joined(separator: "\n"))
        }
        var out = text()
        while out.utf8.count > min(bytes, Self.blockLimit) {
            if !recent.isEmpty { recent.removeLast() } else if !near.isEmpty { near.removeLast() } else { return nil }
            out = text()
        }
        guard !SecretText.refusesCodingSend(out, paths: []) else { return nil }
        let kept = Set((near + recent).map { (pick: Pick) -> String in pick.node.id })
        let dropped = (self.near + self.recent).filter { (pick: Pick) -> Bool in !kept.contains(pick.node.id) }
        var left = self.left + dropped
        left.sort { (a: Pick, b: Pick) -> Bool in a.distance != b.distance ? a.distance < b.distance : a.node.id < b.node.id }
        return (out, CanvasLayoutContext(marked: marked, near: near, recent: recent, left: left))
    }

    public static func trailing(_ text: String, block: String?) -> String {
        guard let block else { return text }
        return text + "\n\n" + block
    }

    public struct Panel: Equatable, Sendable {
        public struct Row: Equatable, Sendable, Identifiable {
            public var id: String { label }
            public var label: String
            public var items: String
            public var leftOut: Bool
        }
        public var rows: [Row]
        public var count: String
    }

    public func panel(now: Date, shown: Int = 3) -> Panel {
        func titles(_ picks: [Pick], age: Bool = false) -> String {
            let names = picks.prefix(shown).map { pick -> String in
                let name = Self.cut(Self.scrub(pick.node.title.isEmpty ? Self.kindWord(pick.node.kind) : pick.node.title))
                let short = name.count > 24 ? String(name.prefix(23)) + "…" : name
                guard age, let at = pick.node.changedAt else { return short }
                return "\(short) (\(Self.age(now.timeIntervalSince(at))))"
            }
            let more = picks.count > shown ? " 외 \(picks.count - shown)개" : ""
            return names.joined(separator: " · ") + more
        }
        var rows = [Panel.Row(label: "찍은 것", items: titles(marked), leftOut: false)]
        if !near.isEmpty { rows.append(Panel.Row(label: "근처", items: titles(near), leftOut: false)) }
        if !recent.isEmpty { rows.append(Panel.Row(label: "최근 바뀜", items: titles(recent, age: true), leftOut: false)) }
        if !left.isEmpty { rows.append(Panel.Row(label: "뺀 것", items: titles(left), leftOut: true)) }
        let total = marked.count + near.count + recent.count + left.count
        return Panel(rows: rows, count: "노드 \(total)개 중 \(sent.count)개 보냄")
    }
}
