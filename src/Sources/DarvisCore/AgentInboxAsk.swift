import Foundation

extension AgentInbox {
    public enum Decision: String, Codable, Sendable { case allow, deny }

    public static let askWait: TimeInterval = 55
    public static let askHookTimeout = 65
    public static let askPath = "/v1/permission-ask"
    public static let decisionAckPath = "/v1/decision-ack"
    public static let maxToolCharacters = 64
    public static let maxDetailCharacters = 300
    public static let maxTitleCharacters = 80
    public static let maxOptions = 6
    public static let maxOptionCharacters = 80
    public static let maxAnswerCharacters = 1_000
    public static let maxAnswerUTF8Bytes = 4 * 1024
    public static let maxReplyBytes = 32 * 1024
    public static let maxInputBytes = 8 * 1024
    public static let fullViewLine = "전체 내용은 Mac에서만 보여요"

    static let detailKeys = ["command", "file_path", "notebook_path", "url", "path", "pattern", "query", "prompt"]
    static let plainInputKeys: Set<String> = ["description", "timeout", "run_in_background", "offset", "limit"]

    public static func writesContent(_ tool: String) -> Bool {
        ["Write", "Edit", "MultiEdit", "NotebookEdit"].contains(tool) || tool.hasPrefix("mcp__")
    }

    static func detailLine(_ input: [String: Any]) -> String {
        detailKeys.lazy.compactMap { input[$0] as? String }.first
            ?? input.keys.sorted().lazy.compactMap { input[$0] as? String }.first ?? ""
    }

    static func shownDetail(_ text: String) -> String {
        String(String((clean(text) ?? "").prefix(maxDetailCharacters)).trimmingCharacters(in: .whitespaces))
    }

    public static func needsFullView(tool: String, input: [String: Any]) -> Bool {
        if writesContent(tool) { return true }
        guard let key = detailKeys.first(where: { input[$0] is String }), let value = input[key] as? String else { return true }
        if shownDetail(value) != value { return true }
        return input.keys.contains { $0 != key && !plainInputKeys.contains($0) }
    }

    static func canonicalInput(_ input: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func inputObject(_ input: String) -> [String: Any]? {
        guard let data = input.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func fullFields(_ input: String) -> [(key: String, value: String)] {
        guard let object = inputObject(input) else { return [("input", visible(input))] }
        return object.keys.sorted().map { key in
            let value = object[key]
            if let text = value as? String { return (key, visible(text)) }
            if let value, JSONSerialization.isValidJSONObject([value]),
               let data = try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys, .withoutEscapingSlashes]),
               let line = String(data: data, encoding: .utf8) {
                return (key, visible(String(line.dropFirst().dropLast())))
            }
            return (key, "null")
        }
    }

    static func visible(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                out += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
    public static let decisionWait: TimeInterval = 600

    public struct AskRequest: Codable, Sendable, Equatable {
        public var agent: Agent
        public var sessionID: String
        public var cwd: String
        public var tool: String
        public var detail: String
        public var detailHasKey: Bool?
        public var title: String?
        public var wait: TimeInterval?
        public var input: String?
        public var withdraw: Bool?
        public var options: [String]?
        public var allowFreeform: Bool?

        public func hold(permissionWait: TimeInterval, decisionWait: TimeInterval = AgentInbox.decisionWait) -> TimeInterval {
            guard isDecision else { return permissionWait }
            guard let wait, wait.isFinite, wait > 0 else { return decisionWait }
            return min(wait, decisionWait)
        }

        public init(agent: Agent, sessionID: String, cwd: String, tool: String, detail: String, title: String? = nil,
                    options: [String]? = nil, allowFreeform: Bool? = nil) {
            self.agent = agent; self.sessionID = sessionID; self.cwd = cwd; self.tool = tool; self.detail = detail
            self.title = title; self.options = options; self.allowFreeform = allowFreeform
        }

        public var isDecision: Bool { title != nil }
        public var isQuestion: Bool { title != nil && (options != nil || allowFreeform == true) }

        public var needsFullView: Bool {
            guard !isDecision, let input, let object = AgentInbox.inputObject(input) else { return false }
            return AgentInbox.needsFullView(tool: tool, input: object)
        }

        public func validated() -> AskRequest? {
            guard let event = Event(agent: agent, sessionID: sessionID, cwd: cwd, state: .blocked).validated() else { return nil }
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-")
            guard !tool.isEmpty, tool.count <= AgentInbox.maxToolCharacters, tool.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
            var copy = self
            copy.sessionID = event.sessionID
            copy.detail = AgentInbox.shownDetail(detail)
            if let input {
                guard title == nil, input.utf8.count <= AgentInbox.maxInputBytes, let object = AgentInbox.inputObject(input),
                      copy.detail == AgentInbox.shownDetail(AgentInbox.detailLine(object)) else { return nil }
            }
            var keyed = detailHasKey == true || SecretText.Strict.trips(detail) || SecretText.Strict.trips(copy.detail)
            if let title {
                let line = String((AgentInbox.clean(title) ?? "").prefix(AgentInbox.maxTitleCharacters))
                guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                copy.title = line
                keyed = keyed || SecretText.Strict.trips(title) || SecretText.Strict.trips(line)
            } else if options != nil || allowFreeform != nil {
                return nil
            }
            if let rawOptions = options {
                var cleanOptions: [String] = []
                var seen: Set<String> = []
                for raw in rawOptions {
                    guard let cleaned = AgentInbox.clean(raw, limit: AgentInbox.maxOptionCharacters) else { return nil }
                    keyed = keyed || SecretText.Strict.trips(raw) || SecretText.Strict.trips(cleaned)
                    if seen.insert(cleaned).inserted { cleanOptions.append(cleaned) }
                }
                guard cleanOptions.count <= AgentInbox.maxOptions else { return nil }
                if allowFreeform != true {
                    guard cleanOptions.count >= 2 else { return nil }
                }
                copy.options = cleanOptions.isEmpty ? nil : cleanOptions
            }
            if copy.allowFreeform == false { copy.allowFreeform = nil }
            copy.detailHasKey = keyed ? true : nil
            return copy
        }

        public var event: Event {
            Event(agent: agent, sessionID: sessionID, cwd: cwd, state: .blocked,
                  message: detailHasKey == true ? tool : title ?? (detail.isEmpty ? tool : "\(tool) · \(detail)"), hook: "PermissionRequest")
        }
    }

    public struct Ask: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var agent: Agent
        public var sessionID: String
        public var cwd: String
        public var tool: String
        public var detail: String
        public var createdAt: Date
        public var expiresAt: Date
        public var digest: String
        public var macOnly: Bool?
        public var title: String?
        public var input: String?
        public var fullView: Bool?
        public var options: [String]?
        public var allowFreeform: Bool?

        public init(id: String, request: AskRequest, createdAt: Date, expiresAt: Date) {
            self.id = id; agent = request.agent; sessionID = request.sessionID; cwd = request.cwd
            tool = request.tool; detail = request.detail; self.createdAt = createdAt; self.expiresAt = expiresAt
            input = request.input
            fullView = request.needsFullView ? true : nil
            macOnly = request.detailHasKey == true || fullView == true ? true : nil
            title = request.title
            options = request.options
            allowFreeform = request.allowFreeform
            digest = Self.digest(id: id, request: request)
        }

        public var isDecision: Bool { title != nil }
        public var isQuestion: Bool { isDecision && (options != nil || allowFreeform == true) }

        public var folderName: String { (cwd as NSString).lastPathComponent }

        public static func digest(id: String, request: AskRequest) -> String {
            var parts = [id, request.agent.rawValue, request.sessionID, request.cwd, request.tool, request.detail]
            if let title = request.title { parts.append(title) }
            if let input = request.input { parts.append(contentsOf: ["input", input]) }
            if let options = request.options { parts.append(contentsOf: ["options"] + options) }
            if request.allowFreeform == true { parts.append("freeform") }
            return Data(parts.joined(separator: "\u{1F}").utf8).sha256Hex
        }
    }

