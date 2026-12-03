import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

private actor BotReferenceTransport {
    let support: Bool?
    private(set) var calls: [HostCall] = []
    init(support: Bool?) { self.support = support }
    func send(_ bytes: Data) throws -> Data {
        let call = try JSONDecoder().decode(HostCall.self, from: bytes)
        calls.append(call)
        let reply: HostReply
        switch call {
        case .info:
            reply = .info(HostInfo(name: "test", projectPath: nil, supportsConversation: true, supportsBotReference: support))
        case .submit(let request), .submitCodex(let request):
            var record = TaskRecord(requestID: request.requestID, kind: request.kind, title: request.prompt,
                                    prompt: request.prompt, target: request.target)
            record.botReference = request.botReference
            reply = .task(record)
        default: throw CheckError.failed("unexpected transport call")
        }
        return try JSONEncoder().encode(reply)
    }
}

func botReferenceCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bot-reference-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try TaskStore(directory: root)
    let reference = BotReference(namespace: UUID(), botID: UUID())
    var request = TaskRequest(kind: .conversation, prompt: "reference check", target: "Darvis")
    request.botReference = reference
    let first = try await store.submit(request)
    let replay = try await store.submit(request)
    try require(first.id == replay.id && first.botReference == reference, "same reference replays the same task")
    for changed in [BotReference(namespace: reference.namespace, botID: UUID()),
                    BotReference(namespace: UUID(), botID: reference.botID), nil] {
        var conflict = request
        conflict.botReference = changed
        do {
            _ = try await store.submit(conflict)
            throw CheckError.failed("changed reference replay accepted")
        } catch DarvisError.replayConflict {}
    }
    var legacy = TaskRequest(kind: .conversation, prompt: "legacy")
    let legacyRecord = try await store.submit(legacy)
    legacy.botReference = reference
    do {
        _ = try await store.submit(legacy)
        throw CheckError.failed("nil to reference replay accepted")
    } catch DarvisError.replayConflict {}
    var child = TaskRequest(kind: .conversation, prompt: "child", parentTaskID: first.id)
    do {
        _ = try await store.submit(child)
        throw CheckError.failed("different parent reference accepted")
    } catch DarvisError.invalidRequest {}
    child.botReference = reference
    let accepted = try await store.submit(child)
    try require(accepted.botReference == reference, "matching parent reference accepted")
    var legacyChild = TaskRequest(kind: .conversation, prompt: "legacy child", parentTaskID: legacyRecord.id)
    legacyChild.botReference = reference
    do {
        _ = try await store.submit(legacyChild)
        throw CheckError.failed("legacy parent reference changed")
    } catch DarvisError.invalidRequest {}
    legacyChild.botReference = nil
    _ = try await store.submit(legacyChild)
    let reopened = try TaskStore(directory: root)
    let restored = await reopened.get(first.id)
    try require(restored?.botReference == reference, "reopened store preserves reference")
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    var requestJSON = try JSONSerialization.jsonObject(with: encoder.encode(request)) as! [String: Any]
    requestJSON.removeValue(forKey: "botReference")
    let oldRequest = try decoder.decode(TaskRequest.self, from: JSONSerialization.data(withJSONObject: requestJSON))
    var expectedRequest = request; expectedRequest.botReference = nil
    try require(oldRequest == expectedRequest, "legacy request has unchanged semantics")
    var recordJSON = try JSONSerialization.jsonObject(with: encoder.encode(first)) as! [String: Any]
    recordJSON.removeValue(forKey: "botReference")
    let oldRecord = try decoder.decode(TaskRecord.self, from: JSONSerialization.data(withJSONObject: recordJSON))
    var expectedRecord = first; expectedRecord.botReference = nil
    try require(oldRecord == expectedRecord, "legacy record has unchanged semantics")
    let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
    for support in ([nil, false] as [Bool?]) {
        for codex in [false, true] {
            let probe = BotReferenceTransport(support: support)
            let client = RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await probe.send(bytes) })
            do {
                _ = try await (codex ? client.submitCodex(request) : client.submit(request))
                throw CheckError.failed("unsupported reference submitted")
            } catch DarvisError.unsupported {}
            let calls = await probe.calls
            try require(calls.count == 1, "unsupported request has one info call")
            guard case .info = calls[0] else { throw CheckError.failed("unsupported request reached submit") }
        }
    }
    for codex in [false, true] {
        let probe = BotReferenceTransport(support: true)
        let client = RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await probe.send(bytes) })
        let result = try await (codex ? client.submitCodex(request) : client.submit(request))
        try require(result.botReference == reference, "serialized supported request and reply preserve reference")
        let calls = await probe.calls
        try require(calls.count == 2, "supported request checks info before submit")
    }
    let legacyProbe = BotReferenceTransport(support: nil)
    let legacyClient = RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await legacyProbe.send(bytes) })
    _ = try await legacyClient.submitCodex(oldRequest)
    let legacyCalls = await legacyProbe.calls
    try require(legacyCalls.count == 1, "nil reference keeps legacy transport behavior")
    try await botReferenceIngressCheck()
    try await botReferenceHostCheck()
    print("bot reference: PASS")
}

