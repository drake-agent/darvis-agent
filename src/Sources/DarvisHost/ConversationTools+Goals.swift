import Foundation
import DarvisCore

public enum GoalCall: Sendable, Equatable {
    case create(title: String, doneWhen: String, context: String, project: String)
    case list
    case update(goal: String, state: String, nextStep: String, nextCheck: String, status: String, waiting: String)
}

extension ConversationTools {
    public static let goalNames = ConversationToolCatalog.names(.goal)

    static var goalDefinitions: [[String: Any]] {
        let goal: [String: Any] = ["type": "string", "description": "목표 id 또는 정확한 목표 이름(list_goals에 나온 그대로)"]
        return [
            tool("create_goal", ConversationPrompting.goalRule + " 이름과 완료 조건은 사용자의 말에서 쓰고 지어내지 않는다. 같은 이름의 열린 목표가 있으면 그 목표를 돌려준다. 돌려받은 한 줄을 그대로 답한다.",
                 ["title": ["type": "string", "description": "목표 이름, 한 줄, 80자 이하"],
                  "done_when": ["type": "string", "description": "무엇이 되면 끝인지(확인할 수 있게), 500자 이하"],
                  "context": ["type": "string", "description": "사용자가 한 말 중 제약·기한(따옴표로 그대로), 800자 이하. 없으면 빈 문자열"],
                  "project": ["type": "string", "description": "관련 프로젝트 폴더 경로(이름표로만 쓴다). 없으면 빈 문자열"]]),
            tool("list_goals", "목표 목록과 각 목표의 상태, 다음 할 일, 다음 확인 시각을 본다."),
            tool("update_goal", "목표의 상태·다음 할 일·다음 확인 시각·진행 상태를 바꾼다. 멈추기(paused), 다시 하기(active), 완료(completed), 그만두기(abandoned)도 이것으로 한다. 바꾸지 않을 칸은 빈 문자열.",
                 ["goal": goal,
                  "state": ["type": "string", "description": "지금 상태 한두 문장, 300자 이하"],
                  "next_step": ["type": "string", "description": "다음 할 일, 200자 이하"],
                  "next_check": ["type": "string", "description": "다음에 확인할 로컬 시각 2026-11-27T15:00 형식, 지우려면 clear"],
                  "status": ["type": "string", "enum": ["", "active", "paused", "completed", "abandoned"]],
                  "waiting": ["type": "string", "enum": ["", "yes", "no"], "description": "Alex만 풀 수 있어 기다리면 yes"]])
        ]
    }

    static func parseGoal(_ tool: String, _ object: [String: Any]) throws -> ConversationToolCall {
        func invalid() -> DarvisError { .unsupported("\(tool) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") } // copy:prompt
        func text(_ key: String, limit: Int, required: Bool = false) throws -> String {
            guard let value = object[key] as? String ?? (required ? nil : ""), value.utf8.count <= limit,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid() }
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            guard !required || !trimmed.isEmpty else { throw invalid() }
            return trimmed
        }
        func only(_ keys: Set<String>) throws { guard Set(object.keys).isSubset(of: keys) else { throw invalid() } }
        switch tool {
        case "create_goal":
            try only(["title", "done_when", "context", "project"])
            return .goal(.create(title: try text("title", limit: 800, required: true), doneWhen: try text("done_when", limit: 4_000, required: true),
                                 context: try text("context", limit: 6_000), project: try text("project", limit: 4_096)))
        case "list_goals":
            try only([]); return .goal(.list)
        default:
            try only(["goal", "state", "next_step", "next_check", "status", "waiting"])
            return .goal(.update(goal: try text("goal", limit: 400, required: true), state: try text("state", limit: 3_000),
                                 nextStep: try text("next_step", limit: 2_000), nextCheck: try text("next_check", limit: 40),
                                 status: try text("status", limit: 16), waiting: try text("waiting", limit: 8)))
        }
    }

    enum GoalMatch { case none, one(Goal), many([Goal]) }

    static func resolveGoal(_ target: String, in goals: [Goal]) -> GoalMatch {
        let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let byID = goals.filter { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }
        let matches = byID.isEmpty ? goals.filter { Goal.titleKey($0.title) == Goal.titleKey(name) } : byID
        switch matches.count {
        case 0: return .none
        case 1: return .one(matches[0])
        default: return .many(matches)
        }
    }

    static func performGoal(_ call: GoalCall, goals: any GoalControlling, zone: TimeZone = .current) async throws -> String {
        let actor = await goals.actor(forTurn: ConversationTurn.id)
        switch call {
        case .create(let title, let done, let context, let project):
            switch try await goals.create(title: title, doneWhen: done, context: context, projectPath: project.isEmpty ? nil : project, by: actor) {
            case .made(let goal): return "목표를 저장했어요. 매시간 확인할게요: " + goal.line(zone: zone) // copy:prompt
            case .existing(let goal): return "같은 이름의 목표가 이미 있어요(새로 만들지 않음): " + goal.line(zone: zone) // copy:prompt
            }
        case .list:
            let all = await goals.goals()
            guard !all.isEmpty else { return "목표가 없어요." } // copy:prompt
            return limited(all.map { $0.line(zone: zone) }.joined(separator: "\n"))
        case .update(let target, let state, let next, let check, let status, let waiting):
            let goal: Goal
            switch resolveGoal(target, in: await goals.goals()) {
            case .none: return GoalHeartbeat.notFound
            case .many(let matches): return "같은 이름의 목표가 \(matches.count)개예요. id로 골라 주세요: " + matches.map { $0.line(zone: zone) }.joined(separator: "; ") // copy:prompt
            case .one(let match): goal = match
            }
            var change = GoalChange(state: state.isEmpty ? nil : state, nextStep: next.isEmpty ? nil : next)
            switch check.lowercased() {
            case "": break
            case "clear": change.nextCheck = .clear
            default:
                guard let date = MacPresence.parseDate(check, timeZone: zone) else { return "next_check는 2026-11-27T15:00 형식으로 써 주세요." } // copy:prompt
                change.nextCheck = .at(date)
            }
            if !status.isEmpty {
                guard let value = Goal.Status(rawValue: status) else { return "status는 active, paused, completed, abandoned 중 하나예요." } // copy:prompt
                change.status = value
            }
            switch waiting {
            case "": break
            case "yes": change.waiting = true
            case "no": change.waiting = false
            default: return "waiting은 yes 또는 no예요." // copy:prompt
            }
            let updated = try await goals.update(goal.id, change, by: actor)
            return "목표를 바꿨어요: " + updated.line(zone: zone) // copy:prompt
        }
    }
}
