import Foundation
import DarvisCore

extension ConversationTools {
    public static let darvisSelfNames = ConversationToolCatalog.names(.darvisSelf)

    static var darvisSelfDefinitions: [[String: Any]] {
        let preset: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["effort", "engine", "model"],
            "properties": [
                "engine": ["type": "string", "enum": DarvisSelfEngine.allCases.map(\.rawValue), "description": "gpt는 Codex(ChatGPT 로그인), claude는 Claude Code(구독)"],
                "model": ["type": "string", "description": "모델 이름(예: opus, sonnet, gpt-6-luna). 빈 문자열이면 Darvis 기본 모델"],
                "effort": ["type": "string", "enum": [""] + DarvisSelfPreset.efforts, "description": "생각 깊이. 빈 문자열이면 Darvis가 턴마다 고름"]
            ]]
        return [
            tool("darvis_self_status", "Darvis 본체의 지금 세대, 쓰는 모델, 모델 순서, 문맥 크기, Codex와 Claude의 남은 한도(%)와 리셋 시각, 지속 지시 수를 본다. 한도나 모델을 묻거나 모델을 바꾸기 전에 먼저 본다."), // copy:prompt
            tool("darvis_self_models", "본체가 답할 모델 순서를 정한다. 첫 번째가 기본 모델이고, 나머지(최대 3개)는 기본 모델이 한도에 닿거나 답하지 못할 때 차례로 넘어갈 대체 모델이다. 지금 세대와 다른 모델이 맨 앞에 오면 다음 말부터 새 세대가 그 모델로 이어받는다. 사용자가 말한 모델만 넣고 지어내지 않는다. 돌려받은 문장을 그대로 답한다.", // copy:prompt
                 ["presets": ["type": "array", "minItems": 1, "maxItems": 1 + DarvisSelfState.maximumFallbacks, "items": preset,
                              "description": "모델 순서, 앞이 먼저"]]), // copy:prompt
            tool("darvis_self_new_generation", "다음 말부터 본체의 새 세대를 시작한다(지금 세션이 인계 메모를 쓰고 끝남). 사용자가 새로 시작하자거나 문맥을 비우자고 할 때만 쓴다.", // copy:prompt
                 ["reason": ["type": "string", "description": "이유 한 줄, 80자 이하"],
                  "reset_context": ["type": "boolean", "description": "true면 줄거리와 지난 대화를 넘기지 않고 지금 상태와 지속 지시만 넘긴다"]]), // copy:prompt
            tool("darvis_self_instructions", "세대가 바뀌어도 계속 지킬 지속 지시를 보고(list), 더하고(add), 지운다(remove). 사용자가 '앞으로 계속', '항상', '매번'처럼 오래 지킬 규칙을 말할 때 add로 저장한다.", // copy:prompt
                 ["action": ["type": "string", "enum": ["list", "add", "remove"]],
                  "text": ["type": "string", "description": "add: 지시 한 문장(500자 이하), remove: 지울 지시의 id 앞부분이나 정확한 문장, list: 빈 문자열"]]) // copy:prompt
        ]
    }

    static func parseDarvisSelf(_ tool: String, _ object: [String: Any]) throws -> ConversationToolCall {
        func invalid() -> DarvisError { .unsupported("\(tool) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") } // copy:prompt
        func only(_ keys: Set<String>) throws { guard Set(object.keys).isSubset(of: keys) else { throw invalid() } }
        func text(_ value: Any?, limit: Int) throws -> String {
            guard let value = value as? String ?? (value == nil ? "" : nil), value.utf8.count <= limit,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid() }
            return value.trimmingCharacters(in: .whitespaces)
        }
        switch tool {
        case "darvis_self_status":
            try only([]); return .darvisSelf(.status)
        case "darvis_self_models":
            try only(["presets"])
            guard let items = object["presets"] as? [[String: Any]], (1...(1 + DarvisSelfState.maximumFallbacks)).contains(items.count) else { throw invalid() }
            let presets = try items.map { item -> DarvisSelfPreset in
                guard Set(item.keys).isSubset(of: ["engine", "model", "effort"]),
                      let engine = DarvisSelfEngine(rawValue: try text(item["engine"], limit: 16)) else { throw invalid() }
                let model = try text(item["model"], limit: 80), effort = try text(item["effort"], limit: 16)
                guard model.isEmpty || DarvisSelfPreset.validModel(model), effort.isEmpty || DarvisSelfPreset.efforts.contains(effort) else { throw invalid() }
                return DarvisSelfPreset(engine: engine, model: model, effort: effort.isEmpty ? nil : effort)
            }
            return .darvisSelf(.setOrder(presets))
        case "darvis_self_new_generation":
            try only(["reason", "reset_context"])
            guard object["reset_context"] == nil || object["reset_context"] is Bool else { throw invalid() }
            return .darvisSelf(.newGeneration(reason: try text(object["reason"], limit: 400), resetContext: object["reset_context"] as? Bool ?? false))
        default:
            try only(["action", "text"])
            let body = try text(object["text"], limit: 2_000)
            switch try text(object["action"], limit: 16) {
            case "list": return .darvisSelf(.instruction(.list))
            case "add": guard !body.isEmpty else { throw invalid() }; return .darvisSelf(.instruction(.add(body)))
            case "remove": guard !body.isEmpty else { throw invalid() }; return .darvisSelf(.instruction(.remove(body)))
            default: throw invalid()
            }
        }
    }

    static func performDarvisSelf(_ call: DarvisSelfCall, core: any DarvisSelfControlling) async throws -> String {
        switch call {
        case .status: return await core.statusText()
        case .setOrder(let presets): return try await core.setOrder(presets)
        case .newGeneration(let reason, let reset): return try await core.requestRollover(reason: reason, resetContext: reset)
        case .instruction(let request): return try await core.instruction(request)
        }
    }
}
