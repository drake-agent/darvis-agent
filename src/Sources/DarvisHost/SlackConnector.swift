import Foundation
import DarvisCore

public struct SlackConnectorConfig: Codable, Sendable, Equatable {
    public let subscriptionID: String
    public let allowedUserIDs: Set<String>
    public let allowedChannelIDs: Set<String>
    public let autoReplyChannelIDs: Set<String>
    public let botUserID: String?
    public let apiBaseURL: URL

    public init(subscriptionID: String = "slack-default",
                allowedUserIDs: Set<String> = [],
                allowedChannelIDs: Set<String> = [],
                autoReplyChannelIDs: Set<String> = [],
                botUserID: String? = nil,
                apiBaseURL: URL = URL(string: "https://slack.com/api")!) {
        self.subscriptionID = subscriptionID
        self.allowedUserIDs = allowedUserIDs
        self.allowedChannelIDs = allowedChannelIDs
        self.autoReplyChannelIDs = autoReplyChannelIDs
        self.botUserID = botUserID
        self.apiBaseURL = apiBaseURL
    }
}

public struct SlackMessage: Sendable, Equatable {
    public let channel: String
    public let ts: String
    public let user: String
    public let text: String
    public let threadTS: String?

    public init(channel: String, ts: String, user: String, text: String, threadTS: String? = nil) {
        self.channel = channel
        self.ts = ts
        self.user = user
        self.text = SecretText.scrub(text)
        self.threadTS = threadTS
    }
}

public struct SlackDraft: Sendable, Equatable {
    public let channel: String
    public let threadTS: String?
    public let text: String
    public let createdAt: Date

    public init(channel: String, threadTS: String?, text: String, createdAt: Date = Date()) {
        self.channel = channel
        self.threadTS = threadTS
        self.text = text
        self.createdAt = createdAt
    }
}

public struct SlackEnvelopeAction: Sendable, Equatable {
    public let ackData: Data?
    public let event: ExternalConnectorEvent?
    public let shouldReconnect: Bool

    public init(ackData: Data? = nil, event: ExternalConnectorEvent? = nil, shouldReconnect: Bool = false) {
        self.ackData = ackData
        self.event = event
        self.shouldReconnect = shouldReconnect
    }
}