private actor BotReferenceConversation {
    private(set) var contexts: [[ConversationMessage]] = []
    func reply(_ prompt: String, context: [ConversationMessage]) -> String {
        contexts.append(context)
        return "응답: " + prompt
    }
}

private func botReferenceHostCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bot-host-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try TaskStore(directory: root)
    let conversation = BotReferenceConversation()
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [],
                          conversation: .init { prompt, context, _, _ in
                              await conversation.reply(prompt, context: context)
                          }, approvalDirectory: root)
    let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
    let client = RemoteClient(endpoint: endpoint, transport: { bytes, _ in
        try await HostRPC.handle(bytes, client: host)
    })
    let reference = BotReference(namespace: UUID(), botID: UUID())
    var request = TaskRequest(kind: .conversation, prompt: "처음 요청", target: "Darvis")
    request.botReference = reference
    let first = try await client.submit(request)
    let completed = try await SelfTest.conversationResult(store, host: host, id: first.id)
    try require(completed.status == .completed && completed.botReference == reference,
                "real host RPC stores and completes the referenced request")
    let followID = UUID()
    let follow = try await client.followUp(first.id, text: "이어서 요청", requestID: followID)
    let followed = try await SelfTest.conversationResult(store, host: host, id: follow.id)
    try require(followed.status == .completed && followed.parentTaskID == first.id && followed.botReference == reference,
                "real host RPC follow-up inherits its parent's bot reference")
    let replay = try await client.followUp(first.id, text: "이어서 요청", requestID: followID)
    try require(replay.id == follow.id && replay.botReference == reference,
                "real host RPC follow-up replay returns the existing child")
    var conflict = request
    conflict.botReference = BotReference(namespace: reference.namespace, botID: UUID())
    do {
        _ = try await client.submit(conflict)
        throw CheckError.failed("real host accepted a changed bot replay")
    } catch DarvisError.transport {}
    let records = try await client.listTasks()
    let contexts = await conversation.contexts
    try require(records.count == 2 && records.allSatisfy { $0.botReference == reference }
                && contexts.count == 2 && contexts[1].map(\.text) == ["처음 요청", "응답: 처음 요청"],
                "host listing preserves identity and replays never invoke the responder again")
    let reopened = try TaskStore(directory: root)
    let restored = await reopened.get(follow.id)
    try require(restored?.botReference == reference && restored?.parentTaskID == first.id,
                "host-created follow-up keeps identity after reopening the store")
}

@MainActor
private final class BotReferenceIngressClient: DarvisClient {
    var request: TaskRequest?
    func listTasks() async throws -> [TaskRecord] { [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        self.request = request
        var record = TaskRecord(requestID: request.requestID, kind: request.kind, title: "test", prompt: request.prompt, target: request.target)
        record.botReference = request.botReference
        return record
    }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.invalidRequest }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord { throw DarvisError.invalidRequest }
}

