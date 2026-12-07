import Foundation
import Darwin
import CryptoKit
import DarvisCore

public struct GoogleConnectorConfig: Codable, Sendable, Equatable {
    public static let driveWriteScope = "https://www.googleapis.com/auth/drive"

    public let subscriptionID: String
    public let clientID: String
    public let redirectURI: String
    public let scopes: [String]
    public let watchedDriveFolderIDs: Set<String>
    public let gmailBaseURL: URL
    public let driveBaseURL: URL
    public let docsBaseURL: URL
    public let tokenEndpoint: URL

    public init(subscriptionID: String = "google-default",
                clientID: String,
                redirectURI: String = "http://127.0.0.1:8765/callback",
                scopes: [String] = [
                    "https://www.googleapis.com/auth/gmail.readonly",
                    "https://www.googleapis.com/auth/gmail.compose",
                    "https://www.googleapis.com/auth/drive.readonly",
                    "https://www.googleapis.com/auth/documents",
                ],
                watchedDriveFolderIDs: Set<String> = [],
                gmailBaseURL: URL = URL(string: "https://gmail.googleapis.com/gmail/v1")!,
                driveBaseURL: URL = URL(string: "https://www.googleapis.com/drive/v3")!,
                docsBaseURL: URL = URL(string: "https://docs.googleapis.com/v1")!,
                tokenEndpoint: URL = URL(string: "https://oauth2.googleapis.com/token")!) {
        self.subscriptionID = subscriptionID
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scopes = scopes
        self.watchedDriveFolderIDs = watchedDriveFolderIDs
        self.gmailBaseURL = gmailBaseURL
        self.driveBaseURL = driveBaseURL
        self.docsBaseURL = docsBaseURL
        self.tokenEndpoint = tokenEndpoint
    }

    public var hasValidLoopbackRedirect: Bool {
        guard let url = URL(string: redirectURI),
              url.scheme == "http",
              url.host == "127.0.0.1" || url.host == "localhost",
              let port = url.port, port > 0 else { return false }
        return true
    }

    public func withLoopbackPort(_ port: UInt16) -> GoogleConnectorConfig {
        GoogleConnectorConfig(subscriptionID: subscriptionID, clientID: clientID,
                              redirectURI: "http://127.0.0.1:\(port)/callback",
                              scopes: scopes, watchedDriveFolderIDs: watchedDriveFolderIDs,
                              gmailBaseURL: gmailBaseURL, driveBaseURL: driveBaseURL,
                              docsBaseURL: docsBaseURL, tokenEndpoint: tokenEndpoint)
    }
}

public enum GooglePKCE {
    public struct Pair: Sendable, Equatable {
        public let verifier: String
        public let challenge: String
        public init(verifier: String, challenge: String) {
            self.verifier = verifier
            self.challenge = challenge
        }
    }

    public static func makePair(seed: Data? = nil) -> Pair {
        let bytes: Data
        if let seed, seed.count >= 32 {
            bytes = Data(seed.prefix(32))
        } else {
            var raw = [UInt8](repeating: 0, count: 32)
            for i in raw.indices { raw[i] = UInt8.random(in: 0...255) }
            bytes = Data(raw)
        }
        let verifier = base64URL(bytes)
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        return Pair(verifier: verifier, challenge: challenge)
    }

    public static func authorizationURL(config: GoogleConnectorConfig, challenge: String, state: String) -> URL? {
        guard config.hasValidLoopbackRedirect, !state.isEmpty else { return nil }
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: config.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
        ]
        return components?.url
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public struct GmailMessageSummary: Sendable, Equatable {
    public let id: String
    public let threadID: String
    public let snippet: String

    public init(id: String, threadID: String, snippet: String) {
        self.id = id
        self.threadID = threadID
        self.snippet = SecretText.scrub(snippet)
    }
}

public struct GoogleDriveItem: Sendable, Equatable {
    public let id: String
    public let name: String
    public let mimeType: String

