import Foundation
import DarvisCore

extension ConversationTools {
    static let triggerNotFound = "그런 트리거가 없어요"

    static func resolveTrigger(_ target: String, in triggers: [MacTrigger]) -> [MacTrigger] {
        let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let byID = triggers.filter { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }
        return byID.isEmpty ? triggers.filter { $0.summary() == name || $0.name == name } : byID
    }

    static var triggerDefinitions: [[String: Any]] {
        func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:]) -> [String: Any] {
            ["type": "function", "name": name, "description": description,
             "inputSchema": ["type": "object", "properties": properties, "required": Array(properties.keys).sorted(), "additionalProperties": false]]
        }
        let target: [String: Any] = ["type": "string", "description": "트리거 id(list_triggers에 나온 그대로)"]
        return [
            tool("create_trigger", "Mac에서 일이 생기면 이미 있는 루틴을 한 번 돌리는 트리거를 만든다(예: Downloads/inbox 폴더에 파일이 생기면 '정리 루틴' 돌려, darvis 카드가 review로 가면 'PR 확인' 돌려). 루틴이 없으면 먼저 create_routine으로 만든다. 만든 뒤 돌려받은 한 줄을 그대로 답한다.",
                 ["source": ["type": "string", "enum": ["folder", "calendar", "ci", "card"], "description": "folder: 폴더에 파일이 생기거나 바뀔 때. calendar: 캘린더 일정이 시작하거나 바뀔 때. ci: PR의 CI 검사가 실패할 때. card: Dasks 카드가 정한 상태로 갈 때"],
                  "target": ["type": "string", "description": "folder: 폴더 경로(~/Downloads/inbox). calendar: 캘린더 이름. ci: owner/repo#번호. card: 카드 id 또는 앞부분(darvis.)"],
                  "pattern": ["type": "string", "description": "folder일 때 파일 이름 패턴(예: *.pdf). 없거나 다른 source면 빈 문자열"],
                  "when": ["type": "string", "description": "calendar: starts, changes, both 중 하나. card: todo, doing, review, done, blocked, cancelled 중 하나. 나머지는 빈 문자열"],
                  "routine": ["type": "string", "description": "돌릴 루틴의 id 또는 정확한 이름(list_routines에 나온 그대로)"]]),
            tool("list_triggers", "만든 트리거 목록과 마지막 결과를 본다."),
            tool("pause_trigger", "트리거를 일시정지한다. 멈춘 동안 생긴 일은 나중에 돌리지 않는다.", ["trigger": target]),
            tool("resume_trigger", "일시정지한 트리거를 다시 켠다.", ["trigger": target]),
            tool("delete_trigger", "트리거를 지운다. 실행 전에 사용자 확인을 받는다.", ["trigger": target])
        ]
    }

    static func parseTrigger(_ tool: String, _ object: [String: Any]) throws -> ConversationToolCall {
        func invalid() -> DarvisError { .unsupported("\(tool) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") }
        func text(_ key: String, limit: Int, required: Bool = true) throws -> String {
            guard let value = object[key] as? String ?? (required ? nil : ""), value.utf8.count <= limit,
                  value.rangeOfCharacter(from: CharacterSet.controlCharacters) == nil else { throw invalid() }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func only(_ keys: Set<String>) throws { guard Set(object.keys).isSubset(of: keys) else { throw invalid() } }
        switch tool {
        case "create_trigger":
            try only(["source", "target", "pattern", "when", "routine"])
            return .trigger(.create(TriggerRequest(source: try text("source", limit: 16), target: try text("target", limit: 1_024),
                                                   pattern: try text("pattern", limit: 200, required: false), when: try text("when", limit: 16, required: false),
                                                   routine: try text("routine", limit: 400))))
        case "list_triggers":
            try only([]); return .trigger(.list)
        default:
            try only(["trigger"])
            let target = try text("trigger", limit: 400)
            guard !target.isEmpty else { throw invalid() }
            switch tool {
            case "pause_trigger": return .trigger(.pause(target))
            case "resume_trigger": return .trigger(.resume(target))
            default: return .trigger(.delete(target))
            }
        }
    }

    static func triggerSource(_ request: TriggerRequest) throws -> MacTriggerSource {
        switch request.source {
        case "folder":
            guard !request.target.isEmpty else { throw DarvisError.unsupported("지켜볼 폴더 경로를 알려 주세요(예: ~/Downloads/inbox).") } // copy:prompt
            return .folder(path: request.target, glob: request.pattern.isEmpty ? nil : request.pattern)
        case "calendar":
            let (starts, changes): (Bool, Bool)
            switch request.when {
            case "", "both": (starts, changes) = (true, true)
            case "starts": (starts, changes) = (true, false)
            case "changes": (starts, changes) = (false, true)
            default: throw DarvisError.unsupported("캘린더는 starts, changes, both 중 하나로 골라 주세요.") // copy:prompt
            }
            return .calendar(id: request.target, name: request.target, starts: starts, changes: changes)
        case "ci":
            let parts = request.target.split(separator: "#")
            guard parts.count == 2, let number = Int(parts[1]) else { throw DarvisError.unsupported("PR은 owner/repo#번호로 알려 주세요(예: example-org/darvis#12).") } // copy:prompt
            return .ci(repo: String(parts[0]), number: number)
        case "card":
            return .card(match: request.target, status: request.when)
        default:
            throw DarvisError.unsupported("트리거 종류는 folder, calendar, ci, card 중 하나예요.") // copy:prompt
        }
    }

    static func performTrigger(_ call: TriggerCall, triggers: any TriggerControlling) async throws -> String {
        switch call {
        case .create(let request):
            let made = try await triggers.create(try triggerSource(request), routine: request.routine)
            return "트리거를 만들었어요: " + made.summary()
        case .list:
            let all = await triggers.triggers()
            guard !all.isEmpty else { return "트리거가 없어요." }
            return limited(all.map { trigger in
                let state = trigger.ended ? "끝남" : trigger.paused ? "일시정지" : "켜짐"
                return "\(trigger.id.uuidString) · \(trigger.summary()) · \(state)" + (trigger.lastResult.map { " · 마지막: " + $0.title } ?? "")
            }.joined(separator: "\n"))
        case .pause(let target), .resume(let target):
            let matches = resolveTrigger(target, in: await triggers.triggers())
            guard matches.count == 1, let trigger = matches.first else {
                return matches.isEmpty ? triggerNotFound : "같은 트리거가 \(matches.count)개예요. id로 골라 주세요: " + matches.map(\.id.uuidString).joined(separator: ", ")
            }
            if case .pause = call { return "일시정지했어요: " + (try await triggers.pause(trigger.id)).summary() }
            return "다시 켰어요: " + (try await triggers.resume(trigger.id)).summary()
        case .delete(let target):
            return try await deleteTrigger(target, triggers: triggers, confirm: nil, window: 0)
        }
    }

    static func deleteTrigger(_ target: String, triggers: any TriggerControlling, confirm: Confirm?, window: TimeInterval,
                              now: Date = Date()) async throws -> String {
        let matches = resolveTrigger(target, in: await triggers.triggers())
        guard matches.count == 1, let trigger = matches.first else {
            return matches.isEmpty ? triggerNotFound : "같은 트리거가 \(matches.count)개예요. id로 골라 주세요: " + matches.map(\.id.uuidString).joined(separator: ", ")
        }
        var approval = CodexApprovalRequest(kind: .browser, command: "트리거 지우기: \(trigger.summary())", cwd: "Darvis 트리거",
                                            reason: "Darvis 대화에서 요청한 동작이에요.", expiresAt: now.addingTimeInterval(window))
        approval.irreversible = irreversibleTool(.trigger(.delete(target)))
        guard let confirm else {
            noConfirmer(approval)
            throw DarvisError.unsupported("화면에서 확인을 받을 수 없어 지우지 않았어요.") // copy:prompt
        }
        try approval.validate()
        switch try await confirm(approval) {
        case .declined: return declined
        case .expired: return expired
        case .stopped: return stopped
        case .accepted: try Task.checkCancellation()
        }
        do { try await triggers.delete(trigger.id) }
        catch { if await triggers.triggers().contains(where: { $0.id == trigger.id }) { throw error }; return triggerNotFound }
        return "지웠어요: " + trigger.summary()
    }
}