    public struct PushAsk: Equatable, Sendable {
        public static let category = "DARVIS_AGENT_ASK"
        public static let denyAction = "DARVIS_AGENT_ASK_DENY"
        public static let openAction = "DARVIS_AGENT_ASK_OPEN"
        public static let key = "ask"
        public let id: String
        public let digest: String
        public let mac: String

        public init(id: String, digest: String, mac: String) { self.id = id; self.digest = digest; self.mac = mac }

        public var fields: [String: String] { ["id": id, "digest": digest, "mac": mac] }

        public init?(userInfo: [AnyHashable: Any]) {
            guard let fields = userInfo[Self.key] as? [String: Any], Set(fields.keys) == ["id", "digest", "mac"],
                  let id = fields["id"] as? String, let digest = fields["digest"] as? String, let mac = fields["mac"] as? String,
                  id.count == 36, UUID(uuidString: id) != nil, Self.isHex(digest, count: 64), Self.isHex(mac, count: 16) else { return nil }
            self.init(id: id, digest: digest, mac: mac)
        }

        private static func isHex(_ text: String, count: Int) -> Bool {
            text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    public struct AskReply: Codable, Sendable, Equatable {
        public var decision: Decision
        public var delivery: String?
        public var inputSHA256: String?
        public var answer: String?
        public init(decision: Decision, delivery: String? = nil, inputSHA256: String? = nil, answer: String? = nil) {
            self.decision = decision; self.delivery = delivery; self.inputSHA256 = inputSHA256; self.answer = answer
        }
    }

    public static func inputSHA256(_ input: String) -> String { Data(input.utf8).sha256Hex }

    public static func replyMatches(_ reply: AskReply, _ request: AskRequest) -> Bool {
        guard let input = request.input else { return true }
        return reply.inputSHA256 == inputSHA256(input)
    }

    public struct DecisionAck: Codable, Sendable, Equatable {
        public var delivery: String
        public init(delivery: String) { self.delivery = delivery }
    }

    public static func claudePermission(_ payload: Data) -> AskRequest? {
        guard payload.count <= 1_048_576, let row = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              row["hook_event_name"] as? String == "PermissionRequest",
              let session = row["session_id"] as? String, let cwd = row["cwd"] as? String,
              let tool = row["tool_name"] as? String else { return nil }
        let input = row["tool_input"] as? [String: Any] ?? [:]
        guard let text = canonicalInput(input), text.utf8.count <= maxInputBytes else { return nil }
        var request = AskRequest(agent: .claude, sessionID: session, cwd: cwd, tool: tool, detail: detailLine(input))
        request.input = text
        return request.validated()
    }

    public static func claudeHookOutput(_ decision: Decision) -> Data {
        let body: [String: Any] = decision == .allow
            ? ["behavior": "allow"]
            : ["behavior": "deny", "message": "Darvis에서 거절됨"] // copy:prompt
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": body]]
        return (try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])) ?? Data()
    }

    public struct PhoneView: Codable, Sendable, Equatable {
        public var total: Int
        public var waiting: [Session]
        public var asks: [Ask]
        public static let maxWaiting = 20
        public static let maxAsks = 10
        public init(total: Int, waiting: [Session], asks: [Ask]) {
            self.total = total
            self.waiting = Array(waiting.prefix(Self.maxWaiting))
            self.asks = Array(asks.prefix(Self.maxAsks))
        }
    }
}
