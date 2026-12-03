import Foundation
import OSLog
import Security

public enum AgentProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude, chatGPT = "chatgpt", grok
    public var id: String { rawValue }

    public var title: String {
        switch self { case .claude: "Claude"; case .chatGPT: "ChatGPT"; case .grok: "Grok" }
    }
    public var company: String {
        switch self { case .claude: "Anthropic"; case .chatGPT: "OpenAI"; case .grok: "xAI" }
    }
    public var keyPage: URL {
        switch self {
        case .claude: URL(string: "https://console.anthropic.com/settings/keys")!
        case .chatGPT: URL(string: "https://platform.openai.com/api-keys")!
        case .grok: URL(string: "https://console.x.ai")!
        }
    }
    public var keyAccount: String {
        switch self { case .claude: "anthropic"; case .chatGPT: "openai"; case .grok: "xai" }
    }

    public var usage: String {
        switch self {
        case .claude: "Darvis 대화·코딩은 Claude 구독(Claude Code)"
        case .chatGPT: "이 키로 위에서 ChatGPT와 바로 이야기하고, 외부 목소리(OpenAI)도 이 키를 써요."
        case .grok: "이 키로 위에서 Grok과 바로 이야기하고, 외부 목소리(xAI)도 이 키를 써요."
        }
    }

    public var keyPrefix: String {
        switch self { case .claude: "sk-ant-"; case .chatGPT: "sk-"; case .grok: "xai-" }
    }

    public static func owner(ofKey key: String) -> AgentProvider? {
        if key.hasPrefix(AgentProvider.claude.keyPrefix) { return .claude }
        if key.hasPrefix(AgentProvider.grok.keyPrefix) { return .grok }
        if key.hasPrefix(AgentProvider.chatGPT.keyPrefix) { return .chatGPT }
        return nil
    }

    public var pingRequestHost: String {
        switch self { case .claude: "api.anthropic.com"; case .chatGPT: "api.openai.com"; case .grok: "api.x.ai" }
    }

    public func pingRequest(key: APIKey) -> URLRequest {
        let url: URL
        switch self {
        case .claude: url = URL(string: "https://api.anthropic.com/v1/models?limit=1")!
        case .chatGPT: url = URL(string: "https://api.openai.com/v1/models")!
        case .grok: url = URL(string: "https://api.x.ai/v1/models")!
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        switch self {
        case .claude:
            request.setValue(key.reveal(), forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .chatGPT, .grok:
            request.setValue("Bearer \(key.reveal())", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

public struct APIKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String

    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        value = trimmed
    }

    public func reveal() -> String { value }
    public var count: Int { value.count }

    public var masked: String {
        let prefix = AgentProvider.owner(ofKey: value).map { String(value.prefix($0.keyPrefix.count)) } ?? ""
        guard value.count >= 16 else { return prefix + "••••" }
        return prefix + "…" + String(value.suffix(4))
    }

    public var description: String { masked }
    public var debugDescription: String { "APIKey(\(masked))" }
    public var customMirror: Mirror { Mirror(self, children: ["masked": masked]) }
}

public enum AgentConnectError: Error, Equatable, Sendable, LocalizedError {
    case empty
    case malformed
    case wrongProvider(AgentProvider)
    case badKey
    case noAccess
    case rateLimited(retryAfter: Int?)
    case offline
    case timedOut
    case service(Int)
    case unexpected(Int)
    case keychainLocked
    case keychain(OSStatus)
    case noModel
    case unreadableReply

    public var errorDescription: String? { title }

    public var title: String {
        switch self {
        case .empty: "키를 붙여 넣어 주세요."
        case .malformed: "API 키 모양이 아니에요."
        case .wrongProvider(let owner): "\(owner.title) 키 같아요."
        case .badKey: "키가 맞지 않아요."
        case .noAccess: "이 키로는 모델을 쓸 수 없어요."
        case .rateLimited: "요청이 너무 많대요."
        case .offline: "인터넷에 연결되어 있지 않아요."
        case .timedOut: "응답이 너무 늦어요."
        case .service(let code): "서비스가 잠시 아파요 (\(code))."
        case .unexpected(let code): "예상하지 못한 답이에요 (\(code))."
        case .keychainLocked: "키체인이 잠겨 있어요."
        case .keychain(let status): "키체인에 저장하지 못했어요 (\(status))."
        case .noModel: "이 키로 쓸 수 있는 대화 모델이 없어요."
        case .unreadableReply: "답을 읽지 못했어요."
        }
    }

    public func advice(for provider: AgentProvider) -> String {
        switch self {
        case .empty: "\(provider.company) 콘솔에서 키를 복사해 오세요."
        case .malformed: "공백이나 줄바꿈 없이 키 전체를 붙여 넣어 주세요."
        case .wrongProvider(let owner): "\(provider.title) 키는 \(provider.keyPrefix)로 시작해요. 이 키는 \(owner.title)에서 연결하세요."
        case .badKey: "\(provider.company) 콘솔에서 키를 새로 만들어 붙여 넣어 주세요."
        case .noAccess: "결제 정보나 프로젝트 권한을 확인한 뒤 다시 시도해 주세요."
        case .rateLimited(let after): after.map { "\($0)초 뒤에 다시 시도해 주세요." } ?? "잠시 뒤에 다시 시도해 주세요."
        case .offline: "Wi‑Fi를 확인하고 다시 시도해 주세요."
        case .timedOut: "네트워크가 느려요. 잠시 뒤에 다시 시도해 주세요."
        case .service: "\(provider.company) 쪽 문제예요. 잠시 뒤에 다시 시도해 주세요."
        case .unexpected: "잠시 뒤에 다시 시도하고, 계속되면 키를 새로 만들어 주세요."
        case .keychainLocked: "Mac 잠금을 풀고 다시 시도해 주세요. 키는 저장하지 않았어요."
        case .keychain: "키는 저장하지 않았어요. 다시 시도해 주세요."
        case .noModel: provider == .chatGPT
            ? "Darvis는 채팅 모델(gpt-4o, gpt-4.1, gpt-5 등)로 말해요. OpenAI 콘솔에서 이 프로젝트의 모델 권한을 확인해 주세요."
            : "\(provider.company) 콘솔에서 모델 권한을 확인해 주세요."
        case .unreadableReply: "잠시 뒤에 다시 말을 걸어 주세요."
        }
    }

    public var retryable: Bool {
        switch self {
        case .rateLimited, .offline, .timedOut, .service, .unexpected, .keychainLocked, .keychain, .unreadableReply: true
        case .empty, .malformed, .wrongProvider, .badKey, .noAccess, .noModel: false
        }
    }

    public var needsNewKey: Bool { !retryable }
}

public enum AgentPingResponse: Equatable, Sendable {
    case http(Int, retryAfter: Int?)
    case network(URLError.Code)
}

public enum AgentConnectionResult {
    public static func map(_ response: AgentPingResponse) -> Result<Void, AgentConnectError> {
        switch response {
        case .http(let code, let retryAfter):
            switch code {
            case 200..<300: return .success(())
            case 401: return .failure(.badKey)
            case 403: return .failure(.noAccess)
            case 429: return .failure(.rateLimited(retryAfter: retryAfter))
            case 500..<600: return .failure(.service(code))
            default: return .failure(.unexpected(code))
            }
        case .network(let code):
            return .failure(code == .timedOut ? .timedOut : .offline)
        }
    }
}

public protocol AgentPingTransport: Sendable {
    func exchange(_ request: URLRequest) async -> (AgentPingResponse, Data)
    func exchange(_ request: URLRequest, admittedBy gate: AgentSendGate) async -> (AgentPingResponse, Data)?
}

public protocol AgentSendGate: Sendable {
    func admit(_ start: () -> Void) -> Bool
}

extension AgentPingTransport {
    public func send(_ request: URLRequest) async -> AgentPingResponse { await exchange(request).0 }

    public func exchange(_ request: URLRequest, admittedBy gate: AgentSendGate) async -> (AgentPingResponse, Data)? {
        guard gate.admit({}) else { return nil }
        return await exchange(request)
    }
}

public struct URLSessionPingTransport: AgentPingTransport {
    private let session: URLSession
    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }
    public func exchange(_ request: URLRequest) async -> (AgentPingResponse, Data) {
        do {
            let (data, response) = try await session.data(for: request)
            return Self.answer(data, response)
        } catch let error as URLError {
            return (.network(error.code), Data())
        } catch {
            return (.network(.unknown), Data())
        }
    }

    public func exchange(_ request: URLRequest, admittedBy gate: AgentSendGate) async -> (AgentPingResponse, Data)? {
        let started = StartedTask()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<(AgentPingResponse, Data)?, Never>) in
                let admitted = gate.admit {
                    started.resume(session.dataTask(with: request) { data, response, error in
                        if let error = error as? URLError { done.resume(returning: (.network(error.code), Data())) }
                        else if error != nil { done.resume(returning: (.network(.unknown), Data())) }
                        else { done.resume(returning: Self.answer(data ?? Data(), response)) }
                    })
                }
                if !admitted { done.resume(returning: nil) }
            }
        } onCancel: { started.cancel() }
    }

    private static func answer(_ data: Data, _ response: URLResponse?) -> (AgentPingResponse, Data) {
        guard let http = response as? HTTPURLResponse else { return (.http(0, retryAfter: nil), Data()) }
        let after = (http.value(forHTTPHeaderField: "retry-after")).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return (.http(http.statusCode, retryAfter: after), data.prefix(1_000_000))
    }
}

