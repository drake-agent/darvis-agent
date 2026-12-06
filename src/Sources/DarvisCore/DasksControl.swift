import Foundation

public struct DasksSteerDraft: Sendable, Equatable {
    public static let toolName = "dasks_steer"

    public enum Target: Sendable, Equatable {
        case captain
        case card(String)

        public var rawValue: String {
            switch self {
            case .captain: "captain"
            case .card(let id): id
            }
        }
    }

    public let target: Target
    public let text: String

    public init(target rawTarget: String, text rawText: String) throws(DasksBoardError) {
        let trimmedTarget = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTarget.isEmpty || trimmedTarget.lowercased() == "captain" {
            self.target = .captain
        } else {
            let lowered = trimmedTarget.lowercased()
            guard DasksRequests.isTaskID(lowered) else {
                throw .badText("대상은 captain 또는 올바른 Dasks 카드 id(예: darvis.t-...)여야 해요.")
            }
            self.target = .card(lowered)
        }
        let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.utf8.count <= 2_000, DasksDraft.plain(cleaned, newlines: true) else {
            throw .badText("지시 내용은 비어 있지 않고 2,000바이트 이하여야 해요.")
        }
        guard !DasksRequests.holdsSecret(cleaned), !DasksDraft.splitCredential(cleaned, cleaned) else {
            throw .badText(DasksRequests.secretRefusal)
        }
        self.text = cleaned
    }

    public var shown: String {
        switch target {
        case .captain:
            "Dasks 선장에게 지시 보내기\n내용:\n\(text)"
        case .card(let id):
            "Dasks 카드 에이전트에게 지시 보내기\n카드: \(id)\n내용:\n\(text)"
        }
    }
}

public struct DasksStopDraft: Sendable, Equatable {
    public static let toolName = "dasks_stop_card"

    public enum Action: String, Sendable, Equatable {
        case pause
        case cancel

        public var label: String {
            switch self {
            case .pause: "일시정지(보류)"
            case .cancel: "완전 중단(취소)"
            }
        }
    }

    public let card: String
    public let action: Action
    public let reason: String

    public init(card rawCard: String, action rawAction: String, reason rawReason: String) throws(DasksBoardError) {
        let id = rawCard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard DasksRequests.isTaskID(id) else {
            throw .badText("카드 id가 올바르지 않아요 (예: darvis.t-...).")
        }
        guard let parsedAction = Action(rawValue: rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            throw .badText("동작은 pause(일시정지) 또는 cancel(중단) 중 하나여야 해요.")
        }
        let cleaned = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 500, cleaned.utf8.count <= 1_800, cleaned.rangeOfCharacter(from: .newlines) == nil,
              DasksDraft.plain(cleaned, newlines: false) else {
            throw .badText("사유는 한 줄, 500자(1,800바이트) 이하로 써 주세요.")
        }
        guard !DasksRequests.holdsSecret(cleaned), !DasksDraft.splitCredential(cleaned, cleaned) else {
            throw .badText(DasksRequests.secretRefusal)
        }
        self.card = id
        self.action = parsedAction
        self.reason = cleaned
    }

    public var shown: String {
        "Dasks 작업 \(action.label)\n카드: \(card)\n사유: \(reason)"
    }
}

public struct DasksPriorityDraft: Sendable, Equatable {
    public static let toolName = "dasks_reprioritize"

    public enum Priority: String, Sendable, Equatable, CaseIterable {
        case p0, p1, p2, p3
    }

    public let card: String
    public let priority: Priority
    public let push: Bool
    public let pauseCard: String?
    public let note: String?

    public init(card rawCard: String, priority rawPriority: String, push: Bool = false,
                pauseCard rawPause: String = "", note rawNote: String = "") throws(DasksBoardError) {
        let id = rawCard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard DasksRequests.isTaskID(id) else {
            throw .badText("카드 id가 올바르지 않아요 (예: darvis.t-...).")
        }
        guard let parsedPriority = Priority(rawValue: rawPriority.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            throw .badText("우선순위는 p0, p1, p2, p3 중 하나여야 해요.")
        }
        let trimmedPause = rawPause.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let validatedPause: String?
        if trimmedPause.isEmpty {
            validatedPause = nil
        } else {
            guard DasksRequests.isTaskID(trimmedPause), trimmedPause != id else {
                throw .badText("먼저 보류할 카드 id가 올바르지 않거나 같은 카드예요.")
            }
            validatedPause = trimmedPause
        }
        let trimmedNote = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedNote: String?
        if trimmedNote.isEmpty {
            validatedNote = nil
        } else {
            guard trimmedNote.count <= 500, trimmedNote.utf8.count <= 1_800, trimmedNote.rangeOfCharacter(from: .newlines) == nil,
                  DasksDraft.plain(trimmedNote, newlines: false) else {
                throw .badText("메모는 한 줄, 500자(1,800바이트) 이하로 써 주세요.")
            }
            guard !DasksRequests.holdsSecret(trimmedNote), !DasksDraft.splitCredential(trimmedNote, trimmedNote) else {
                throw .badText(DasksRequests.secretRefusal)
            }
            validatedNote = trimmedNote
        }
        self.card = id
        self.priority = parsedPriority
        self.push = push
        self.pauseCard = validatedPause
        self.note = validatedNote
    }

    public var shown: String {
        var lines = [
            "Dasks 우선순위 변경",
            "카드: \(card)",
            "우선순위: \(priority.rawValue)\(push ? " (레인 맨 앞으로 밀기)" : "")"
        ]
        if let pauseCard { lines.append("먼저 보류할 카드: \(pauseCard)") }
        if let note { lines.append("메모: \(note)") }
        return lines.joined(separator: "\n")
    }
}

extension DasksRequests {
    public static func isTaskID(_ id: String) -> Bool {
        id.count <= 80 && id.range(of: #"^[a-z][a-z0-9]{0,23}\.t-[a-z0-9]+(?:-[a-z0-9]+)*$"#, options: .regularExpression) != nil
    }

    public static func captainChat(_ board: URL, text: String, session: String, csrf: String) throws(DasksBoardError) -> URLRequest {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.utf8.count <= 2_000 else { throw .badText("선장 메시지가 비었거나 2,000바이트를 넘어요.") }
        guard !holdsSecret(cleaned) else { throw .badText(secretRefusal) }
        return signed(board, "api/captain-chat", body: ["text": cleaned], session: session, csrf: csrf)
    }

    public static func release(_ board: URL, card: String, note: String, force: Bool = true, session: String, csrf: String) throws(DasksBoardError) -> URLRequest {
        guard isTaskID(card) else { throw .badText("카드 id가 올바르지 않아요.") }
        var body: [String: Any] = ["force": force]
        let cleaned = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            guard !holdsSecret(cleaned) else { throw .badText(secretRefusal) }
            body["note"] = cleaned
        }
        return signed(board, "api/tasks/" + escaped(card) + "/release", body: body, session: session, csrf: csrf)
    }

    public static func task(_ board: URL, card: String) throws(DasksBoardError) -> URLRequest {
        guard isTaskID(card) else { throw .badText("카드 id가 올바르지 않아요.") }
        var r = URLRequest(url: board.appendingPathComponent("api/tasks/" + escaped(card)))
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }

    public static func updateTask(_ board: URL, card: String, fields: [String: Any], session: String, csrf: String) throws(DasksBoardError) -> URLRequest {
        guard isTaskID(card) else { throw .badText("카드 id가 올바르지 않아요.") }
        return signed(board, "api/tasks/" + escaped(card), body: fields, session: session, csrf: csrf)
    }
}
