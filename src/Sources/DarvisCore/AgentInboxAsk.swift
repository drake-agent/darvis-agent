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
        public var withdraw: Bool?

        public func hold(permissionWait: TimeInterval, decisionWait: TimeInterval = AgentInbox.decisionWait) -> TimeInterval {
            guard isDecision else { return permissionWait }
            guard let wait, wait.isFinite, wait > 0 else { return decisionWait }
            return min(wait, decisionWait)
        }

        public init(agent: Agent, sessionID: String, cwd: String, tool: String, detail: String, title: String? = nil) {
            self.agent = agent; self.sessionID = sessionID; self.cwd = cwd; self.tool = tool; self.detail = detail
            self.title = title
        }

        public var isDecision: Bool { title != nil }

        public func validated() -> AskRequest? {
            guard let event = Event(agent: agent, sessionID: sessionID, cwd: cwd, state: .blocked).validated() else { return nil }
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-")
            guard !tool.isEmpty, tool.count <= AgentInbox.maxToolCharacters, tool.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
            var copy = self
            copy.sessionID = event.sessionID
            copy.detail = String((AgentInbox.clean(detail) ?? "").prefix(AgentInbox.maxDetailCharacters))
            var keyed = detailHasKey == true || SecretText.Strict.trips(detail) || SecretText.Strict.trips(copy.detail)
            if let title {
                let line = String((AgentInbox.clean(title) ?? "").prefix(AgentInbox.maxTitleCharacters))
                guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                copy.title = line
                keyed = keyed || SecretText.Strict.trips(title) || SecretText.Strict.trips(line)
            }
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

        public init(id: String, request: AskRequest, createdAt: Date, expiresAt: Date) {
            self.id = id; agent = request.agent; sessionID = request.sessionID; cwd = request.cwd
            tool = request.tool; detail = request.detail; self.createdAt = createdAt; self.expiresAt = expiresAt
            macOnly = request.detailHasKey
            title = request.title
            digest = Self.digest(id: id, request: request)
        }

        public var isDecision: Bool { title != nil }

        public var folderName: String { (cwd as NSString).lastPathComponent }

        public static func digest(id: String, request: AskRequest) -> String {
            let text = ([id, request.agent.rawValue, request.sessionID, request.cwd, request.tool, request.detail]
                + (request.title.map { [$0] } ?? [])).joined(separator: "\u{1F}")
            return Data(text.utf8).sha256Hex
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
        public init(decision: Decision, delivery: String? = nil) { self.decision = decision; self.delivery = delivery }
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
        let detail = ["command", "file_path", "notebook_path", "url", "path", "pattern", "query", "prompt", "description"]
            .lazy.compactMap { input[$0] as? String }.first
            ?? input.keys.sorted().lazy.compactMap { input[$0] as? String }.first ?? ""
        return AskRequest(agent: .claude, sessionID: session, cwd: cwd, tool: tool, detail: detail).validated()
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