private final class StartedTask: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false
    func resume(_ task: URLSessionDataTask) {
        let cancel = lock.withLock { () -> Bool in self.task = task; return cancelled }
        task.resume()
        if cancel { task.cancel() }
    }
    func cancel() {
        let task = lock.withLock { () -> URLSessionDataTask? in cancelled = true; return self.task }
        task?.cancel()
    }
}

public struct MockPingTransport: AgentPingTransport {
    public let delay: Duration
    public init(delay: Duration = .milliseconds(1_100)) { self.delay = delay }
    public func exchange(_ request: URLRequest) async -> (AgentPingResponse, Data) {
        try? await Task.sleep(for: delay)
        let header = request.value(forHTTPHeaderField: "x-api-key") ?? request.value(forHTTPHeaderField: "Authorization") ?? ""
        if header.contains("mock-401") { return (.http(401, retryAfter: nil), Data()) }
        if header.contains("mock-403") { return (.http(403, retryAfter: nil), Data()) }
        if header.contains("mock-429") { return (.http(429, retryAfter: 20), Data()) }
        if header.contains("mock-500") { return (.http(503, retryAfter: nil), Data()) }
        if header.contains("mock-offline") { return (.network(.notConnectedToInternet), Data()) }
        guard let host = request.url?.host, let provider = AgentProvider.allCases.first(where: { $0.pingRequestHost == host }) else {
            return (.http(404, retryAfter: nil), Data())
        }
        if request.httpMethod == "GET" {
            return (.http(200, retryAfter: nil), Data(#"{"data":[{"id":"mock-\#(provider.rawValue)-model"}]}"#.utf8))
        }
        let reply = "안녕하세요, \(provider.title)예요. 테스트 모드라 미리 정해 둔 답이에요."
        return (.http(200, retryAfter: nil), AgentChat.mockBody(provider, reply: reply))
    }
}

public protocol AgentKeyStore: Sendable {
    func save(_ key: APIKey, for provider: AgentProvider) throws(AgentConnectError)
    func read(_ provider: AgentProvider) throws(AgentConnectError) -> APIKey?
    func delete(_ provider: AgentProvider) throws(AgentConnectError)
}

public enum ProviderKeys {
    public static var service: String { DarvisProfile.keychainService("app.darvis.cloud-voice") }
    public static func savedKey(_ account: String) -> String { "darvis.cloudVoice.\(account).hasKey" }
}

public struct KeychainAgentKeyStore: AgentKeyStore {
    public let service: String
    private let items: GenericPasswords

    public init(service: String = ProviderKeys.service) {
        self.service = service
        items = GenericPasswords(service: service, writes: .quiet)
    }
    package init(service: String, switch toggle: InteractionSwitch?, calls: KeychainCalls = .system) {
        self.service = service
        items = GenericPasswords(service: service, writes: .quiet, switch: toggle, calls: calls)
    }

    public func queries(_ provider: AgentProvider) -> (read: [String: Any], delete: [String: Any], add: [String: Any]) {
        let queries = items.queries(provider.keyAccount)
        return (queries.read, queries.match, queries.add)
    }

    public func save(_ key: APIKey, for provider: AgentProvider) throws(AgentConnectError) {
        try Self.check(items.save(Data(key.reveal().utf8), account: provider.keyAccount), allowMissing: false)
    }

    public func read(_ provider: AgentProvider) throws(AgentConnectError) -> APIKey? {
        let read = items.read(provider.keyAccount)
        switch read.outcome {
        case .found:
            guard let item = read.data, let text = String(data: item, encoding: .utf8) else { return nil }
            return APIKey(text)
        case .missing: return nil
        case .unavailable:
            KeychainAccess.noteUnavailable("agent-key.\(provider.rawValue)", status: read.status)
            throw .keychainLocked
        case .failed: throw .keychain(read.status)
        }
    }

    public func delete(_ provider: AgentProvider) throws(AgentConnectError) {
        try Self.check(items.delete(provider.keyAccount), allowMissing: true)
    }

    private static func check(_ status: OSStatus, allowMissing: Bool) throws(AgentConnectError) {
        if status == errSecSuccess || (allowMissing && status == errSecItemNotFound) { return }
        if KeychainAccess.outcome(status) == .unavailable { throw .keychainLocked }
        throw .keychain(status)
    }
}

public final class MemoryAgentKeyStore: AgentKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [AgentProvider: APIKey] = [:]
    public init() {}
    public func save(_ key: APIKey, for provider: AgentProvider) throws(AgentConnectError) {
        lock.lock(); defer { lock.unlock() }
        keys[provider] = key
    }
    public func read(_ provider: AgentProvider) throws(AgentConnectError) -> APIKey? {
        lock.lock(); defer { lock.unlock() }
        return keys[provider]
    }
    public func delete(_ provider: AgentProvider) throws(AgentConnectError) {
        lock.lock(); defer { lock.unlock() }
        keys[provider] = nil
    }
}

public enum AgentConnectPhase: Equatable, Sendable {
    case idle
    case enteringKey
    case testing
    case connected(masked: String)
    case failed(AgentConnectError)

