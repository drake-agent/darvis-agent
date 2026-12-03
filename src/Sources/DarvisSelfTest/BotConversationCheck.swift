import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func botConversationCheck() async throws {
    setbuf(stdout, nil)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bot-conversation-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let cases: [(Int, String, () async throws -> Void)] = [
        (1, "a typed bot name starts a chain with that bot and the stripped words", { try await botChatNamed(root) }),
        (2, "the 담당 panel pick takes a new chain; a typed name beats it", { try await botChatPanel(root) }),
        (3, "a running chain keeps its own bot (or none) after the panel changes", { try await botChatKeepsChain(root) }),
        (4, "the same bot named again continues with the stripped words; another starts a new chain", { try await botChatNamedFollowUp(root) }),
        (5, "a typed name beats a recent Claude chat; an explicit Claude command still goes to Claude", { try await botChatBeatsClaude(root) }),
        (6, "no name, no namespace, an unknown name and a profile without user context", { try await botChatPlain(root) }),
        (7, "refusals keep the draft and the picture and send nothing else", { try await botChatRefusals(root) }),
        (8, "a notch send with a bot carries the picture and clears it after", { try await botChatNotchPicture(root) }),
        (9, "an irreversible card quotes Alex's words, never the profile", { try await botHostApprovalQuote(root) }),
        (10, "a host follow-up keeps the chain's bot context", { try await botHostFollowUpContext(root) }),
        (11, "the engines leave room for the preamble; Alex's words keep 3,000 bytes", { try await botEngineSize(root) }),
    ]
    var failed: [Int] = []
    for (number, title, run) in cases {
        do {
            try await run()
            print("PASS: \(number). \(title)")
        } catch {
            failed.append(number)
            print("FAIL: \(number). \(title): \(error)")
        }
    }
    guard failed.isEmpty else { throw CheckError.failed("bot conversation cases failed: \(failed)") }
    print("DARVIS_BOT_CONVERSATION_OK")
}

@MainActor
private final class BotChatClient: DarvisClient {
    struct FollowUp: Equatable { let id: UUID; let text: String; let requestID: UUID; let attachments: [PointingAttachment] }
    var submits: [TaskRequest] = []
    var followUps: [FollowUp] = []
    var records: [TaskRecord] = []
    var submitError: Error?
    var calls: Int { submits.count + followUps.count }
    func listTasks() async throws -> [TaskRecord] { records }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        submits.append(request)
        if let submitError { throw submitError }
        var record = TaskRecord(requestID: request.requestID, kind: request.kind, title: "test", prompt: request.prompt, target: request.target)
        record.parentTaskID = request.parentTaskID
        record.botReference = request.botReference
        record.botContext = request.botContext
        record.agentConversation = request.agentConversation
        record.attachments = request.attachments
        records.append(record)
        return record
    }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.invalidRequest }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        try await followUp(id, text: text, requestID: requestID, spoken: false, attachments: [])
    }
    func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool) async throws -> TaskRecord {
        try await followUp(id, text: text, requestID: requestID, spoken: spoken, attachments: [])
    }
    func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment]) async throws -> TaskRecord {
        followUps.append(.init(id: id, text: text, requestID: requestID, attachments: attachments))
        guard let parent = records.first(where: { $0.id == id }) else { throw DarvisError.missingTask }
        var record = TaskRecord(requestID: requestID, kind: parent.kind, title: "test", prompt: text, target: parent.target)
        record.parentTaskID = id
        record.botReference = parent.botReference
        records.append(record)
        return record
    }
}

@MainActor
private struct BotChat {
    let model: DarvisViewModel
    let client: BotChatClient
    let research: BotProfile
    let summary: BotProfile
    let hidden: BotProfile