    public init(id: String, name: String, mimeType: String) {
        self.id = id
        self.name = SecretText.scrub(name)
        self.mimeType = mimeType
    }
}

public actor GoogleConnector: ExternalConnector {
    public nonisolated let kind: ExternalConnectorKind = .google
    public static let refreshTokenAccount = "oauth-refresh-token"
    private static let maxPollPages = 20

    private let config: GoogleConnectorConfig
    private let secrets: ConnectorSecretStore
    private let transport: ConnectorHTTPTransport
    private var accessToken: String?
    private var accessTokenExpiresAt: Date = .distantPast
    private var gmailHistoryID: String?
    private var gmailPendingStartHistoryID: String?
    private var gmailPendingPageToken: String?
    private var gmailPendingFinalHistoryID: String?
    private var drivePageToken: String?
    private var emit: (@Sendable (ExternalConnectorEvent) async -> Void)?
    private var pollLoop: Task<Void, Never>?
    private var state: ConnectorHealth.State = .stopped
    private var lastEventAt: Date?

    public init(config: GoogleConnectorConfig,
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .google),
                transport: @escaping ConnectorHTTPTransport = ConnectorTransport.urlSession) {
        self.config = config
        self.secrets = secrets
        self.transport = transport
    }

    public func start(emit: @escaping @Sendable (ExternalConnectorEvent) async -> Void) async throws {
        self.emit = emit
        self.state = .connecting
        _ = try await validAccessToken()
        self.state = .connected
        pollLoop = Task { [weak self] in
            while !Task.isCancelled {
                _ = try? await self?.pollOnce()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    public func stop() async {
        pollLoop?.cancel()
        pollLoop = nil
        state = .stopped
    }

    public func health() async -> ConnectorHealth {
        ConnectorHealth(kind: .google, state: state, lastEventAt: lastEventAt)
    }

    public func exchangeCode(_ code: String, verifier: String, expectedState: String, receivedState: String?) async throws {
        guard config.hasValidLoopbackRedirect else {
            throw ExternalConnectorError.invalidConfiguration("redirectURI must use a bound loopback port")
        }
        guard !expectedState.isEmpty, receivedState == expectedState else {
            throw ExternalConnectorError.invalidResponse("OAuth state mismatch")
        }
        let body = formEncode([
            ("client_id", config.clientID),
            ("code", code),
            ("code_verifier", verifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", config.redirectURI),
        ])
        let obj = try await tokenRequest(body: body)
        guard let token = obj["access_token"] as? String, !token.isEmpty else {
            throw ExternalConnectorError.invalidResponse("missing access_token in OAuth exchange response")
        }
        if let refresh = obj["refresh_token"] as? String, !refresh.isEmpty {
            guard secrets.save(refresh, account: Self.refreshTokenAccount) else {
                throw ExternalConnectorError.keyStoreFailed("google:\(Self.refreshTokenAccount)")
            }
        }
        applyAccessToken(obj)
    }

    @discardableResult
    public func pollOnce(emit overrideEmit: (@Sendable (ExternalConnectorEvent) async -> Void)? = nil) async throws -> [ExternalConnectorEvent] {
        let sink = overrideEmit ?? self.emit
        var allEmitted: [ExternalConnectorEvent] = []
        var firstError: Error?

        do {
            let gmailEvents = try await pollGmailFeed(sink: sink)
            allEmitted += gmailEvents
        } catch {
            firstError = error
        }

        do {
            let driveEvents = try await pollDriveFeed(sink: sink)
            allEmitted += driveEvents
        } catch {
            if firstError == nil { firstError = error }
        }

        if allEmitted.isEmpty, let firstError {
            throw firstError
        }
        return allEmitted
    }

    private func pollGmailFeed(sink: (@Sendable (ExternalConnectorEvent) async -> Void)?) async throws -> [ExternalConnectorEvent] {
        let startHistory: String
        var pageToken: String?
        var finalHistoryID: String?
        if let pendingStart = gmailPendingStartHistoryID, let pendingToken = gmailPendingPageToken {
            startHistory = pendingStart
            pageToken = pendingToken
            finalHistoryID = gmailPendingFinalHistoryID
        } else if let currentHistory = gmailHistoryID {
            startHistory = currentHistory
            pageToken = nil
            finalHistoryID = nil
        } else {
            let profile = try await authedJSON(url: config.gmailBaseURL.appendingPathComponent("users/me/profile"), method: "GET", body: nil)
            gmailHistoryID = profile["historyId"] as? String
            return []
        }

        var collected: [ExternalConnectorEvent] = []
        var pages = 0

        repeat {
            var comps = URLComponents(url: config.gmailBaseURL.appendingPathComponent("users/me/history"), resolvingAgainstBaseURL: false)!
            var items = [
                URLQueryItem(name: "startHistoryId", value: startHistory),
                URLQueryItem(name: "historyTypes", value: "messageAdded"),
            ]
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            comps.queryItems = items

            let obj: [String: Any]
            do {
                obj = try await authedJSON(url: comps.url!, method: "GET", body: nil)
            } catch ExternalConnectorError.httpStatus(404, _) {
                gmailPendingStartHistoryID = nil
                gmailPendingPageToken = nil
                gmailPendingFinalHistoryID = nil
                let profile = try await authedJSON(url: config.gmailBaseURL.appendingPathComponent("users/me/profile"), method: "GET", body: nil)
                gmailHistoryID = profile["historyId"] as? String
                return []
            }
            if let nextID = obj["historyId"] as? String { finalHistoryID = nextID }
            let histories = obj["history"] as? [[String: Any]] ?? []
            for entry in histories {
                let added = entry["messagesAdded"] as? [[String: Any]] ?? []
                for item in added {
                    guard let msg = item["message"] as? [String: Any], let id = msg["id"] as? String else { continue }
                    collected.append(ExternalConnectorEvent(
                        kind: .google,
                        subscriptionID: config.subscriptionID,
                        eventKey: "gmail:\(id)",
                        summary: "Gmail 새 메일 (\(id))",
                        untrustedBody: "gmail message id=\(id)",
                        receivedAt: Date()
                    ))
                }
            }
            let nextToken = obj["nextPageToken"] as? String
            pageToken = (nextToken?.isEmpty == false) ? nextToken : nil
            pages += 1
        } while pageToken != nil && pages < Self.maxPollPages

        for event in collected {
            lastEventAt = event.receivedAt
            if let sink { await sink(event) }
        }
        if let remainingToken = pageToken {
            gmailPendingStartHistoryID = startHistory
            gmailPendingPageToken = remainingToken
            gmailPendingFinalHistoryID = finalHistoryID
        } else {
            gmailPendingStartHistoryID = nil
            gmailPendingPageToken = nil
            gmailPendingFinalHistoryID = nil
            if let finalHistoryID {
                gmailHistoryID = finalHistoryID
            }
        }
        return collected
    }

    private func pollDriveFeed(sink: (@Sendable (ExternalConnectorEvent) async -> Void)?) async throws -> [ExternalConnectorEvent] {
        guard var cursor = drivePageToken else {
            let start = try await authedJSON(url: config.driveBaseURL.appendingPathComponent("changes/startPageToken"), method: "GET", body: nil)
            drivePageToken = start["startPageToken"] as? String
            return []
        }

        var collected: [ExternalConnectorEvent] = []
        var newStartToken: String? = nil
        var pages = 0

        while pages < Self.maxPollPages {
            var comps = URLComponents(url: config.driveBaseURL.appendingPathComponent("changes"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "pageToken", value: cursor),
                URLQueryItem(name: "fields", value: "nextPageToken,newStartPageToken,changes(fileId,file(name,mimeType,parents,modifiedTime))"),
            ]
            let obj = try await authedJSON(url: comps.url!, method: "GET", body: nil)
            let changes = obj["changes"] as? [[String: Any]] ?? []
            for change in changes {
                guard let fileID = change["fileId"] as? String,
                      let file = change["file"] as? [String: Any],
                      let name = file["name"] as? String else { continue }
                let parents = Set(file["parents"] as? [String] ?? [])
                if !config.watchedDriveFolderIDs.isEmpty && parents.isDisjoint(with: config.watchedDriveFolderIDs) {
                    continue
                }
                let stamp = (file["modifiedTime"] as? String) ?? cursor
                collected.append(ExternalConnectorEvent(
                    kind: .google,
                    subscriptionID: config.subscriptionID,
                    eventKey: "drive:\(fileID):\(stamp)",
                    summary: "Drive 변경: \(name)",
                    untrustedBody: "fileId=\(fileID) name=\(name)",
                    receivedAt: Date()
                ))
            }
            pages += 1
            if let nextPage = obj["nextPageToken"] as? String, !nextPage.isEmpty {
                cursor = nextPage
                continue
            }
            newStartToken = obj["newStartPageToken"] as? String
            break
        }

        for event in collected {
            lastEventAt = event.receivedAt
            if let sink { await sink(event) }
        }
        if let newStartToken {
            drivePageToken = newStartToken
        } else {
            drivePageToken = cursor
        }
        return collected
    }

    public func gmailSearch(query: String, maxResults: Int = 10) async throws -> [GmailMessageSummary] {
        guard !SecretText.containsCredentials(query) else { throw ExternalConnectorError.secretBlocked }
        var comps = URLComponents(url: config.gmailBaseURL.appendingPathComponent("users/me/messages"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "maxResults", value: String(min(max(maxResults, 1), 50)))]
        let obj = try await authedJSON(url: comps.url!, method: "GET", body: nil)
        let list = obj["messages"] as? [[String: Any]] ?? []
        return list.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return GmailMessageSummary(id: id, threadID: row["threadId"] as? String ?? id, snippet: row["snippet"] as? String ?? "")
        }
    }

    public func gmailCreateDraft(to: String, subject: String, body: String) async throws -> String {
        let raw = try buildSafeMIME(to: to, subject: subject, body: body)
        let obj = try await authedJSON(url: config.gmailBaseURL.appendingPathComponent("users/me/drafts"),
                                       method: "POST", body: ["message": ["raw": raw]])
        return obj["id"] as? String ?? ""
    }

    public func driveSearch(query: String) async throws -> [GoogleDriveItem] {
        guard !SecretText.containsCredentials(query) else { throw ExternalConnectorError.secretBlocked }
        var comps = URLComponents(url: config.driveBaseURL.appendingPathComponent("files"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "fields", value: "files(id,name,mimeType)")]
        let obj = try await authedJSON(url: comps.url!, method: "GET", body: nil)
        let files = obj["files"] as? [[String: Any]] ?? []
        return files.compactMap { row in
            guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
            return GoogleDriveItem(id: id, name: name, mimeType: row["mimeType"] as? String ?? "")
        }
    }

    public func docsRead(documentID: String) async throws -> String {
        let safeID = try validateGoogleID(documentID, label: "documentID")
        let obj = try await authedJSON(url: config.docsBaseURL.appendingPathComponent("documents").appendingPathComponent(safeID),
                                       method: "GET", body: nil)
        return SecretText.scrub(obj["title"] as? String ?? "")
    }

    public func gmailSend(to: String, subject: String, body: String, approved: Bool) async throws -> String {
        guard approved else { throw ExternalConnectorError.approvalRequired("gmail_send") }
        let raw = try buildSafeMIME(to: to, subject: subject, body: body)
        let obj = try await authedJSON(url: config.gmailBaseURL.appendingPathComponent("users/me/messages/send"),
                                       method: "POST", body: ["raw": raw])
        return obj["id"] as? String ?? ""
    }

    public func docsEdit(documentID: String, appendText: String, approved: Bool) async throws {
        guard approved else { throw ExternalConnectorError.approvalRequired("docs_edit") }
        let safeID = try validateGoogleID(documentID, label: "documentID")
        guard !SecretText.containsCredentials(appendText) else { throw ExternalConnectorError.secretBlocked }
        let payload: [String: Any] = [
            "requests": [["insertText": ["endOfSegmentLocation": [:], "text": appendText]]],
        ]
        let url = config.docsBaseURL.appendingPathComponent("documents").appendingPathComponent("\(safeID):batchUpdate")
        _ = try await authedJSON(url: url, method: "POST", body: payload)
    }

    public func driveShare(fileID: String, email: String, role: String = "reader", approved: Bool) async throws {
        guard approved else { throw ExternalConnectorError.approvalRequired("drive_share") }
        guard config.scopes.contains(GoogleConnectorConfig.driveWriteScope) else {
            throw ExternalConnectorError.invalidConfiguration("drive_share requires scope \(GoogleConnectorConfig.driveWriteScope)")
        }
        let safeID = try validateGoogleID(fileID, label: "fileID")
        let safeEmail = try validateSingleEmail(email)
        let url = config.driveBaseURL.appendingPathComponent("files").appendingPathComponent(safeID).appendingPathComponent("permissions")
        _ = try await authedJSON(url: url, method: "POST", body: ["type": "user", "role": role, "emailAddress": safeEmail])
    }

    private func validateGoogleID(_ id: String, label: String) throws -> String {
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 128,
              trimmed.unicodeScalars.allSatisfy({
                  ($0.value >= 0x30 && $0.value <= 0x39)
                  || ($0.value >= 0x41 && $0.value <= 0x5A)
                  || ($0.value >= 0x61 && $0.value <= 0x7A)
                  || $0 == "-" || $0 == "_"
              }) else {
            throw ExternalConnectorError.invalidConfiguration("invalid \(label)")
        }
        return trimmed
    }

    private func validateSingleEmail(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 254,
              trimmed.rangeOfCharacter(from: .newlines) == nil,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              !trimmed.contains(","), !trimmed.contains(";"), !trimmed.contains(" "),
              trimmed.split(separator: "@").count == 2 else {
            throw ExternalConnectorError.invalidConfiguration("invalid recipient email")
        }
        return trimmed
    }

    private func buildSafeMIME(to: String, subject: String, body: String) throws -> String {
        let safeTo = try validateSingleEmail(to)
        guard subject.rangeOfCharacter(from: .newlines) == nil,
              subject.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ExternalConnectorError.invalidConfiguration("email subject must not contain newlines or control characters")
        }
        guard !SecretText.containsCredentials(subject + "\n" + body) else {
            throw ExternalConnectorError.secretBlocked
        }
        let mime = "To: \(safeTo)\r\nSubject: \(subject)\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(body)"
        return GooglePKCE.base64URL(Data(mime.utf8))
    }

    public func validAccessToken(now: Date = Date()) async throws -> String {
        if let token = accessToken, now < accessTokenExpiresAt {
            return token
        }
        let refreshToken: String
        switch secrets.readStatus(Self.refreshTokenAccount) {
        case .found(let tok) where !tok.isEmpty: refreshToken = tok
        case .unavailable: throw ExternalConnectorError.keychainUnavailable("google:\(Self.refreshTokenAccount)")
        case .found, .missing, .failed: throw ExternalConnectorError.missingCredential("google:\(Self.refreshTokenAccount)")
        }
        let body = formEncode([
            ("client_id", config.clientID),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ])
        let obj = try await tokenRequest(body: body)
        applyAccessToken(obj, now: now)
        guard let token = accessToken else {
            throw ExternalConnectorError.invalidResponse("missing access_token in OAuth refresh response")
        }
        return token
    }

    private func applyAccessToken(_ obj: [String: Any], now: Date = Date()) {
        if let token = obj["access_token"] as? String, !token.isEmpty {
            accessToken = token
            let expiresIn = (obj["expires_in"] as? NSNumber)?.doubleValue ?? 3600
            accessTokenExpiresAt = now.addingTimeInterval(max(60, expiresIn - 60))
        }
    }

    private func tokenRequest(body: Data) async throws -> [String: Any] {
        var req = URLRequest(url: config.tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (data, http) = try await transport(req)
        guard (200...299).contains(http.statusCode) else {
            throw ExternalConnectorError.httpStatus(http.statusCode, "oauth token")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExternalConnectorError.invalidResponse("oauth token JSON")
        }
        return obj
    }

    private func authedJSON(url: URL, method: String, body: [String: Any]?) async throws -> [String: Any] {
        let token = try await validAccessToken()
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        let (data, http) = try await transport(req)
        guard (200...299).contains(http.statusCode) else {
            throw ExternalConnectorError.httpStatus(http.statusCode, url.lastPathComponent)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExternalConnectorError.invalidResponse(url.lastPathComponent)
        }
        return obj
    }

    private func formEncode(_ pairs: [(String, String)]) -> Data {
        var comps = URLComponents()
        comps.queryItems = pairs.map { URLQueryItem(name: $0.0, value: $0.1) }
        return Data((comps.percentEncodedQuery ?? "").utf8)
    }
}

public final class GoogleOAuthLoopbackListener: @unchecked Sendable {
    private let lock = NSLock()
    private var listenerFD: Int32 = -1
    public private(set) var port: UInt16 = 0
    public let path: String

    public init(path: String = "/oauth/callback") {
        self.path = path.hasPrefix("/") ? path : "/" + path
    }

    deinit { stop() }

    public var redirectURI: String { "http://127.0.0.1:\(port)\(path)" }

    @discardableResult
    public func start() throws -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ExternalConnectorError.invalidConfiguration("failed to open OAuth loopback socket") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard bound == 0, named == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw ExternalConnectorError.invalidConfiguration("failed to bind OAuth loopback listener")
        }
        let assigned = UInt16(bigEndian: actual.sin_port)
        lock.withLock {
            listenerFD = fd
            port = assigned
        }
        return redirectURI
    }

    public func stop() {
        let fd = lock.withLock { () -> Int32 in
            defer { listenerFD = -1 }
            return listenerFD
        }
        if fd >= 0 { close(fd) }
    }

    public func waitForCallback(expectedState: String, timeout: TimeInterval = 120) async throws -> String {
        guard !expectedState.isEmpty else {
            throw ExternalConnectorError.invalidConfiguration("OAuth expectedState must not be empty")
        }
        let fd = lock.withLock { listenerFD }
        guard fd >= 0 else {
            throw ExternalConnectorError.invalidConfiguration("OAuth loopback listener is not started")
        }
        let callbackPath = self.path
        return try await Task.detached(priority: .userInitiated) { [weak self] () throws -> String in
            defer { self?.stop() }
            let deadline = Deadline(seconds: max(0.1, timeout))
            while !deadline.expired {
                if Task.isCancelled { throw CancellationError() }
                let remainingMs = Int32(min(max(deadline.remainingSeconds * 1000, 10), 250))
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&poller, 1, remainingMs)
                if ready <= 0 { continue }
                let conn = accept(fd, nil, nil)
                guard conn >= 0 else { continue }
                defer { close(conn) }
                let headerEndMarker = Data("\r\n\r\n".utf8)
                let readDeadline = Deadline(seconds: 2)
                var requestBytes = Data()
                var chunk = [UInt8](repeating: 0, count: 2048)
                var headerComplete = false
                while requestBytes.count < 8192 && !readDeadline.expired {
                    let pollMs = Int32(min(max(readDeadline.remainingSeconds * 1000, 10), 250))
                    var connPoller = pollfd(fd: conn, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&connPoller, 1, pollMs)
                    if ready == 0 { continue }
                    if ready < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    let n = recv(conn, &chunk, min(chunk.count, 8192 - requestBytes.count), 0)
                    if n > 0 {
                        requestBytes.append(contentsOf: chunk[0..<n])
                        if requestBytes.range(of: headerEndMarker) != nil {
                            headerComplete = true
                            break
                        }
                    } else if n == 0 {
                        break
                    } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                        continue
                    } else {
                        break
                    }
                }
                guard headerComplete else { continue }
                let text = String(decoding: requestBytes, as: UTF8.self)
                let firstLine = text.components(separatedBy: "\r\n").first ?? ""
                let parts = firstLine.split(separator: " ")
                guard parts.count >= 2, parts[0] == "GET",
                      let comps = URLComponents(string: "http://127.0.0.1" + String(parts[1])),
                      comps.path == callbackPath else {
                    let bad = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    _ = bad.withCString { send(conn, $0, strlen($0), 0) }
                    continue
                }
                let items = comps.queryItems ?? []
                let state = items.first { $0.name == "state" }?.value
                let code = items.first { $0.name == "code" }?.value
                guard state == expectedState, let code, !code.isEmpty else {
                    let errBody = "OAuth state or code invalid"
                    let resp = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: \(errBody.utf8.count)\r\nConnection: close\r\n\r\n\(errBody)"
                    _ = resp.withCString { send(conn, $0, strlen($0), 0) }
                    throw ExternalConnectorError.invalidResponse("OAuth callback state mismatch or missing code")
                }
                let okBody = "<html><body>Darvis Google OAuth complete. You may close this tab.</body></html>"
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(okBody.utf8.count)\r\nConnection: close\r\n\r\n\(okBody)"
                _ = resp.withCString { send(conn, $0, strlen($0), 0) }
                return code
            }
            throw ExternalConnectorError.invalidResponse("OAuth callback timed out")
        }.value
    }
}
