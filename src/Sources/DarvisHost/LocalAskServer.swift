import Foundation
import Darwin
import DarvisCore

public final class LocalAskServer: @unchecked Sendable {
    public static let enabledKey = "darvis.localAsk.enabled"
    public static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    public struct Sources: Sendable {
        public var appVersion: String
        public var inbox: @Sendable () async -> AgentInbox.Snapshot?
        public var usage: @Sendable () -> PlanUsageSnapshot?
        public init(appVersion: String, inbox: @escaping @Sendable () async -> AgentInbox.Snapshot?,
                    usage: @escaping @Sendable () -> PlanUsageSnapshot?) {
            self.appVersion = appVersion; self.inbox = inbox; self.usage = usage
        }

        public static var live: Sources {
            Sources(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
                    inbox: {
                        let (enabled, store) = await MainActor.run { (AgentInboxSwitch.isEnabled, AgentInboxSwitch.shared.currentStore) }
                        guard enabled else { return nil }
                        if let store { return await store.snapshot }
                        guard let data = try? Data(contentsOf: AgentInboxStore.defaultFile()) else { return AgentInbox.Snapshot() }
                        return (try? JSONDecoder.inbox.decode(AgentInbox.Snapshot.self, from: data)) ?? AgentInbox.Snapshot()
                    },
                    usage: { UsageBoard.shared.bound ? UsageBoard.shared.snapshot : nil })
        }
    }

    public static let defaultMaxInFlight = 8

    private let client: HostClient
    private let path: String
    private let sources: Sources
    private let maxInFlight: Int
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var source: DispatchSourceRead?
    private var inFlight = 0

    public init(client: HostClient, path: String = LocalAsk.socketPath(), sources: Sources = .live,
                maxInFlight: Int = LocalAskServer.defaultMaxInFlight) {
        self.client = client
        self.path = path
        self.sources = sources
        self.maxInFlight = maxInFlight
    }

    deinit { stop() }

