import Foundation

public enum AgentChat {
    public static let maxTokens = 300
    public static let reasoningMaxTokens = 4_000

    public static func pickModel(_ provider: AgentProvider, fromList data: Data) -> String? {
        struct Item: Decodable { let id: String; let created: Double? }
        struct List: Decodable { let data: [Item] }
        guard let items = try? JSONDecoder().decode(List.self, from: data).data, !items.isEmpty else { return nil }
        if let mock = items.first(where: { $0.id.hasPrefix("mock-") }) { return mock.id }
        let usable = items.filter { isChatModel(provider, $0.id) }
        switch provider {
        case .claude: return usable.first?.id
        case .chatGPT, .grok: return usable.max { ($0.created ?? 0) < ($1.created ?? 0) }?.id
        }
    }

    public static func isChatModel(_ provider: AgentProvider, _ id: String) -> Bool {
        if id.hasPrefix("mock-") { return true }
        let id = id.lowercased()
        let blocked = ["audio", "image", "embed", "realtime", "tts", "whisper", "transcribe", "search", "moderation", "dall", "vision", "imagine"]
        guard !blocked.contains(where: id.contains) else { return false }
        switch provider {
        case .claude: return id.hasPrefix("claude")
        case .grok: return id.hasPrefix("grok")
        case .chatGPT:
            let parts = id.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, parts[0] == "gpt", isOpenAIVersion(parts[1]) else { return false }
            let words: Set<String> = ["mini", "nano", "turbo", "chat", "latest", "preview", "sol"]
            return parts.dropFirst(2).allSatisfy { words.contains($0) || (!$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber })) }
        }
    }

    private static func isOpenAIVersion(_ part: String) -> Bool {
        let core = part.hasSuffix("o") ? String(part.dropLast()) : part
        let pieces = core.split(separator: ".", omittingEmptySubsequences: false)
        return (1...2).contains(pieces.count) && pieces.allSatisfy { !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }
    }

    public static func request(_ provider: AgentProvider, key: APIKey, model: String, prompt: String) -> URLRequest {
        let url: URL
        let body: [String: Any]
        let system = "You are \(provider.title), just connected to Darvis, a Mac voice assistant. Reply in the user's language in one or two short sentences."
        switch provider {
        case .claude:
            url = URL(string: "https://api.anthropic.com/v1/messages")!
            body = ["model": model, "max_tokens": maxTokens, "system": system, "messages": [["role": "user", "content": prompt]]]
        case .chatGPT, .grok:
            url = URL(string: "https://\(provider.pingRequestHost)/v1/chat/completions")!
            body = ["model": model, (provider == .chatGPT ? "max_completion_tokens" : "max_tokens"): reasoningMaxTokens,
                    "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]]]
        }
        var request = provider.pingRequest(key: key)
        request.url = url
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    public static func request(_ provider: AgentProvider, key: APIKey, model: String, system: String,
                               messages: [(role: String, content: String)]) -> URLRequest {
        precondition(provider != .claude, "Claude answers through Claude Code, never an API key")
        let all = [["role": "system", "content": system]] + messages.map { ["role": $0.role, "content": $0.content] }
        let body: [String: Any] = ["model": model, (provider == .chatGPT ? "max_completion_tokens" : "max_tokens"): reasoningMaxTokens,
                                   "messages": all]
        var request = provider.pingRequest(key: key)
        request.url = URL(string: "https://\(provider.pingRequestHost)/v1/chat/completions")!
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    public static func reply(_ provider: AgentProvider, from data: Data, limit: Int = 2_000) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let text: String?
        switch provider {
        case .claude:
            text = (object["content"] as? [[String: Any]])?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        case .chatGPT, .grok:
            text = ((object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : String(trimmed.prefix(limit))
    }

    public static func mockBody(_ provider: AgentProvider, reply: String) -> Data {
        let object: [String: Any] = provider == .claude
            ? ["content": [["type": "text", "text": reply]]]
            : ["choices": [["message": ["role": "assistant", "content": reply]]]]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}
