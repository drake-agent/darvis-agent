#if os(macOS)
import Foundation
import CoreGraphics
import DarvisCore

package enum CallLiteAnswer {
    package enum Phase: String, Sendable, Hashable { case approval, answer }

    package struct Key: Hashable, Sendable {
        package let turn: UUID
        package let phase: Phase
        package init(turn: UUID, phase: Phase) { self.turn = turn; self.phase = phase }
    }

    package struct Table: Equatable, Sendable {
        package let header: [String]
        package let rows: [[String]]
    }

    package struct Content: Equatable, Sendable {
        package let turn: UUID
        package let judgment: String?
        package let table: Table?
        package let page: LivePage?
        package let approval: String?
        package let earlier: Int
        package init(turn: UUID, judgment: String?, table: Table?, page: LivePage?, approval: String?, earlier: Int) {
            self.turn = turn; self.judgment = judgment; self.table = table; self.page = page; self.approval = approval; self.earlier = earlier
        }
    }

    package static let maxRows = 5
    package static let maxColumns = 4
    package static let transcriptHold: TimeInterval = 10

    package static func judgment(_ text: String?) -> String? {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let chars = Array(trimmed)
        for (index, char) in chars.enumerated() {
            if char.isNewline { return String(chars[..<index]).trimmingCharacters(in: .whitespaces) }
            guard char == "." || char == "?" || char == "!" else { continue }
            let next = index + 1 < chars.count ? chars[index + 1] : nil
            if char == ".", index > 0, chars[index - 1].isNumber, next?.isNumber == true { continue }
            if next == nil || next!.isWhitespace { return String(chars[...index]) }
        }
        return trimmed
    }

    package static func earlierLabel(_ count: Int) -> String? { count > 0 ? "지난 답 \(count)" : nil }
    package static func chip(_ title: String) -> String { "▤ 페이지 · \(title)" }

    private static func turns(_ tasks: [TaskRecord], since: Date) -> [TaskRecord] {
        tasks.filter { $0.kind == .conversation && $0.createdAt >= since }.sorted { $0.createdAt < $1.createdAt }
    }

    package static func phase(_ task: TaskRecord) -> Phase? {
        if task.status == .awaitingApproval, task.pendingApproval != nil { return .approval }
        let result = task.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if task.status == .completed || task.status == .failed, !result.isEmpty { return .answer }
        return nil
    }

    package static func shownTurn(tasks: [TaskRecord], since: Date, sticky: UUID?) -> TaskRecord? {
        let mine = turns(tasks, since: since)
        if let waiting = mine.first(where: { phase($0) == .approval }) { return waiting }
        return mine.last { phase($0) == .answer || ($0.id == sticky && !$0.status.isTerminal) }
    }

    package static func key(_ task: TaskRecord) -> Key? { phase(task).map { Key(turn: task.id, phase: $0) } }

    package static func shownApproval(tasks: [TaskRecord], since: Date) -> ShownApproval? {
        guard let turn = turns(tasks, since: since).first(where: { phase($0) == .approval }) else { return nil }
        return ShownApproval(pendingOf: turn)
    }

    package static func page(for turn: TaskRecord, tasks: [TaskRecord], pages: [LivePage], since: Date) -> LivePage? {
        let mine = turns(tasks, since: since)
        func fits(_ record: TaskRecord, _ page: LivePage) -> Bool {
            record.createdAt <= page.created && page.created <= record.updatedAt.addingTimeInterval(CanvasGraph.pageSlack)
        }
        return pages
            .filter { page in page.created >= since && mine.last(where: { fits($0, page) })?.id == turn.id }
            .max { $0.created < $1.created }
    }

    package static func table(_ page: LivePage) -> Table? {
        for block in page.blocks {
            let found: (header: [String], rows: [[String]])?
            switch block.content {
            case .table(let header, let rows): found = (header, rows)
            case .markdown(let text): found = MarkdownTable.first(in: text)
            default: found = nil
            }
            guard let (header, rows) = found else { continue }
            let columns = max(header.count, rows.map(\.count).max() ?? 0)
            guard rows.count <= maxRows, columns <= maxColumns, columns > 0 else { return nil }
            return Table(header: header, rows: rows)
        }
        return nil
    }

    package static func content(tasks: [TaskRecord], pages: [LivePage], since: Date, sticky: UUID?) -> Content? {
        guard let turn = shownTurn(tasks: tasks, since: since, sticky: sticky) else { return nil }
        let result = turn.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let judgment = Self.judgment(result.isEmpty ? turn.progress : result)
        var approval: String?
        if phase(turn) == .approval, let request = turn.pendingApproval {
            approval = ChromeTabConsent.isRead(request) ? CallLiteTranscript.tabReadApproval : CallLiteTranscript.approval
        }
        let page = Self.page(for: turn, tasks: tasks, pages: pages, since: since)
        let earlier = turns(tasks, since: since).filter { $0.id != turn.id && phase($0) == .answer }.count
        return Content(turn: turn.id, judgment: judgment, table: page.flatMap(table), page: page, approval: approval, earlier: earlier)
    }

    package enum Part {
        package static let padding = DarvisSpace.regular.value
        package static let gap = DarvisSpace.compact.value
        package static let header: CGFloat = 22
        package static let line: CGFloat = 20
        package static let lineCharacters = 26
        package static let tableRow: CGFloat = 22
        package static let chip: CGFloat = 32
        package static let approval: CGFloat = 34
    }

    package static func height(_ content: Content?) -> CGFloat {
        guard let content else { return 0 }
        var parts: [CGFloat] = [Part.header]
        if let judgment = content.judgment {
            let lines = min(2, max(1, Int((Double(judgment.count) / Double(Part.lineCharacters)).rounded(.up))))
            parts.append(CGFloat(lines) * Part.line)
        }
        if let table = content.table { parts.append(CGFloat(table.rows.count + 1) * Part.tableRow) }
        else if content.page != nil { parts.append(Part.chip) }
        if content.approval != nil { parts.append(Part.approval) }
        let total = 2 * Part.padding + parts.reduce(0, +) + CGFloat(parts.count - 1) * Part.gap
        return min(CallPillMetrics.transcriptHeight, total.rounded(.up))
    }

    package struct Opener: Equatable, Sendable {
        private var seen: Set<Key> = []
        private var held: Set<Key> = []
        package init() {}

        package mutating func tick(key: Key?, card: CallLiteCard, transcriptClick: Date?, now: Date) -> Bool {
            guard let key else { return false }
            if card == .answer { seen.insert(key); seen.formUnion(held); held = []; return false }
            let holding = card == .settings
                || (card == .transcript && transcriptClick.map { now.timeIntervalSince($0) < CallLiteAnswer.transcriptHold } == true)
            if holding { held.insert(key); return false }
            seen.formUnion(held.subtracting([key])); held = []
            guard !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }

        package mutating func closed(key: Key?) { if let key { seen.insert(key) } }
    }
}
#endif
