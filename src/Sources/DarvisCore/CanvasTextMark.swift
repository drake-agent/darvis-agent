import Foundation
import CoreGraphics

public enum CanvasTextGesture: String, Sendable, Equatable, CaseIterable {
    case strike, bracket, loop

    public var word: String {
        switch self {
        case .strike: "빼기"
        case .bracket: "다시 쓰기"
        case .loop: "질문"
        }
    }

    public static func classify(_ points: [CGPoint]) -> CanvasTextGesture? {
        guard let box = CanvasMark.box(points), let first = points.first, let last = points.last,
              max(box.width, box.height) >= minimumSize else { return nil }
        let size = max(box.width, box.height)
        if min(box.width, box.height) >= size * 0.15, hypot(last.x - first.x, last.y - first.y) <= size * 0.35 { return .loop }
        if box.height >= box.width * 2 { return .bracket }
        return .strike
    }

    public static let minimumSize: CGFloat = 12
}

public struct CanvasTextUnit: Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var frame: CGRect

    public init(id: String, text: String, frame: CGRect) { self.id = id; self.text = text; self.frame = frame }

    public static func lines(_ page: LivePage) -> [(id: String, text: String)] {
        page.blocks.flatMap { block -> [(id: String, text: String)] in
            switch block.content {
            case .markdown(let text): return markdownLines(text).map { ("\(block.key)#\($0.index)", $0.text) }
            case .checklist(let items): return [("\(block.key)#0", items.map(\.text).joined(separator: "\n"))]
            case .table(let header, let rows): return [("\(block.key)#0", ([header] + rows).map { $0.joined(separator: " | ") }.joined(separator: "\n"))]
            case .status(let label, let value): return [("\(block.key)#0", "\(label): \(value)")]
            }
        }
    }

    public static func markdownLines(_ text: String) -> [(index: Int, text: String)] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).enumerated()
            .compactMap { $0.element.trimmingCharacters(in: .whitespaces).isEmpty ? nil : ($0.offset, $0.element) }
    }

    public static func lines(steps: [String], result: String?) -> [(id: String, text: String)] {
        let stepLines = steps.enumerated().map { ("step#\($0.offset)", $0.element) }
        let resultLines = markdownLines(result ?? "").map { ("result#\($0.index)", $0.text) }
        return stepLines + resultLines
    }
}

public enum CanvasTextMark {
    public static let sendWords = "표시한 대로 고쳐 주세요" // copy:prompt
    public static let quoteLimit = 80

    public static func lines(_ gesture: CanvasTextGesture, box: CGRect, units: [CanvasTextUnit]) -> [CanvasTextUnit] {
        let picked = units.filter { unit in
            let frame = unit.frame
            let overlapY = min(box.maxY, frame.maxY) - max(box.minY, frame.minY)
            switch gesture {
            case .bracket:
                return frame.midY >= box.minY && frame.midY <= box.maxY
            case .strike:
                let overlapX = min(box.maxX, frame.maxX) - max(box.minX, frame.minX)
                guard overlapX > 0, overlapY >= 0 else { return false }
                if box.height <= frame.height { return box.midY >= frame.minY + frame.height * 0.2 && box.midY <= frame.maxY - frame.height * 0.2 }
                return overlapY >= frame.height * 0.5
            case .loop:
                let inter = box.intersection(frame)
                guard !inter.isNull, !inter.isEmpty else { return false }
                let smaller = min(box.width * box.height, frame.width * frame.height)
                return smaller > 0 && inter.width * inter.height >= smaller * 0.3
            }
        }
        return picked.sorted { $0.frame.minY < $1.frame.minY }
    }

    public static func note(_ gesture: CanvasTextGesture, lines: [CanvasTextUnit]) -> String {
        guard !lines.isEmpty else { return gesture.word }
        let quotes = lines.map { line -> String in
            let flat = line.text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return "“" + (flat.count > quoteLimit ? String(flat.prefix(quoteLimit)) + "…" : flat) + "”"
        }
        return "\(gesture.word) · " + quotes.joined(separator: " · ") // copy:prompt
    }
}