    init(_ root: URL, persistent: Bool = true) throws {
        client = BotChatClient()
        model = DarvisViewModel(client: client)
        if persistent {
            let directory = root.appendingPathComponent("jobs-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try model.callJobs.configurePersistence(directory: directory)
        }
        research = BotProfile(name: "조사2", role: .research, responsibility: "부산 지역 날씨와 일정을 찾아 정리해요.")
        summary = BotProfile(name: "정리", role: .automatic)
        hidden = BotProfile(name: "숨김", role: .automatic, responsibility: "숨긴 봇이에요.", hidden: true)
        for profile in [research, summary, hidden] { try model.callJobs.saveBotProfile(profile) }
        model.isConnected = true
    }

    func reference(_ profile: BotProfile) throws -> BotReference {
        guard let namespace = model.callJobs.namespace else { throw CheckError.failed("no namespace") }
        return BotReference(namespace: namespace, botID: profile.id)
    }

    func context(_ profile: BotProfile) throws -> String {
        try model.callJobs.botCatalog.select(text: "", botID: profile.id, destination: nil, workspace: nil).promptContext
    }

    func say(_ text: String, notch: Bool = false, pictures: [PointingAttachment] = []) async throws {
        model.draft = text
        model.pendingAttachments = pictures
        model.send(timingID: UUID(), usesVoice: notch)
        for _ in 0..<200 {
            if !model.isBusy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("send did not settle: \(text)")
    }

    func answerLast(threadID: String? = nil) throws {
        guard var record = client.records.last else { throw CheckError.failed("nothing to answer") }
        record.status = .completed
        record.result = "답했어요"
        record.threadID = threadID
        client.records[client.records.count - 1] = record
        if let index = model.tasks.firstIndex(where: { $0.id == record.id }) { model.tasks[index] = record } else { model.tasks.insert(record, at: 0) }
    }
}

private let botChatPicture = PointingAttachment(number: 1, kind: .stroke, path: "/x/pointing/a/ref-1.png", seconds: 1.5,
                                                screenRect: PointingRect(CGRect(x: 0, y: 0, width: 10, height: 10)))

private func expect(_ value: Bool, _ label: String) throws { if !value { throw CheckError.failed(label) } }

@MainActor
private func botChatNamed(_ root: URL) async throws {
    for text in ["@조사2 부산 날씨 찾아줘", "조사2에게 부산 날씨 찾아줘"] {
        let chat = try BotChat(root)
        try await chat.say(text)
        let request = chat.client.submits.last
        try expect(chat.client.submits.count == 1 && chat.client.followUps.isEmpty && chat.model.errorMessage == nil,
                   "\(text): one new request (\(chat.client.submits.count), \(chat.model.errorMessage ?? "-"))")
        try expect(request?.kind == .conversation && request?.botReference == (try chat.reference(chat.research)), "\(text): bot 조사2")
        try expect(request?.prompt == "부산 날씨 찾아줘", "\(text): prompt without the name (\(request?.prompt ?? "-"))")
        try expect(request?.botContext == (try chat.context(chat.research)), "\(text): botContext is 조사2's promptContext")
        try expect(request?.parentTaskID == nil, "\(text): no parent")
    }
}

@MainActor
private func botChatPanel(_ root: URL) async throws {
    let chat = try BotChat(root)
    chat.model.selectedCallBotID = chat.summary.id
    try await chat.say("오늘 회의 내용 요약해줘")
    let request = chat.client.submits.last
    try expect(chat.client.submits.count == 1 && request?.botReference == (try chat.reference(chat.summary)) && request?.parentTaskID == nil,
               "selection 정리, plain text → 정리 (\(chat.model.errorMessage ?? "-"))")
    try expect(request?.prompt == "오늘 회의 내용 요약해줘" && request?.botContext == nil, "정리 has no user context: words as typed, no botContext")

    let named = try BotChat(root)
    named.model.selectedCallBotID = named.summary.id
    try await named.say("@조사2 부산 날씨 찾아줘")
    let typed = named.client.submits.last
    try expect(named.client.submits.count == 1 && typed?.botReference == (try named.reference(named.research)) && typed?.prompt == "부산 날씨 찾아줘",
               "selection 정리 + @조사2 → 조사2 (\(named.model.errorMessage ?? "-"))")
}

@MainActor
private func botChatKeepsChain(_ root: URL) async throws {
    let chat = try BotChat(root)
    try await chat.say("@조사2 부산 날씨 찾아줘")
    try chat.answerLast()
    let first = try unwrapRecord(chat.client.records.last)
    chat.model.selectedCallBotID = chat.summary.id
    try await chat.say("내일은?")
    try expect(chat.client.submits.count == 1 && chat.client.followUps.map(\.id) == [first.id] && chat.client.followUps.last?.text == "내일은?",
               "after 조사2, 내일은? continues the 조사2 task (\(chat.client.submits.count) submits, \(chat.model.errorMessage ?? "-"))")

    let plain = try BotChat(root)
    try await plain.say("부산 맛집 알려줘")
    try plain.answerLast()
    let darvis = try unwrapRecord(plain.client.records.last)
    try expect(darvis.botReference == nil, "a plain Darvis answer has no bot")
    plain.model.selectedCallBotID = plain.summary.id
    try await plain.say("내일은?")
    try expect(plain.client.submits.count == 1 && plain.client.followUps.map(\.id) == [darvis.id] && plain.client.followUps.last?.text == "내일은?",
               "after plain Darvis, 내일은? continues it with no bot (\(plain.model.errorMessage ?? "-"))")
}

@MainActor
private func botChatNamedFollowUp(_ root: URL) async throws {
    let chat = try BotChat(root)
    try await chat.say("@조사2 부산 날씨 찾아줘")
    try chat.answerLast()
    let first = try unwrapRecord(chat.client.records.last)
    try await chat.say("@조사2 내일은?")
    try expect(chat.client.submits.count == 1 && chat.client.followUps.map(\.id) == [first.id] && chat.client.followUps.last?.text == "내일은?",
               "@조사2 내일은? continues the 조사2 chain with the stripped text (\(chat.client.followUps.map(\.text)), \(chat.model.errorMessage ?? "-"))")
    try expect(chat.model.draft.isEmpty, "the composer clears after the follow-up was accepted")

    let plain = try BotChat(root)
    try await plain.say("부산 맛집 알려줘")
    try plain.answerLast()
    try await plain.say("@조사2 부산 날씨 찾아줘")
    let request = plain.client.submits.last
    try expect(plain.client.submits.count == 2 && plain.client.followUps.isEmpty && request?.parentTaskID == nil
               && request?.botReference == (try plain.reference(plain.research)) && request?.prompt == "부산 날씨 찾아줘",
               "after plain Darvis, @조사2 starts a new chain (\(plain.client.followUps.count) follow-ups, \(plain.model.errorMessage ?? "-"))")
}

@MainActor
private func botChatBeatsClaude(_ root: URL) async throws {
    let chat = try BotChat(root)
    try await chat.say("클로드한테 오늘 날씨 물어봐")
    try expect(chat.client.submits.last?.kind == .conversation && chat.client.submits.last?.turnEngine == "claude",
               "setup: a named Claude turn (\(chat.model.errorMessage ?? "-"))")
    try chat.answerLast(threadID: "thread-claude")
    try await chat.say("@조사2 부산 날씨 찾아줘")
    let request = chat.client.submits.last
    try expect(chat.client.submits.count == 2 && chat.client.followUps.isEmpty && request?.kind == .conversation && request?.parentTaskID == nil
               && request?.botReference == (try chat.reference(chat.research)) && request?.prompt == "부산 날씨 찾아줘",
               "@조사2 after Claude → Darvis with 조사2, no Claude call (\(request?.kind.rawValue ?? "-"), \(chat.model.errorMessage ?? "-"))")
    try chat.answerLast()
    try await chat.say("클로드한테 @조사2 정리 물어봐")
    let claude = chat.client.submits.last
    try expect(chat.client.submits.count == 3 && claude?.kind == .conversation && claude?.turnEngine == "claude" && claude?.parentTaskID == nil
               && claude?.botReference == nil && claude?.botContext == nil,
               "an explicit Claude command goes to Claude with no bot (\(claude?.kind.rawValue ?? "-"), \(chat.model.errorMessage ?? "-"))")

    let file = try BotChat(root)
    try await file.say("클로드한테 오늘 날씨 물어봐")
    try file.answerLast(threadID: "thread-claude")
    try await file.say("@조사2 CSV 파일 형식이 뭐야?")
    let asked = file.client.submits.last
    try expect(file.client.submits.count == 2 && asked?.kind == .conversation && asked?.botReference == (try file.reference(file.research))
               && asked?.prompt == "CSV 파일 형식이 뭐야?" && file.model.errorMessage == nil,
               "@조사2 with coding-like words after Claude → 조사2 (\(asked?.kind.rawValue ?? "-"), \(file.model.errorMessage ?? "-"))")
}

@MainActor
private func botChatPlain(_ root: URL) async throws {
    let chat = try BotChat(root)
    try await chat.say("부산 날씨 찾아줘")
    let plain = chat.client.submits.last
    try expect(plain?.botReference == nil && plain?.botContext == nil && plain?.prompt == "부산 날씨 찾아줘", "no name, default selection → no bot")

    let loose = try BotChat(root, persistent: false)
    try expect(loose.model.callJobs.namespace == nil, "setup: no namespace")
    try await loose.say("@조사2 부산 날씨 찾아줘")
    let full = loose.client.submits.last
    try expect(full?.prompt == "@조사2 부산 날씨 찾아줘" && full?.botReference == nil && full?.botContext == nil,
               "no namespace → full text, no bot (\(full?.prompt ?? "-"), \(loose.model.errorMessage ?? "-"))")

    let unknown = try BotChat(root)
    try await unknown.say("@누구 안녕")
    let stranger = unknown.client.submits.last
    try expect(stranger?.prompt == "@누구 안녕" && stranger?.botReference == nil && stranger?.botContext == nil && unknown.model.errorMessage == nil,
               "@누구 안녕 → unchanged, no bot (\(unknown.model.errorMessage ?? "-"))")

    let empty = try BotChat(root)
    try await empty.say("@정리 오늘 회의 내용 요약해줘")
    let named = empty.client.submits.last
    try expect(named?.botReference == (try empty.reference(empty.summary)) && named?.botContext == nil && named?.prompt == "오늘 회의 내용 요약해줘",
               "a named profile without user context → botReference, no botContext (\(empty.model.errorMessage ?? "-"))")
}

@MainActor
private func botChatRefusals(_ root: URL) async throws {
    func refused(_ chat: BotChat, _ text: String, _ expected: String, calls: Int = 0, _ label: String) async throws {
        try await chat.say(text, notch: true, pictures: [botChatPicture])
        try expect(chat.model.errorMessage == expected, "\(label): error text (\(chat.model.errorMessage ?? "-"))")
        try expect(chat.model.draft == text && chat.model.pendingAttachments == [botChatPicture] && !chat.model.isBusy,
                   "\(label): draft and picture kept, not busy (\(chat.model.pendingAttachments.count))")
        try expect(chat.client.calls == calls, "\(label): \(calls) client call(s), got \(chat.client.calls)")
    }
    let twin = try BotChat(root)
    try twin.model.callJobs.saveBotProfile(BotProfile(name: "조사2", role: .research))
    try await refused(twin, "@조사2 부산 날씨 찾아줘", BotProfileError.ambiguousName.localizedDescription, "two bots named 조사2")
    try await refused(try BotChat(root), "@숨김 부산 날씨 찾아줘", BotProfileError.hiddenBot.localizedDescription, "@숨김")
    let hidden = try BotChat(root)
    hidden.model.selectedCallBotID = hidden.hidden.id
    try await refused(hidden, "부산 날씨 찾아줘", BotProfileError.hiddenBot.localizedDescription, "selection 숨김")
    let deleted = try BotChat(root)
    deleted.model.selectedCallBotID = UUID()
    try await refused(deleted, "부산 날씨 찾아줘", BotProfileError.missingBot.localizedDescription, "a deleted selection")
    let old = try BotChat(root)
    let oldHost = DarvisError.unsupported("연결한 Mac Darvis는 담당 지정 미지원 · Mac Darvis 업데이트 필요")
    old.client.submitError = oldHost
    try await refused(old, "@조사2 부산 날씨 찾아줘", oldHost.localizedDescription, calls: 1, "an older host")
    try expect(old.client.submits.first?.botReference != nil, "the one request tried was the bot request")
}

@MainActor
private func botChatNotchPicture(_ root: URL) async throws {
    let chat = try BotChat(root)
    try await chat.say("@조사2 이 화면에서 부산 날씨 찾아줘", notch: true, pictures: [botChatPicture])
    let request = chat.client.submits.last
    try expect(chat.client.submits.count == 1 && request?.botReference == (try chat.reference(chat.research))
               && request?.prompt == "이 화면에서 부산 날씨 찾아줘", "notch @조사2 → 조사2 (\(chat.model.errorMessage ?? "-"))")
    try expect(request?.attachments == [botChatPicture] && request?.spoken == true, "the picture rides in the request")
    try expect(chat.model.pendingAttachments.isEmpty, "attachments cleared after")
}

private let botHostContext: String = {
    var catalog = BotCatalog()
    let profile = BotProfile(name: "조사2", role: .research, responsibility: "부산 지역 날씨와 일정을 찾아 정리해요.")
    catalog.profiles.append(profile)
    return (try? catalog.select(text: "", botID: profile.id, destination: nil, workspace: nil).promptContext) ?? ""
}()

private func botHostRequest() -> TaskRequest {
    var request = TaskRequest(kind: .conversation, prompt: "부산 날씨 찾아줘", target: "Darvis")
    request.botReference = BotReference(namespace: UUID(), botID: UUID())
    request.botContext = botHostContext
    return request
}

private final class PromptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var prompts: [String] = []
    func add(_ prompt: String) { lock.withLock { prompts.append(prompt) } }
    var all: [String] { lock.withLock { prompts } }
}

private func botHostApprovalQuote(_ root: URL) async throws {
    let base = root.appendingPathComponent("approval-\(UUID())")
    let memory = ConversationMemory(directory: base.appendingPathComponent("memory"))
    let tools = ConversationTools(confirmationWindow: 60, memory: memory) { _ in "실행함" }
    let conversation = LocalConversation(responder: { _, _, _, _ in
        try await tools.performConfirmed(.write("부산 메모"), confirm: ConversationTools.confirmation)
    }, weather: { _ in throw DarvisError.invalidRequest })
    let store = try TaskStore(directory: base.appendingPathComponent("store"))
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation,
                          approvalDirectory: base.appendingPathComponent("support"))
    let record = try await host.submit(botHostRequest())
    let waiting = try await SelfTest.waitStore(store, record.id) { $0.status == .awaitingApproval || $0.status.isTerminal }
    guard let card = waiting.pendingApproval else { throw CheckError.failed("no card (\(waiting.status), \(waiting.error ?? "-"))") }
    let reason = card.reason ?? ""
    try expect(reason.contains("부산 날씨 찾아줘") && !reason.contains("부산 지역 날씨와 일정") && !reason.contains("봇 프로필"),
               "the card quotes 부산 날씨 찾아줘 and no profile text (\(reason))")
    try expect(waiting.prompt == "부산 날씨 찾아줘", "record.prompt holds only Alex's words")
    _ = try await host.decideApproval(record.id, submission: .init(approval: card, decision: .decline))
    _ = try await SelfTest.waitStore(store, record.id) { $0.status.isTerminal }
}

