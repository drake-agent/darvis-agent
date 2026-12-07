import Foundation
import DarvisCore

public struct EstateBrowserConfig: Sendable, Equatable {
    public var baseURL: URL
    public var agentToken: String
    public var profile: String

    public init(baseURL: URL, agentToken: String, profile: String = "darvis") {
        self.baseURL = baseURL
        self.agentToken = agentToken
        self.profile = profile
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment,
                                       profile: String = "darvis") -> EstateBrowserConfig? {
        guard let rawURL = env["ESTATE_BROWSER_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL),
              let token = env["ESTATE_BROWSER_AGENT_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              token.count >= 16 else {
            return nil
        }
        return EstateBrowserConfig(baseURL: url, agentToken: token, profile: profile)
    }
}

public enum EstateBrowserDriverError: LocalizedError, Sendable {
    case httpFailure(status: Int, code: String, message: String)
    case invalidResponse
    case noActiveSession

    public var errorDescription: String? {
        switch self {
        case .httpFailure(let status, let code, let message):
            return "estate-browserd HTTP \(status) (\(code)): \(message)"
        case .invalidResponse:
            return "estate-browserd returned an invalid JSON payload"
        case .noActiveSession:
            return "No active estate-browserd session"
        }
    }
}

public struct EstateBrowserCallbacks: Sendable {
    public var onViewerReady: (@Sendable (_ tileID: UUID, _ sessionID: String, _ viewerURL: URL) async -> Void)?
    public var onHandoffRequested: (@Sendable (_ tileID: UUID, _ host: String, _ viewerURL: URL) async -> Void)?
    public var onNarration: (@Sendable (_ text: String) async -> Void)?
    public var onHeadline: (@Sendable (_ text: String) async -> Void)?
    public var onBeginStep: (@Sendable (_ icon: String, _ title: String, _ detail: String?, _ tileID: UUID?) async -> UUID)?
    public var onFinishStep: (@Sendable (_ id: UUID, _ title: String?, _ detail: String?, _ failed: Bool) async -> Void)?