public actor SlackConnector: ExternalConnector {
    public nonisolated let kind: ExternalConnectorKind = .slack
    public static let appTokenAccount = "app-token"
    public static let botTokenAccount = "bot-token"
    public static let userTokenAccount = "user-token"

    private let config: SlackConnectorConfig
    private let secrets: ConnectorSecretStore
    private let transport: ConnectorHTTPTransport
    private var emit: (@Sendable (ExternalConnectorEvent) async -> Void)?
    private var socketTask: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var state: ConnectorHealth.State = .stopped
    private var lastEventAt: Date?

    public init(config: SlackConnectorConfig,
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .slack),
                transport: @escaping ConnectorHTTPTransport = ConnectorTransport.urlSession) {
        self.config = config
        self.secrets = secrets
        self.transport = transport
    }

    public func openSocketURL() async throws -> URL {
        let appToken = try requireSecret(Self.appTokenAccount)
        var request = URLRequest(url: config.apiBaseURL.appendingPathComponent("apps.connections.open"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(appToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, http) = try await transport(request)
        guard (200...299).contains(http.statusCode) else {
            throw ExternalConnectorError.httpStatus(http.statusCode, "apps.connections.open")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["ok"] as? Bool) == true,
              let urlString = obj["url"] as? String,
              let url = URL(string: urlString),
              url.scheme == "wss" else {
            throw ExternalConnectorError.invalidResponse("apps.connections.open returned invalid wss url")
        }
        return url
    }

    public func start(emit: @escaping @Sendable (ExternalConnectorEvent) async -> Void) async throws {
        self.emit = emit
        self.state = .connecting
        let socketURL = try await openSocketURL()
        receiveLoop?.cancel()
        receiveLoop = Task { [weak self] in
            await self?.runReconnectLoop(initialURL: socketURL)
        }
    }

    public func stop() async {
        receiveLoop?.cancel()
        receiveLoop = nil
        socketTask?.cancel(with: .goingAway, reason: nil)
        socketTask = nil
        state = .stopped
    }

    public func health() async -> ConnectorHealth {
        ConnectorHealth(kind: .slack, state: state, lastEventAt: lastEventAt)
    }

    public func parseEnvelope(_ data: Data, now: Date = Date()) -> SlackEnvelopeAction {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SlackEnvelopeAction()
        }
        let envelopeID = obj["envelope_id"] as? String
        let ackData: Data? = envelopeID.flatMap { id in
            try? JSONSerialization.data(withJSONObject: ["envelope_id": id], options: [.sortedKeys])
        }
        let type = obj["type"] as? String ?? ""
        if type == "disconnect" {
            return SlackEnvelopeAction(ackData: ackData, event: nil, shouldReconnect: true)
        }

        guard type == "events_api",
              let payload = obj["payload"] as? [String: Any],
              let event = payload["event"] as? [String: Any],
              let eventType = event["type"] as? String else {
            return SlackEnvelopeAction(ackData: ackData)
        }

        let channel = event["channel"] as? String ?? ""
        let channelType = event["channel_type"] as? String ?? ""
        let user = event["user"] as? String ?? ""
        let ts = event["ts"] as? String ?? ""
        let text = event["text"] as? String ?? ""
        let subtype = event["subtype"] as? String

        let isRelevant = eventType == "app_mention"
            || (eventType == "message" && subtype == nil && (channelType == "im" || config.allowedChannelIDs.contains(channel)))
        guard isRelevant, !channel.isEmpty, !ts.isEmpty else {
            return SlackEnvelopeAction(ackData: ackData)
        }

        let isSelf = (config.botUserID != nil && user == config.botUserID) || (event["bot_id"] != nil)
        if !isSelf, !config.allowedUserIDs.contains(user) {
            return SlackEnvelopeAction(ackData: ackData)
        }

        let normalized = ExternalConnectorEvent(
            kind: .slack,
            subscriptionID: config.subscriptionID,
            eventKey: "\(channel):\(ts)",
            actorID: user,
            isSelf: isSelf,
            summary: "Slack \(channel) · \(user): \(String(SecretText.scrub(text).prefix(120)))",
            untrustedBody: text,
            receivedAt: now
        )
        return SlackEnvelopeAction(ackData: ackData, event: normalized, shouldReconnect: false)
    }

    public func handleEnvelope(_ data: Data, emit overrideEmit: (@Sendable (ExternalConnectorEvent) async -> Void)? = nil) async -> Data? {
        let action = parseEnvelope(data)
        if let event = action.event {
            lastEventAt = event.receivedAt
            if let sink = overrideEmit ?? self.emit {
                await sink(event)
            }
        }
        return action.ackData
    }

    public func readThread(channel: String, threadTS: String, limit: Int = 20) async throws -> [SlackMessage] {
        var components = URLComponents(url: config.apiBaseURL.appendingPathComponent("conversations.replies"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "channel", value: channel),
            URLQueryItem(name: "ts", value: threadTS),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100))),
        ]
        let obj = try await authorizedRequest(url: components.url!, method: "GET", account: Self.botTokenAccount, jsonBody: nil)
        let raw = obj["messages"] as? [[String: Any]] ?? []
        return raw.map { msg in
            SlackMessage(channel: channel, ts: msg["ts"] as? String ?? "", user: msg["user"] as? String ?? "",
                         text: msg["text"] as? String ?? "", threadTS: msg["thread_ts"] as? String)
        }
    }

    public func searchMessages(query: String, count: Int = 10) async throws -> [SlackMessage] {
        guard !SecretText.containsCredentials(query) else { throw ExternalConnectorError.secretBlocked }
        var components = URLComponents(url: config.apiBaseURL.appendingPathComponent("search.messages"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "count", value: String(min(max(count, 1), 50))),
        ]
        let obj = try await authorizedRequest(url: components.url!, method: "GET", account: Self.userTokenAccount, jsonBody: nil)
        let matches = ((obj["messages"] as? [String: Any])?["matches"] as? [[String: Any]]) ?? []
        return matches.map { item in
            let ch = (item["channel"] as? [String: Any])?["id"] as? String ?? ""
            return SlackMessage(channel: ch, ts: item["ts"] as? String ?? "",
                                user: item["username"] as? String ?? "", text: item["text"] as? String ?? "")
        }
    }

    public func draftReply(channel: String, threadTS: String?, text: String) throws -> SlackDraft {
        guard !SecretText.containsCredentials(text) else { throw ExternalConnectorError.secretBlocked }
        return SlackDraft(channel: channel, threadTS: threadTS, text: text)
    }

    public func postMessage(channel: String, threadTS: String? = nil, text: String, approved: Bool) async throws -> String {
        guard approved || config.autoReplyChannelIDs.contains(channel) else {
            throw ExternalConnectorError.approvalRequired("slack_post_message")
        }
        guard !SecretText.containsCredentials(text) else { throw ExternalConnectorError.secretBlocked }
        var body: [String: Any] = ["channel": channel, "text": text]
        if let threadTS, !threadTS.isEmpty { body["thread_ts"] = threadTS }
        let obj = try await authorizedRequest(url: config.apiBaseURL.appendingPathComponent("chat.postMessage"),
                                              method: "POST", account: Self.botTokenAccount, jsonBody: body)
        return obj["ts"] as? String ?? ""
    }

    private func requireSecret(_ account: String) throws -> String {
        switch secrets.readStatus(account) {
        case .found(let token) where !token.isEmpty: return token
        case .unavailable: throw ExternalConnectorError.keychainUnavailable("slack:\(account)")
        case .found, .missing, .failed: throw ExternalConnectorError.missingCredential("slack:\(account)")
        }
    }

    private func authorizedRequest(url: URL, method: String, account: String, jsonBody: [String: Any]?) async throws -> [String: Any] {
        let token = try requireSecret(account)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let jsonBody {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody, options: [.sortedKeys])
        }
        let (data, http) = try await transport(request)
        guard (200...299).contains(http.statusCode) else {
            throw ExternalConnectorError.httpStatus(http.statusCode, url.lastPathComponent)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["ok"] as? Bool) == true else {
            let err = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? "slack_api_error"
            throw ExternalConnectorError.invalidResponse(err)
        }
        return obj
    }

    private func runReconnectLoop(initialURL: URL) async {
        var nextURL: URL? = initialURL
        var backoffSeconds: UInt64 = 1
        while !Task.isCancelled {
            let url: URL
            if let ready = nextURL {
                url = ready
                nextURL = nil
            } else {
                state = .connecting
                do {
                    url = try await openSocketURL()
                } catch {
                    if Task.isCancelled { break }
                    state = .degraded(error.localizedDescription)
                    try? await Task.sleep(for: .seconds(backoffSeconds))
                    backoffSeconds = min(backoffSeconds * 2, 60)
                    continue
                }
            }

            let task = URLSession.shared.webSocketTask(with: url)
            socketTask = task
            task.resume()
            state = .connected
            backoffSeconds = 1

            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let raw): data = raw
                    @unknown default: continue
                    }
                    let action = parseEnvelope(data)
                    if let ack = action.ackData, let ackText = String(data: ack, encoding: .utf8) {
                        try? await task.send(.string(ackText))
                    }
                    if let event = action.event {
                        lastEventAt = event.receivedAt
                        if let sink = self.emit {
                            Task { await sink(event) }
                        }
                    }
                    if action.shouldReconnect {
                        task.cancel(with: .normalClosure, reason: nil)
                        break
                    }
                } catch {
                    if !Task.isCancelled {
                        state = .degraded(error.localizedDescription)
                        try? await Task.sleep(for: .seconds(backoffSeconds))
                        backoffSeconds = min(backoffSeconds * 2, 60)
                    }
                    break
                }
            }
            socketTask = nil
        }
    }
}
