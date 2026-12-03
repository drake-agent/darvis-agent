import Foundation
import DarvisCore

package enum AnswerStrip {
    package static let storageKey = "darvis.notch.answerStrip"
    package static let setting = Setting(storageKey, default: true)
    package static let duration: Duration = .seconds(4)
    package static let maxCharacters = 44
    package static let freshness: TimeInterval = 15

    package static let wingTextLimit: CGFloat = 150
    package static let failedMark = "⚠︎"

    package enum Wing: Equatable, Sendable {
        case text(String, failed: Bool)
        case clipped(String, failed: Bool)
    }

    package static func wing(for text: String, measuredWidth: CGFloat, failed: Bool = false) -> Wing {
        measuredWidth <= wingTextLimit ? .text(text, failed: failed) : .clipped(text, failed: failed)
    }

    package struct Line: Equatable, Sendable {
        package let taskID: UUID
        package let text: String
        package let failed: Bool
        package init(taskID: UUID, text: String, failed: Bool = false) {
            self.taskID = taskID
            self.text = text
            self.failed = failed
        }
    }

    package static func latest(in tasks: [TaskRecord], shown: Set<UUID>, now: Date = Date()) -> Line? {
        guard let record = tasks.filter({
                  ($0.status == .completed || $0.status == .failed) && !shown.contains($0.id)
                      && now.timeIntervalSince($0.updatedAt) <= freshness && line(for: $0) != nil })
                .max(by: { $0.updatedAt < $1.updatedAt }),
              let text = line(for: record) else { return nil }
        return Line(taskID: record.id, text: text, failed: record.status == .failed)
    }

    package static func line(for record: TaskRecord) -> String? {
        guard record.reviewOf == nil else { return nil }
        let agentWork = record.kind.isCodingAgent && record.agentConversation != true
        switch record.status {
        case .completed:
            if let result = record.result, RoutineQuiet.parse(result) != nil { return nil }
            let summary = record.codexSummary?.state == .ready ? record.codexSummary?.text : nil
            let source = [summary, record.research?.summary, record.result]
                .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let body = firstSentence(source ?? "")
            if agentWork { return body.isEmpty ? "\(record.kind.agentTitle) \(StatusWord.done)" : "\(record.kind.agentTitle) \(StatusWord.done) · \(body)" }
            return body.isEmpty ? nil : body
        case .failed:
            let reason = firstSentence(record.error ?? "")
            return reason.isEmpty ? "작업 \(StatusWord.failed)" : "\(StatusWord.failed) · \(reason)"
        default:
            return nil
        }
    }

    package static func firstSentence(_ source: String) -> String {
        let characters = Array(SpokenReply.plainText(displayPlain(source)))
        var end = characters.count
        for index in characters.indices {
            let character = characters[index]
            if character == "\n" { end = index; break }
            if ".!?。！？".contains(character), index + 1 == characters.count || characters[index + 1].isWhitespace {
                end = index + 1; break
            }
        }
        let sentence = String(characters[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard sentence.count > maxCharacters else { return sentence }
        return String(sentence.prefix(maxCharacters - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    package static func displayPlain(_ source: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: "https?://\\S+") else { return source }
        let ns = source as NSString
        let matches = expression.matches(in: source, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return source }
        var result = ""
        var cursor = 0
        for match in matches {
            let start = match.range.location
            let end = start + match.range.length
            if start >= 2, ns.substring(with: NSRange(location: start - 2, length: 2)) == "](" {
                result += ns.substring(with: NSRange(location: cursor, length: end - cursor))
                cursor = end
                continue
            }
            result += ns.substring(with: NSRange(location: cursor, length: start - cursor))
            result += hostLabel(ns.substring(with: match.range))
            cursor = end
        }
        result += ns.substring(from: cursor)
        return result
    }

    package static func hostLabel(_ raw: String) -> String {
        var body = raw
        var tail = ""
        while let last = body.last, ".,);]".contains(last) {
            tail.insert(last, at: tail.startIndex)
            body.removeLast()
        }
        let host = URL(string: body)?.host
        let label = (host?.isEmpty == false ? host : nil) ?? "링크"
        return label + tail
    }

    package static func isolated(_ text: String) -> String { "\u{2068}" + text + "\u{2069}" }
}