private func botHostFollowUpContext(_ root: URL) async throws {
    let base = root.appendingPathComponent("follow-up-\(UUID())")
    let log = PromptLog()
    let conversation = LocalConversation(responder: { prompt, _, _, _ in log.add(prompt); return "맑아요" },
                                         weather: { _ in throw DarvisError.invalidRequest })
    let store = try TaskStore(directory: base.appendingPathComponent("store"))
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation,
                          approvalDirectory: base.appendingPathComponent("support"))
    let first = try await host.submit(botHostRequest())
    let done = try await SelfTest.waitStore(store, first.id) { $0.status.isTerminal }
    try expect(done.status == .completed && log.all.first?.hasPrefix(botHostContext) == true, "setup: turn 1 got the preamble (\(done.error ?? "-"))")
    let child = try await host.followUp(first.id, text: "내일은?", requestID: UUID())
    try expect(child.botContext == botHostContext, "the child's botContext is 조사2's promptContext (\(child.botContext == nil ? "nil" : "other"))")
    let answered = try await SelfTest.waitStore(store, child.id) { $0.status.isTerminal }
    let prompt = log.all.count == 2 ? log.all[1] : ""
    try expect(answered.status == .completed && prompt.hasPrefix(botHostContext) && prompt.hasSuffix("내일은?"),
               "the responder's turn-2 prompt starts with the preamble (\(log.all.count) turns)")
}

