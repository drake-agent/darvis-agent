import Foundation

public enum RedlineCall {
    public static let columnLines = 4
    public static let wordsLimit = 40
    public static let grace: TimeInterval = 0.3

    public static func needsEyes(_ face: CallVisibleFace) -> Bool {
        switch face {
        case .picker: return true
        case .routing(let card): return card.phase == .held
        case .none, .status, .sent, .closed: return false
        }
    }

    public static func withPictures(_ text: String, marks: [RedlineMark], english: Bool) -> String {
        guard !marks.isEmpty else { return text }
        let heading = english ? "Pictures (Darvis redline):" : "사진 (Darvis 리드라인):"
        let lines = marks.sorted { $0.number < $1.number }.map { "\(Redline.marker($0.number, english: english)) \($0.path)" }
        return text + "\n\n" + heading + "\n" + lines.joined(separator: "\n")
    }

    public static func numbers(_ marks: [RedlineMark]) -> String {
        "사진 " + marks.map(\.number).sorted().map(String.init).joined(separator: ", ")
    }
}

public struct RedlineCallQueue: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var mark: RedlineMark
        public var at: Date
    }

    public private(set) var entries: [Entry] = []
    public var waiting: [RedlineMark] { entries.map(\.mark) }

    public init() {}

    public mutating func add(_ mark: RedlineMark, at: Date) {
        entries.append(Entry(mark: mark, at: at))
        entries.sort { $0.mark.number < $1.mark.number }
    }

    public mutating func take(upTo end: Date) -> [RedlineMark] {
        let lastWord = end.addingTimeInterval(-VoiceActivityDetector.Config.callEndSilence)
        let limit = lastWord.addingTimeInterval(RedlineCall.grace)
        let taken = entries.filter { $0.at <= limit }
        entries.removeAll { $0.at <= limit }
        return taken.map(\.mark)
    }

    public mutating func putBack(_ marks: [RedlineMark]) {
        for mark in marks where !entries.contains(where: { $0.mark.number == mark.number }) {
            entries.append(Entry(mark: mark, at: .distantPast))
        }
        entries.sort { $0.mark.number < $1.mark.number }
    }
}

public struct RedlineCallLine: Sendable, Equatable, Identifiable {
    public enum Outcome: Sendable, Equatable {
        case sending(job: String, pictures: [Int])
        case sent(job: String, pictures: [Int])
        case cancelled(pictures: [Int])
        case kept(pictures: [Int])
        case heard
    }

    public let id: UUID
    public var words: String
    public var outcome: Outcome

    public init(id: UUID = UUID(), words: String, outcome: Outcome) { self.id = id; self.words = words; self.outcome = outcome }

    public var detail: String? {
        switch outcome {
        case .sending(let job, let pictures):
            let name = job.isEmpty ? "작업" : "작업 \(job)"
            return pictures.isEmpty ? "\(name)에 보내는 중" : "\(name)에 보내는 중 · 사진 \(Self.list(pictures))"
        case .cancelled(let pictures):
            return pictures.isEmpty ? "취소됨" : "취소됨 · 사진 \(Self.list(pictures)) 다음 말에"
        case .sent(let job, let pictures):
            let name = job.isEmpty ? "작업" : "작업 \(job)"
            return pictures.isEmpty ? "\(name)에 보냄" : "\(name)에 보냄 · 사진 \(Self.list(pictures))"
        case .kept(let pictures):
            return pictures.isEmpty ? nil : "사진 \(Self.list(pictures)) · 다음 말에"
        case .heard:
            return nil
        }
    }

    static func list(_ numbers: [Int]) -> String { numbers.sorted().map(String.init).joined(separator: ", ") }
}

public struct RedlineCallColumn: Sendable, Equatable {
    public private(set) var lines: [RedlineCallLine] = []

    public init() {}

    @discardableResult
    public mutating func add(_ words: String, outcome: RedlineCallLine.Outcome) -> UUID {
        let flat = words.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let cut = flat.count > RedlineCall.wordsLimit ? String(flat.prefix(RedlineCall.wordsLimit)) + "…" : flat
        let line = RedlineCallLine(words: cut, outcome: outcome)
        lines.append(line)
        if lines.count > RedlineCall.columnLines { lines.removeFirst(lines.count - RedlineCall.columnLines) }
        return line.id
    }

    public mutating func update(_ id: UUID, outcome: RedlineCallLine.Outcome) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[index].outcome = outcome
    }
}