    public var isBusy: Bool { self == .testing }
}

public enum AgentConnectEvent: Equatable, Sendable {
    case begin
    case submit
    case rejected(AgentConnectError)
    case succeeded(masked: String)
    case failed(AgentConnectError)
    case retry
    case editKey
    case cancel
    case disconnected
    case restored(masked: String)
}

public struct AgentConnectFlow: Equatable, Sendable {
    public private(set) var phase: AgentConnectPhase = .idle
    public init(phase: AgentConnectPhase = .idle) { self.phase = phase }

    @discardableResult
    public mutating func send(_ event: AgentConnectEvent) -> Bool {
        let next: AgentConnectPhase?
        switch (phase, event) {
        case (.idle, .begin), (.failed, .editKey), (.connected, .editKey): next = .enteringKey
        case (.idle, .restored(let masked)): next = .connected(masked: masked)
        case (.enteringKey, .submit): next = .testing
        case (.enteringKey, .rejected(let error)): next = .failed(error)
        case (.failed(let error), .retry) where error.retryable: next = .testing
        case (.connected, .retry): next = .testing
        case (.testing, .succeeded(let masked)): next = .connected(masked: masked)
        case (.testing, .failed(let error)): next = .failed(error)
        case (.enteringKey, .cancel), (.failed, .cancel), (.connected, .disconnected): next = .idle
        default: next = nil
        }
        guard let next else { return false }
        phase = next
        return true
    }
}

public enum AgentKeyCheck {
    public static func validate(_ text: String, for provider: AgentProvider) -> Result<APIKey, AgentConnectError> {
        guard let key = APIKey(text) else { return .failure(.empty) }
        let raw = key.reveal()
        guard raw.count >= 20, raw.count <= 512, !raw.contains(where: { $0.isWhitespace || $0.isNewline }),
              raw.allSatisfy({ $0.isASCII && !$0.isASCIIControl }) else { return .failure(.malformed) }
        if let owner = AgentProvider.owner(ofKey: raw), owner != provider { return .failure(.wrongProvider(owner)) }
        return .success(key)
    }
}

private extension Character { var isASCIIControl: Bool { asciiValue.map { $0 < 0x20 || $0 == 0x7F } ?? false } }

public enum AgentConnectMode {
    public static let mockEnvironment = "DARVIS_AGENT_CONNECT_MOCK"
    public static let mockFlag = "--agent-connect-mock"
    public static var isMock: Bool {
        ProcessInfo.processInfo.environment[mockEnvironment] == "1" || CommandLine.arguments.contains(mockFlag)
    }
    public static func modelKey(_ provider: AgentProvider) -> String { "darvis.agentConnect.\(provider.rawValue).model" }
    public static let soundKey = "darvis.agentConnect.sound"
}

enum AgentConnectLog {
    static let logger = Logger(subsystem: "app.darvis", category: "AgentConnect")
}

@MainActor public final class AgentConnector {
    public let provider: AgentProvider
    public private(set) var flow = AgentConnectFlow()
    private let store: AgentKeyStore
    private let transport: AgentPingTransport
    private let defaults: UserDefaults
    private var pending: APIKey?
    private var work: Task<Void, Never>?
    public var onChange: ((AgentConnectPhase) -> Void)?