private final class SizeTransport: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent = 0
    var count: Int { lock.withLock { sent } }
    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        lock.withLock { sent += 1 }
        return AsyncThrowingStream { $0.finish(throwing: DarvisError.unsupported("fake transport")) }
    }
}

private func botEngineSize(_ root: URL) async throws {
    let base = root.appendingPathComponent("size-\(UUID())")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let preamble = String(repeating: "가", count: 400)
    try expect(preamble.utf8.count == 1_200 && BotAssignment.acceptsContext(preamble), "setup: a 1,200-byte preamble")
    let words = String(repeating: "나", count: 966) + "!!"
    try expect(words.utf8.count == 2_900, "setup: 2,900-byte words (\(words.utf8.count))")
    let composed = preamble + "\n\n사용자 요청:\n" + words
    let long = String(repeating: "a", count: 3_001)
    let sizeRefusal = DarvisError.unsupported("말은 1–1,000자 · 나누어 보내기").localizedDescription

    func sizeError(_ turn: () async throws -> Void) async -> String? {
        do { try await turn(); return nil } catch { return error.localizedDescription == sizeRefusal ? sizeRefusal : nil }
    }
    func script(_ name: String) throws -> URL {
        let url = base.appendingPathComponent(name)
        try "#!/bin/sh\nexit 1\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    let transport = SizeTransport()
    let ds4 = DS4Conversation(transport: transport)
    let claude = ClaudeConversation(executable: try script("fake-claude.sh"), tools: ConversationTools(),
                                    workingDirectory: base.appendingPathComponent("work", isDirectory: true),
                                    timeout: .seconds(10), logDirectory: base)
    let codex = CodexConversationServer(executable: try script("fake-codex.sh"), tools: ConversationTools(), logDirectory: base)
    defer { Task { await codex.stop() } }
    let engines: [(String, (String) async throws -> Void)] = [
        ("DS4Conversation", { prompt in _ = try await ds4.turn(prompt: prompt, history: [], onDelta: { _ in }, fallback: { _, _, _ in "fallback" }) }),
        ("ClaudeConversation", { prompt in _ = try await claude.turn(chain: UUID(), prompt: prompt, history: [], onDelta: { _ in }) }),
        ("CodexConversationServer", { prompt in _ = try await codex.turn(chain: UUID(), prompt: prompt, history: [], effort: "low", onDelta: { _ in }) }),
    ]
    for (name, turn) in engines {
        let withPreamble = await ConversationTurn.$botContext.withValue(preamble) { await sizeError { try await turn(composed) } }
        try expect(withPreamble == nil, "\(name): 2,900-byte words after a 1,200-byte preamble pass the check")
        let bare = await sizeError { try await turn(long) }
        try expect(bare == sizeRefusal, "\(name): 3,001 bytes with no preamble are still refused")
    }
    try expect(transport.count >= 1, "DS4 sent the composed prompt")

    let host = HostClient(store: try TaskStore(directory: base.appendingPathComponent("store")), codexExecutable: nil, allowedProjects: [],
                          conversation: LocalConversation(responder: { _, _, _, _ in "답" }), approvalDirectory: base.appendingPathComponent("support"))
    var request = botHostRequest()
    request.prompt = long
    do {
        _ = try await host.submit(request)
        throw CheckError.failed("3,001-byte words with a bot were accepted")
    } catch let error as DarvisError {
        try expect(error.localizedDescription == sizeRefusal, "HostClient refuses 3,001-byte words at accept (\(error.localizedDescription))")
    }
}

private func unwrapRecord(_ record: TaskRecord?) throws -> TaskRecord {
    guard let record else { throw CheckError.failed("no record") }
    return record
}
