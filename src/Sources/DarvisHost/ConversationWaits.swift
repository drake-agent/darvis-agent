import Foundation
import DarvisCore

extension ConversationTools {
    static var waitDefinitions: [[String: Any]] {
        func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:]) -> [String: Any] {
            ["type": "function", "name": name, "description": description,
             "inputSchema": ["type": "object", "properties": properties, "required": Array(properties.keys).sorted(), "additionalProperties": false]]
        }
        return [
            tool("await_event", "Codex 코딩 작업 하나를 어떤 일이 일어날 때까지 세워 두었다가, 그 일이 생기면 같은 작업에 지시를 다시 맡긴다(예: PR CI 끝나면 이어서 해, 리뷰 달리면 반영해, 저 작업 끝나면 이어서 해). Codex 작업만 된다. 돌려받은 한 줄을 그대로 답한다.",
                 ["thread": ["type": "string", "description": "이어갈 작업의 id. 방금 이야기한 작업이면 빈 문자열(가장 최근 Codex 코딩 작업)"],
                  "event": ["type": "string", "enum": AgentWait.Kind.allCases.map(\.rawValue),
                            "description": "ci_finished: PR의 CI가 모두 끝남. review_posted: PR에 다른 사람의 새 리뷰·코멘트. task_finished: 다른 작업이 끝남"],
                  "target": ["type": "string", "description": "ci_finished·review_posted면 PR 주소(https://github.com/owner/repo/pull/12) 또는 owner/repo#12. task_finished면 기다릴 다른 작업의 id"],
                  "request": ["type": "string", "description": "그때 다시 맡길 지시(사용자의 말로). 없으면 빈 문자열(그 작업의 마지막 지시)"],
                  "hours": ["type": "number", "description": "최대 기다릴 시간(시간 단위, 최대 168). 말이 없으면 0(24시간)"]]),
            tool("list_waits", "열려 있는 기다림과 각각 무엇을 기다리는지, 언제까지인지 본다."),
            tool("close_wait", "기다림 하나를 닫는다. 닫은 기다림은 다시 깨우지 않는다.",
                 ["wait": ["type": "string", "description": "기다림 id(#포함 가능) 또는 list_waits에 나온 기다리는 일의 낱말"]])
        ]
    }

    static func parseWait(_ tool: String, _ object: [String: Any]) throws -> ConversationToolCall {
        func invalid() -> DarvisError { .unsupported("\(tool) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") } // copy:prompt
        func text(_ key: String, limit: Int, required: Bool = true) throws -> String {
            guard let value = object[key] as? String ?? (required ? nil : ""), value.utf8.count <= limit,
                  value.rangeOfCharacter(from: CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n"))) == nil else { throw invalid() }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func only(_ keys: Set<String>) throws { guard Set(object.keys).isSubset(of: keys) else { throw invalid() } }
        switch tool {
        case "await_event":
            try only(["thread", "event", "target", "request", "hours"])
            var hours = 0.0
            if let value = object["hours"] {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite,
                      (0...1_000).contains(number.doubleValue) else { throw invalid() }
                hours = number.doubleValue
            }
            return .wait(.create(AgentWaitRequest(thread: try text("thread", limit: 200, required: false), event: try text("event", limit: 32),
                                                  target: try text("target", limit: 400, required: false),
                                                  request: try text("request", limit: 8_000, required: false), hours: hours)))
        case "list_waits":
            try only([]); return .wait(.list)
        default:
            try only(["wait"])
            let target = try text("wait", limit: 400)
            guard !target.isEmpty else { throw invalid() }
            return .wait(.close(target))
        }
    }
}