    public init(provider: AgentProvider, store: AgentKeyStore, transport: AgentPingTransport, defaults: UserDefaults = .standard) {
        self.provider = provider
        self.store = store
        self.transport = transport
        self.defaults = defaults
    }

    public var phase: AgentConnectPhase { flow.phase }

    public func restore() {
        guard defaults.bool(forKey: ProviderKeys.savedKey(provider.keyAccount)) else { return }
        do {
            if let key = try store.read(provider) { apply(.restored(masked: key.masked)) }
            else { defaults.removeObject(forKey: ProviderKeys.savedKey(provider.keyAccount)) }
        } catch {
            apply(.restored(masked: provider.keyPrefix + "••••"))
        }
    }

    public func begin() { apply(.begin) }
    public func cancel() { work?.cancel(); work = nil; pending = nil; apply(.cancel) }
    public func editKey() { pending = nil; apply(.editKey) }

    @discardableResult public func submit(_ text: String) -> Task<Void, Never>? {
        switch AgentKeyCheck.validate(text, for: provider) {
        case .failure(let error):
            apply(.rejected(error))
            return nil
        case .success(let key):
            guard apply(.submit) else { return nil }
            pending = key
            return start(key)
        }
    }

    @discardableResult public func retry() -> Task<Void, Never>? {
        var key = pending
        if case .connected = phase {
            do { key = try store.read(provider) } catch {
                guard apply(.retry) else { return nil }
                apply(.failed(error))
                return nil
            }
        }
        guard let key else { apply(.editKey); return nil }
        guard apply(.retry) else { return nil }
        pending = key
        return start(key)
    }