    public init(
        onViewerReady: (@Sendable (_ tileID: UUID, _ sessionID: String, _ viewerURL: URL) async -> Void)? = nil,
        onHandoffRequested: (@Sendable (_ tileID: UUID, _ host: String, _ viewerURL: URL) async -> Void)? = nil,
        onNarration: (@Sendable (_ text: String) async -> Void)? = nil,
        onHeadline: (@Sendable (_ text: String) async -> Void)? = nil,
        onBeginStep: (@Sendable (_ icon: String, _ title: String, _ detail: String?, _ tileID: UUID?) async -> UUID)? = nil,
        onFinishStep: (@Sendable (_ id: UUID, _ title: String?, _ detail: String?, _ failed: Bool) async -> Void)? = nil
    ) {
        self.onViewerReady = onViewerReady
        self.onHandoffRequested = onHandoffRequested
        self.onNarration = onNarration
        self.onHeadline = onHeadline
        self.onBeginStep = onBeginStep
        self.onFinishStep = onFinishStep
    }
}

public actor EstateBrowserDriver: CanvasBrowserDriver {
    private struct RemoteTile {
        let tileID: UUID
        let sessionID: String
        var url: String
        var title: String
        var generation: Int
        var viewerURL: URL?
    }

    private let config: EstateBrowserConfig
    private let session: URLSession
    private let callbacks: EstateBrowserCallbacks
    private var tiles: [UUID: RemoteTile] = [:]
    private var activeTileID: UUID?

    public init(config: EstateBrowserConfig,
                urlSession: URLSession = .shared,
                callbacks: EstateBrowserCallbacks = .init()) {
        self.config = config
        self.session = urlSession
        self.callbacks = callbacks
    }

    public func openPage(url: URL, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let created = try await requestJSON("POST", path: "/v1/sessions", body: ["profile": config.profile])
        guard let sessionID = created["sessionId"] as? String else {
            throw EstateBrowserDriverError.invalidResponse
        }
        let lease = created["lease"] as? [String: Any]
        let generation = (lease?["generation"] as? Int) ?? 1
        let tileID = UUID()

        var viewerURL: URL?
        if let tokenResp = try? await requestJSON("POST", path: "/v1/sessions/\(sessionID)/viewer-tokens", body: [
            "scope": "view",
            "ttlSeconds": 900
        ]), let rawViewer = tokenResp["viewerUrl"] as? String, let parsed = URL(string: rawViewer) {
            viewerURL = parsed
            await callbacks.onViewerReady?(tileID, sessionID, parsed)
        }

        tiles[tileID] = RemoteTile(
            tileID: tileID,
            sessionID: sessionID,
            url: url.absoluteString,
            title: CanvasBrowserURL.displayHost(of: url),
            generation: generation,
            viewerURL: viewerURL
        )
        activeTileID = tileID

        let snapJSON = try await requestJSON("POST", path: "/v1/sessions/\(sessionID)/goto", body: [
            "url": url.absoluteString,
            "generation": generation
        ])
        return parseSnapshot(snapJSON, tileID: tileID)
    }

    public func readPage(tileID: UUID?) async throws -> CanvasBrowserPageSnapshot {
        let tile = try resolveTile(tileID)
        let json = try await requestJSON("GET", path: "/v1/sessions/\(tile.sessionID)/snapshot", body: nil)
        return parseSnapshot(json, tileID: tile.tileID)
    }

    public func click(tileID: UUID?, ref: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let tile = try resolveTile(tileID)
        let json = try await requestJSON("POST", path: "/v1/sessions/\(tile.sessionID)/click", body: [
            "ref": ref,
            "generation": tile.generation
        ])
        return parseSnapshot(json, tileID: tile.tileID)
    }

    public func typeText(tileID: UUID?, ref: String, text: String, submit: Bool, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let tile = try resolveTile(tileID)
        let json = try await requestJSON("POST", path: "/v1/sessions/\(tile.sessionID)/type", body: [
            "ref": ref,
            "text": text,
            "submit": submit,
            "generation": tile.generation
        ])
        return parseSnapshot(json, tileID: tile.tileID)
    }

    public func pressKey(tileID: UUID?, key: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let tile = try resolveTile(tileID)
        let json = try await requestJSON("POST", path: "/v1/sessions/\(tile.sessionID)/press", body: [
            "key": key,
            "generation": tile.generation
        ])
        return parseSnapshot(json, tileID: tile.tileID)
    }

    public func scrollPage(tileID: UUID?, direction: String, amount: Int) async throws -> CanvasBrowserPageSnapshot {
        let tile = try resolveTile(tileID)
        let json = try await requestJSON("POST", path: "/v1/sessions/\(tile.sessionID)/scroll", body: [
            "direction": direction == "up" ? "up" : "down",
            "amount": amount,
            "generation": tile.generation
        ])
        return parseSnapshot(json, tileID: tile.tileID)
    }

    public func switchPage(tileID: UUID) async throws -> CanvasBrowserPageSnapshot {
        guard tiles[tileID] != nil else { throw EstateBrowserDriverError.noActiveSession }
        activeTileID = tileID
        return try await readPage(tileID: tileID)
    }

    public func closePage(tileID: UUID) async throws {
        guard let tile = tiles.removeValue(forKey: tileID) else { return }
        if activeTileID == tileID {
            activeTileID = tiles.keys.first
        }
        _ = try? await requestJSON("DELETE", path: "/v1/sessions/\(tile.sessionID)", body: nil)
    }

    public func listPages() async -> [(id: UUID, title: String, url: String)] {
        tiles.values.map { ($0.tileID, $0.title, $0.url) }
    }

    public func recordNarration(_ text: String) async {
        await callbacks.onNarration?(text)
    }

    public func setHeadline(_ text: String) async {
        await callbacks.onHeadline?(text)
    }

    public func beginStep(icon: String, title: String, detail: String?, tileID: UUID?) async -> UUID {
        if let handler = callbacks.onBeginStep {
            return await handler(icon, title, detail, tileID)
        }
        return UUID()
    }

    public func finishStep(_ id: UUID, title: String?, detail: String?, failed: Bool) async {
        await callbacks.onFinishStep?(id, title, detail, failed)
    }

    public func waitForLogin(tileID: UUID, host: String) async throws -> CanvasBrowserPageSnapshot {
        let tile = try resolveTile(tileID)
        let reqJSON = try await requestJSON("POST", path: "/v1/sessions/\(tile.sessionID)/handoff/request", body: [
            "reason": "login_required:\(host)"
        ])
        let handoffId = (reqJSON["handoffId"] as? String) ?? tile.sessionID
        if let notifyURL = tile.viewerURL ?? URL(string: "\(config.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/v1/sessions/\(tile.sessionID)?handoff=\(handoffId)") {
            await callbacks.onHandoffRequested?(tileID, host, notifyURL)
        }
        let waitJSON = try await requestJSON("POST", path: "/v1/sessions/\(tile.sessionID)/handoff/wait", body: [
            "timeoutMs": 300_000
        ])
        if let lease = waitJSON["lease"] as? [String: Any], let newGen = lease["generation"] as? Int {
            tiles[tileID]?.generation = newGen
        }
        return try await readPage(tileID: tileID)
    }

    public func viewerURL(for tileID: UUID) -> URL? {
        tiles[tileID]?.viewerURL
    }

    public func closeAll() async {
        for id in Array(tiles.keys) {
            try? await closePage(tileID: id)
        }
    }

    private func resolveTile(_ requested: UUID?) throws -> RemoteTile {
        let id = requested ?? activeTileID
        guard let id, let tile = tiles[id] else {
            throw EstateBrowserDriverError.noActiveSession
        }
        activeTileID = id
        return tile
    }

    private func requestJSON(_ method: String, path: String, body: [String: Any]?) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: config.baseURL) else {
            throw EstateBrowserDriverError.invalidResponse
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(config.agentToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let decoded = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(status) else {
            let code = (decoded["error"] as? String) ?? "http_error"
            let message = (decoded["message"] as? String) ?? "status \(status)"
            throw EstateBrowserDriverError.httpFailure(status: status, code: code, message: message)
        }
        return decoded
    }

    private func parseSnapshot(_ json: [String: Any], tileID: UUID) -> CanvasBrowserPageSnapshot {
        let url = (json["url"] as? String) ?? ""
        let title = (json["title"] as? String) ?? ""
        let text = (json["text"] as? String) ?? ""
        let rawElements = (json["elements"] as? [[String: Any]]) ?? []
        let elements: [CanvasBrowserElement] = rawElements.compactMap { item in
            guard let ref = item["ref"] as? String, let tag = item["tag"] as? String else { return nil }
            return CanvasBrowserElement(
                ref: ref,
                tag: tag,
                role: (item["role"] as? String) ?? "",
                label: (item["label"] as? String) ?? tag,
                placeholder: item["placeholder"] as? String,
                value: item["value"] as? String,
                href: item["href"] as? String,
                x: (item["x"] as? Double) ?? Double((item["x"] as? Int) ?? 0),
                y: (item["y"] as? Double) ?? Double((item["y"] as? Int) ?? 0),
                width: (item["width"] as? Double) ?? Double((item["width"] as? Int) ?? 0),
                height: (item["height"] as? Double) ?? Double((item["height"] as? Int) ?? 0),
                disabled: (item["disabled"] as? Bool) ?? false,
                isEditable: (item["isEditable"] as? Bool) ?? false,
                isSensitive: (item["isSensitive"] as? Bool) ?? false
            )
        }
        if let lease = json["lease"] as? [String: Any], let gen = lease["generation"] as? Int {
            tiles[tileID]?.generation = gen
        }
        tiles[tileID]?.url = url
        tiles[tileID]?.title = title

        return CanvasBrowserPageSnapshot(
            tileID: tileID,
            url: url,
            title: title,
            text: text,
            elements: elements,
            linkCount: (json["linkCount"] as? Int) ?? 0,
            actionCount: (json["actionCount"] as? Int) ?? elements.count,
            hasSensitiveField: (json["hasSensitiveField"] as? Bool) ?? false,
            atEnd: (json["atEnd"] as? Bool) ?? false,
            scrollY: (json["scrollY"] as? Double) ?? Double((json["scrollY"] as? Int) ?? 0),
            viewportWidth: (json["viewportWidth"] as? Double) ?? 1280,
            viewportHeight: (json["viewportHeight"] as? Double) ?? 800
        )
    }
}