    public func start() throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder, 0o700) == 0 else { throw DarvisError.transport("스크립트 맡기기 폴더 권한 실패") }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw DarvisError.transport("스크립트 맡기기 자리에 다른 파일 있음") }
            unlink(path)
        }
        guard var address = LocalAsk.address(path) else { throw DarvisError.transport("소켓 경로 너무 김") }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw DarvisError.transport("소켓 열기 실패") }
        let previous = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(previous)
        guard bound == 0, chmod(path, 0o600) == 0, listen(listener, 8) == 0 else {
            close(listener); unlink(path)
            throw DarvisError.transport("스크립트 맡기기 열기 실패")
        }
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
        LocalAsk.noSigpipe(listener)
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .global())
        source.setEventHandler { [weak self] in self?.acceptAll(listener) }
        source.setCancelHandler { close(listener) }
        lock.withLock { self.descriptor = listener; self.source = source }
        source.resume()
    }

    public func stop() {
        let source = lock.withLock { () -> DispatchSourceRead? in
            defer { self.source = nil; self.descriptor = -1 }
            return self.source
        }
        guard let source else { return }
        source.cancel()
        unlink(path)
    }

    private func acceptAll(_ listener: Int32) {
        while true {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(connection, &uid, &gid) == 0, uid == getuid() else { close(connection); continue }
            _ = fcntl(connection, F_SETFL, 0)
            guard LocalAsk.noSigpipe(connection) else { close(connection); continue }
            LocalAsk.setTimeouts(connection, seconds: 10)
            let admitted = lock.withLock { () -> Bool in
                guard inFlight < maxInFlight else { return false }
                inFlight += 1
                return true
            }
            Task.detached { [client, sources, weak self] in
                defer {
                    close(connection)
                    if admitted { self?.lock.withLock { self?.inFlight -= 1 } }
                }
                guard let request = LocalAsk.readFrame(connection) else { return }
                let reply = admitted ? await Self.handle(request, client: client, sources: sources)
                                     : Self.busyReply(request, app: sources.appVersion)
                _ = LocalAsk.writeAll(connection, LocalAsk.frame(reply))
            }
        }
    }

    static func isVersioned(_ data: Data) -> Bool {
        struct Probe: Decodable { var v: Int? }
        return (try? JSONDecoder().decode(Probe.self, from: data))?.v != nil
    }

    static func busyReply(_ data: Data, app: String) -> Data {
        if isVersioned(data) {
            return encode(LocalAsk.Response(app: app, error: LocalAsk.Failure(.busy, "Darvis가 다른 스크립트 요청을 처리 중이에요")))
        }
        return (try? JSONEncoder().encode(LocalAsk.Reply(error: "Darvis가 바빠요 · 잠시 뒤 다시"))) ?? Data()
    }

    static func encode(_ response: LocalAsk.Response) -> Data { (try? LocalAsk.wireEncoder.encode(response)) ?? Data() }

    public static func handle(_ data: Data, client: HostClient, sources: Sources) async -> Data {
        guard isVersioned(data) else { return await handleV1(data, client: client) }
        let app = sources.appVersion
        func failure(_ code: LocalAsk.ErrorCode, _ message: String) -> Data {
            encode(LocalAsk.Response(app: app, error: LocalAsk.Failure(code, message)))
        }
        guard let request = try? LocalAsk.wireDecoder.decode(LocalAsk.Request.self, from: data) else {
            return failure(.badInput, "요청 모양이 맞지 않아요")
        }
        guard request.v == LocalAsk.protocolVersion else {
            return failure(.incompatibleVersion, "프로토콜이 달라요 · 앱 \(LocalAsk.protocolVersion), darvis-ask \(request.v)")
        }
        guard let verb = LocalAsk.Verb(rawValue: request.verb) else {
            return failure(.incompatibleVersion, "이 Darvis 앱은 \(request.verb.prefix(40)) 명령을 몰라요")
        }
        do {
            let payload: LocalAsk.Payload
            switch verb {
            case .ask:
                let words = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty, words.utf8.count <= LocalAsk.maxAskBytes else {
                    return failure(.badInput, "말이 비었거나 너무 길어요 · \(LocalAsk.maxAskBytes)바이트까지")
                }
                guard FastIntent.match(words) == nil else {
                    return failure(.refused, "바로 하는 명령(아이디어 저장, 볼륨, 앱 새 창)은 스크립트로 못 맡겨요")
                }
                let record = try await client.submit(TaskRequest(kind: .conversation, prompt: words, target: "Darvis"), standingRules: false)
                await client.noteLocalAsk(record.id)
                payload = LocalAsk.Payload(task: taskState(record))
            case .task:
                guard let id = request.id else { return failure(.badInput, "작업 id가 없어요") }
                guard let record = await client.localAskRecords().first(where: { $0.id == id }), record.kind == .conversation,
                      await client.isLocalAsk(id) else {
                    return failure(.refused, "이 소켓으로 맡긴 작업 중에 그 id가 없어요 (앱을 다시 켜면 지난 id는 못 읽어요)")
                }
                payload = LocalAsk.Payload(task: taskState(record))
            case .status:
                payload = LocalAsk.Payload(status: LocalAsk.AppStatus(app: app, inbox: await sources.inbox() != nil,
                                                                      usage: sources.usage() != nil))
            case .tasks:
                let limit = request.limit ?? LocalAsk.defaultTaskLimit
                guard (1...LocalAsk.maxTaskLimit).contains(limit) else {
                    return failure(.badInput, "limit은 1–\(LocalAsk.maxTaskLimit)")
                }
                let records = await client.localAskRecords().sorted { $0.updatedAt > $1.updatedAt }.prefix(limit)
                payload = LocalAsk.Payload(tasks: LocalAsk.TaskList(tasks: records.map(LocalAsk.TaskSummary.init)))
            case .inbox:
                payload = LocalAsk.Payload(inbox: LocalAsk.InboxResult(snapshot: await sources.inbox(), now: Date()))
            case .usage:
                payload = LocalAsk.Payload(usage: LocalAsk.UsageResult(snapshot: sources.usage(), now: Date()))
            }
            return sized(encode(LocalAsk.Response(app: app, result: payload)), app: app)
        } catch DarvisError.invalidRequest {
            return failure(.badInput, DarvisError.invalidRequest.errorDescription ?? "입력 확인")
        } catch {
            return failure(.refused, (error as? LocalizedError)?.errorDescription ?? "요청을 처리하지 못했어요")
        }
    }

    package static func sized(_ reply: Data, app: String, limit: Int = LocalAsk.maxReplyBytes) -> Data {
        guard reply.count > limit else { return reply }
        return encode(LocalAsk.Response(app: app, error: LocalAsk.Failure(.refused, "답이 너무 커요 (\(reply.count)바이트) · tasks --limit을 줄여요")))
    }

    static func taskState(_ record: TaskRecord) -> LocalAsk.TaskState {
        LocalAsk.TaskState(id: record.id, status: record.status, result: record.status == .completed ? record.result : nil,
                           error: record.status == .completed ? nil : record.error)
    }

    package static func handleV1(_ data: Data, client: HostClient) async -> Data {
        let reply: LocalAsk.Reply
        do {
            switch try JSONDecoder().decode(LocalAsk.Call.self, from: data) {
            case .ask(let text):
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty, words.utf8.count <= LocalAsk.maxAskBytes else { throw DarvisError.invalidRequest }
                guard FastIntent.match(words) == nil else { throw DarvisError.unsupported("바로 하는 명령은 스크립트로 못 맡김 · Darvis에서 직접") }
                let record = try await client.submit(TaskRequest(kind: .conversation, prompt: words, target: "Darvis"), standingRules: false)
                await client.noteLocalAsk(record.id)
                reply = Self.reply(record)
            case .status(let id):
                guard let record = await client.localAskRecords().first(where: { $0.id == id }), record.kind == .conversation,
                      await client.isLocalAsk(id) else { throw DarvisError.missingTask }
                reply = Self.reply(record)
            }
        } catch {
            reply = LocalAsk.Reply(error: (error as? LocalizedError)?.errorDescription ?? "요청을 처리하지 못했어요")
        }
        return (try? JSONEncoder().encode(reply)) ?? Data()
    }

    static func reply(_ record: TaskRecord) -> LocalAsk.Reply {
        LocalAsk.Reply(id: record.id, status: record.status, result: record.status == .completed ? record.result : nil,
                       error: record.status == .completed ? nil : record.error)
    }
}

@MainActor public final class LocalAskSwitch {
    public static let shared = LocalAskSwitch()
    private var client: HostClient?
    private var server: LocalAskServer?
    public private(set) var failure: String?

    public func bind(_ client: HostClient) {
        self.client = client
        apply()
    }

    public var isOpen: Bool { server != nil }

    public func apply() {
        guard LocalAskServer.isEnabled, let client else {
            server?.stop(); server = nil; failure = nil
            return
        }
        guard server == nil else { return }
        let next = LocalAskServer(client: client)
        do { try next.start(); server = next; failure = nil } catch { failure = (error as? LocalizedError)?.errorDescription }
    }
}