    public func disconnect() throws(AgentConnectError) {
        try store.delete(provider)
        defaults.removeObject(forKey: ProviderKeys.savedKey(provider.keyAccount))
        defaults.removeObject(forKey: AgentConnectMode.modelKey(provider))
        pending = nil
        apply(.disconnected)
        AgentConnectLog.logger.notice("\(self.provider.rawValue, privacy: .public) disconnected")
    }

    public var model: String? { defaults.string(forKey: AgentConnectMode.modelKey(provider)) }

    private func start(_ key: APIKey) -> Task<Void, Never> {
        work?.cancel()
        let request = provider.pingRequest(key: key)
        let transport = transport
        let task = Task { @MainActor [weak self] in
            let (response, data) = await transport.exchange(request)
            guard let self, !Task.isCancelled, self.phase == .testing else { return }
            if case .success = AgentConnectionResult.map(response) {
                if let model = AgentChat.pickModel(self.provider, fromList: data) {
                    self.defaults.set(model, forKey: AgentConnectMode.modelKey(self.provider))
                } else {
                    self.defaults.removeObject(forKey: AgentConnectMode.modelKey(self.provider))
                }
            }
            self.finish(response, key: key)
        }
        work = task
        return task
    }

    private func finish(_ response: AgentPingResponse, key: APIKey) {
        switch AgentConnectionResult.map(response) {
        case .success:
            do {
                try store.save(key, for: provider)
                defaults.set(true, forKey: ProviderKeys.savedKey(provider.keyAccount))
                pending = nil
                apply(.succeeded(masked: key.masked))
                AgentConnectLog.logger.notice("\(self.provider.rawValue, privacy: .public) connected")
            } catch {
                apply(.failed(error))
                AgentConnectLog.logger.notice("\(self.provider.rawValue, privacy: .public) keychain save failed")
            }
        case .failure(let error):
            apply(.failed(error))
            AgentConnectLog.logger.notice("\(self.provider.rawValue, privacy: .public) ping failed: \(String(describing: error), privacy: .public)")
        }
    }

    @discardableResult private func apply(_ event: AgentConnectEvent) -> Bool {
        guard flow.send(event) else { return false }
        onChange?(flow.phase)
        return true
    }
}