@MainActor
private func botReferenceIngressCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bot-ingress-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let client = BotReferenceIngressClient()
    let model = DarvisViewModel(client: client)
    try model.callJobs.configurePersistence(directory: root)
    let profile = BotProfile(name: "reference research", role: .research)
    try model.callJobs.saveBotProfile(profile)
    model.selectedCallBotID = profile.id
    model.isConnected = true
    guard let id = model.launchCallJob("부산 날씨 알려줘") else { throw CheckError.failed("ingress job refused") }
    for _ in 0..<100 {
        if client.request != nil { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    guard let namespace = model.callJobs.namespace, let assignment = model.callJobs.job(id)?.botAssignment else {
        throw CheckError.failed("ingress assignment missing")
    }
    try require(assignment.botID == profile.id && client.request?.botReference == BotReference(namespace: namespace, botID: profile.id),
                "fresh research ingress carries durable namespace and selected bot")
    model.callJobs.markCancelled(id)
    client.request = nil
    let other = BotProfile(name: "other research", role: .research)
    try model.callJobs.saveBotProfile(other)
    model.selectedCallBotID = profile.id
    model.projectPath = "/tmp/prepared-a"
    let speechSelection = model.captureCallJobSelection()
    model.selectedCallBotID = nil
    let namedSelection = model.captureCallJobSelection()
    model.selectedCallBotID = profile.id
    let draft = try model.prepareCallJob("서울 날씨 알려줘")
    let send = CallVisible.makeSend(kind: .newJob(draft.text), jobs: [], nextID: model.callJobs.nextSpokenID, say: "알아볼게요", draft: draft)
    try require(send.recipient.contains(profile.name) && send.recipient.contains(CallVisible.laneLabel(draft.assignment.lane)), "card names prepared recipient and lane")
    model.selectedCallBotID = other.id
    try model.callJobs.setDefaultBot(other.id)
    model.projectPath = "/tmp/prepared-b"
    let afterJudge = try model.prepareCallJob("정리된 조사 요청", selection: speechSelection, addressedText: "서울 날씨 알려줘")
    try require(afterJudge.assignment.botID == profile.id && afterJudge.codingFolder == "/tmp/prepared-a",
                "speech selection survives selection, default, and folder changes before judge completion")
    for address in ["@" + profile.name + " 서울 날씨 알려줘", profile.name + "에게 서울 날씨 알려줘"] {
        let named = try model.prepareCallJob("@" + other.name + " 정리된 내용", selection: namedSelection, addressedText: address)
        try require(named.assignment.botID == profile.id && named.text.hasPrefix("@" + other.name),
                    "original address chooses the captured bot even when the desk rewrites the body with another name")
    }
    let automatic = try model.prepareCallJob("정리된 요청", selection: namedSelection, addressedText: "서울 날씨 알려줘")
    try require(namedSelection.botID == nil && automatic.assignment.botID == BotCatalog.researchID,
                "nil selection remains automatic against the captured catalog after live default changes")
    let session = CallVisibleSession()
    let now = Date()
    session.present(.countdown(send), jobs: [], decidedAt: now, now: now)
    guard let fired = session.fire(now: now.addingTimeInterval(2)), let bound = fired.draft,
          let boundID = model.launchCallJob(draft: bound) else { throw CheckError.failed("bound countdown refused") }
    try require(bound.codingFolder == "/tmp/prepared-a" && model.callJobs.job(boundID)?.botAssignment?.botID == profile.id,
                "countdown retains prepared bot and folder after selection changes")
    for _ in 0..<100 {
        if client.request?.prompt.contains("서울") == true { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try require(client.request?.prompt.contains("서울") == true
                && client.request?.botReference == BotReference(namespace: namespace, botID: profile.id),
                "bound launch sends the new request with prepared BotReference")
    let before = model.callJobs.jobs.count
    session.present(.countdown(send), jobs: [], decidedAt: now, now: now)
    session.cancel(now: now)
    try require(session.fire(now: now.addingTimeInterval(2)) == nil && model.callJobs.jobs.count == before, "cancelled countdown creates no job")
    var pinned = profile; pinned.pinned = true
    try model.callJobs.saveBotProfile(pinned)
    try draft.validate(in: model.callJobs.botCatalog)
    _ = try model.prepareCallJob("정리된 조사 요청", selection: speechSelection, addressedText: "서울 날씨 알려줘")
    var deleted = model.callJobs.botCatalog
    deleted.profiles.removeAll { $0.id == profile.id }
    do {
        try afterJudge.validate(in: deleted)
        throw CheckError.failed("deleted speech profile accepted")
    } catch BotProfileError.missingBot {}
    for change in 0..<3 {
        var changed = profile
        if change == 0 { changed.name = "renamed" }
        if change == 1 { changed.hidden = true }
        if change == 2 { changed.role = .coding }
        try model.callJobs.saveBotProfile(changed)
        do {
            _ = try model.prepareCallJob("정리된 조사 요청", selection: speechSelection, addressedText: "서울 날씨 알려줘")
            throw CheckError.failed("changed speech profile prepared a card")
        } catch let error as BotProfileError {
            try require(change == 1 ? error == .hiddenBot : error == .changedBot,
                        "changed speech profile refuses before presenting a send card")
        }
        try require(model.launchCallJob(draft: draft) == nil && model.callJobs.jobs.count == before, "changed profile refuses without creating a job")
    }
    try model.callJobs.saveBotProfile(profile)
    let coding = BotProfile(name: "bound coding", role: .coding, defaultWorkspace: "/tmp/default-coding")
    try model.callJobs.saveBotProfile(coding)
    model.selectedCallBotID = coding.id
    model.projectPath = ""
    let codingDraft = try model.prepareCallJob("화면 수정해 줘")
    try require(codingDraft.codingFolder == nil && codingDraft.assignment.defaultWorkspace == coding.defaultWorkspace, "empty selection preserves default workspace")
    model.projectPath = "/tmp/other-folder"
    let codingJob = model.callJobs.add(text: codingDraft.text, codingFolder: codingDraft.codingFolder, botID: codingDraft.assignment.botID)
    try require(codingJob.codingFolder == coding.defaultWorkspace, "coding admission uses frozen default workspace")
    let codingModel = DarvisViewModel()
    let codingStore = root.appendingPathComponent("coding")
    try FileManager.default.createDirectory(at: codingStore, withIntermediateDirectories: true)
    try codingModel.callJobs.configurePersistence(directory: codingStore)
    try codingModel.callJobs.saveBotProfile(coding)
    codingModel.selectedCallBotID = coding.id
    guard let codingID = codingModel.launchCallJob("화면 수정해 줘") else { throw CheckError.failed("coding ingress refused") }
    for _ in 0..<100 {
        if codingModel.callJobs.job(codingID)?.state.isTerminal == true { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try require(codingModel.callJobs.job(codingID)?.state == .failed && codingModel.callJobs.job(codingID)?.codingRun == nil
                && codingModel.callJobs.job(codingID)?.botAssignment?.botID == coding.id,
                "a coding job with a bot and no Mac ends with a plain reason and binds nothing")
}
