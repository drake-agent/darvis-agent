import Foundation

public struct MissionRow: Identifiable, Codable, Sendable, Equatable {
    public var id: Int
    public var cells: [String]
    public var sourceURL: String
    public var quote: String?
    public init(id: Int, cells: [String], sourceURL: String, quote: String? = nil) {
        self.id = id; self.cells = cells; self.sourceURL = sourceURL; self.quote = quote
    }
}

public struct MissionDraft: Codable, Sendable, Equatable {
    public var row: Int?
    public var recipient: String
    public var channel: String
    public var url: String?
    public var text: String
    public init(row: Int? = nil, recipient: String, channel: String, url: String? = nil, text: String) {
        self.row = row; self.recipient = recipient; self.channel = channel; self.url = url; self.text = text
    }
}

public struct MissionStep: Codable, Sendable, Equatable {
    public var at: Date
    public var text: String
    public var url: String?
    public init(at: Date = Date(), text: String, url: String? = nil) {
        self.at = at; self.text = text; self.url = url
    }
}

public struct MissionState: Codable, Sendable, Equatable {
    public static let defaultColumns = ["이름", "출처", "내용"]
    public static let maximumColumns = 6
    public static let maximumColumnLength = 24
    public static let maximumRows = 50
    public static let maximumCellLength = 200
    public static let maximumDrafts = 20
    public static let maximumDraftLength = 1_200
    public static let maximumSteps = 60
    public static let maximumEncodedBytes = 240_000

    public var goal: String
    public var browser: String
    public var columns: [String]
    public var rows: [MissionRow]
    public var drafts: [MissionDraft]
    public var steps: [MissionStep]
    public var narration: String?
    public var pagesOpened: Int
    public var csvPath: String?
    public var needsPerson: String?

    public static let loginNeeded = "로그인 필요"

    public init(goal: String, browser: String, columns: [String] = MissionState.defaultColumns, rows: [MissionRow] = [],
                drafts: [MissionDraft] = [], steps: [MissionStep] = [], narration: String? = nil,
                pagesOpened: Int = 0, csvPath: String? = nil, needsPerson: String? = nil) {
        self.goal = goal; self.browser = browser; self.columns = columns; self.rows = rows; self.drafts = drafts
        self.steps = steps; self.narration = narration; self.pagesOpened = pagesOpened; self.csvPath = csvPath
        self.needsPerson = needsPerson
    }

    public mutating func addStep(_ step: MissionStep) {
        steps.append(step)
        if steps.count > Self.maximumSteps { steps.removeFirst(steps.count - Self.maximumSteps) }
    }

    public var encodedSize: Int { (try? JSONEncoder().encode(self).count) ?? Int.max }

    public func validate() throws {
        guard ["chrome", "public"].contains(browser), goal.utf8.count <= MissionCommand.maximumGoalBytes,
              (1...Self.maximumColumns).contains(columns.count), columns.allSatisfy({ !$0.isEmpty && $0.count <= Self.maximumColumnLength }),
              rows.count <= Self.maximumRows, rows.allSatisfy({ $0.cells.count == columns.count && $0.cells.allSatisfy { $0.count <= Self.maximumCellLength } }),
              drafts.count <= Self.maximumDrafts, drafts.allSatisfy({ $0.text.count <= Self.maximumDraftLength }),
              steps.count <= Self.maximumSteps, pagesOpened >= 0, encodedSize <= Self.maximumEncodedBytes else {
            throw DarvisError.invalidRequest
        }
    }
}

public struct MissionShot: Codable, Sendable, Equatable {
    public static let maximumJPEGBytes = 215_000
    public static let minimumInterval: TimeInterval = 2

    public var taskID: UUID
    public var jpeg: Data
    public var takenAt: Date
    public init(taskID: UUID, jpeg: Data, takenAt: Date) { self.taskID = taskID; self.jpeg = jpeg; self.takenAt = takenAt }
}

public enum MissionCommand {
    public static let maximumGoalBytes = 2_000

    public static func parse(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(?i:임무|미션|mission)(?![A-Za-z0-9])(?:이야|야|로|\s*[:,—\-]|(?=\s))([\s\S]*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let rest = Range(match.range(at: 1), in: trimmed) else { return nil }
        let goal = String(trimmed[rest]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,—-")))
        guard goal.count >= 4, goal.utf8.count <= maximumGoalBytes else { return nil }
        return goal
    }
}
