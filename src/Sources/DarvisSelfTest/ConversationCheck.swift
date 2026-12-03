import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func conversationCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-conversation-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory), probe = ConversationProbe()
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [],
                              conversation: .init { prompt, context, _, _ in try await probe.reply(prompt, context: context) }, approvalDirectory: directory)
        let request = TaskRequest(kind: .conversation, prompt: "안녕", target: "Darvis")
        let first = try await host.submit(request)
        try require(try await host.submit(request).id == first.id, "conversation request replay keeps one record")
        var last = try await conversationResult(store, host: host, id: first.id)
        try require(last.status == .completed && last.result == "응답: 안녕" && last.messages.map(\.role) == [.user, .assistant] && last.canFollowUp,
                    "project-free conversation stores genuine responder result and assistant history")
        try require(last.projectPath == nil && last.threadID == nil, "conversation has no coding project or session")
        for index in 1...5 {
            let next = try await host.followUp(last.id, text: "대화 \(index)", requestID: UUID())
            last = try await conversationResult(store, host: host, id: next.id)
        }
        let contexts = await probe.contexts
        try require(contexts.first?.isEmpty == true && contexts[1].map(\.text) == ["안녕", "응답: 안녕"],
                    "follow-up passes the selected real user and assistant pair")
        try require(contexts.last?.count == 10 && contexts.last?.first?.text == "안녕" && contexts.last?.last?.text == "응답: 대화 4",
                    "context preserves complete conversation beyond three turns")
        let isolated = try await host.submit(.init(kind: .conversation, prompt: "새 대화", target: "Darvis"))
        _ = try await conversationResult(store, host: host, id: isolated.id)
        try require(await probe.contexts.last?.isEmpty == true, "new conversation does not inherit unrelated history")
        let longPrompt = String(repeating: "기억할 문장입니다. ", count: 45) + "마지막 원문"
        let longTask = try await host.submit(.init(kind: .conversation, prompt: longPrompt, target: "Darvis"))
        _ = try await conversationResult(store, host: host, id: longTask.id)
        let longFollowUp = try await host.followUp(longTask.id, text: "이어서 확인해 줘", requestID: UUID())
        _ = try await conversationResult(store, host: host, id: longFollowUp.id)
        let longContext = await probe.contexts.last
        try require(longPrompt.utf8.count > 800 && longContext?.first?.text == longPrompt && longContext?.last?.text == "응답: " + longPrompt,
                    "host passes complete source and answer beyond the old 800-byte cutoff")
        do {
            _ = try await host.submit(.init(kind: .conversation, prompt: String(repeating: "가", count: 1_001), target: "Darvis"))
            throw CheckError.failed("oversized conversation accepted")
        } catch is DarvisError { }
        let waiting = try await host.submit(.init(kind: .conversation, prompt: "wait", target: "Darvis"))
        for _ in 0..<200 {
            if await probe.waiting { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(await probe.waiting, "cancellation reaches the active responder")
        let cancelled = try await host.cancel(waiting.id)
        for _ in 0..<200 {
            if await probe.cancelled { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let responderCancelled = await probe.cancelled
        try require(cancelled.status == .cancelled && responderCancelled, "cancel reaches the responder task")
        await probe.releaseLateAnswer()
        try await Task.sleep(for: .milliseconds(50))
        let afterLate = await store.get(waiting.id)
        try require(afterLate?.status == .cancelled && afterLate?.result == nil && afterLate?.messages.count == 1,
                    "late responder completion cannot publish result or assistant message")
        do {
            _ = try await store.update(waiting.id, generation: waiting.generation, status: .completed, result: "late")
            throw CheckError.failed("stale generation accepted")
        } catch DarvisError.staleGeneration { }

        for prompt in ["1 + 1", "2 + 2"] {
            let record = try await store.submit(.init(kind: .calculate, prompt: prompt, target: "Darvis 계산"))
            _ = try await store.update(record.id, generation: record.generation, status: .completed, result: "4")
        }
        func rpc(_ call: HostCall) async throws -> HostReply {
            try JSONDecoder().decode(HostReply.self, from: await HostRPC.handle(JSONEncoder().encode(call), client: host))
        }
        guard case .tasks(let legacy, let next) = try await rpc(.list(offset: 0)),
              case .tasks(let second, _) = try await rpc(.list(offset: 1)),
              case .tasks(let modern, _) = try await rpc(.listIncludingConversations(offset: 0)),
              case .info(let info) = try await rpc(.info) else { throw CheckError.failed("RPC shape") }
        try require(legacy.count == 2 && legacy.allSatisfy { $0.kind == .calculate } && next == nil && second.map(\.id) == [legacy[1].id],
                    "legacy list filters conversations before applying pagination offset")
        try require(modern.contains { $0.id == last.id } && info.supportsConversation == true,
                    "new list and capability expose conversations")
        let oldInfo = try JSONDecoder().decode(HostInfo.self, from: Data(#"{"name":"Old Mac"}"#.utf8))
        try require(oldInfo.supportsConversation == nil, "old host info remains decodable without capability")
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Conversation fixture") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            try require(try await remote.listTasks().contains { $0.id == last.id }, "remote capability selects the conversation-aware list")
            await listener.stop()
        } catch { await listener.stop(); throw error }
        let legacyProbe = LegacyConversationProbe(records: legacy)
        let oldEndpoint = try await startOnFreePort(listener, name: "Legacy conversation fixture") { try await legacyProbe.handle($0) }
        do {
            let oldRemote = RemoteClient(endpoint: oldEndpoint)
            try require(try await oldRemote.listTasks().map(\.id) == legacy.map(\.id), "remote without capability uses the legacy list")
            do {
                _ = try await oldRemote.submit(request)
                throw CheckError.failed("unsupported remote conversation submitted")
            } catch let error as DarvisError {
                try require(error.localizedDescription.contains("업데이트"), "old remote gives an actionable update message")
            }
            try require(await legacyProbe.unsupportedCalls == 0, "old remote receives no new list case, conversation or Codex fallback")
            await listener.stop()
        } catch { await listener.stop(); throw error }
        let restored = try TaskStore(directory: directory)
        let restoredLast = await restored.get(last.id), restoredCancelled = await restored.get(waiting.id)
        try require(restoredLast == last && restoredCancelled == afterLate,
                    "save and reload preserve completed history and cancelled state")
        try await conversationStreamingCheck()
        print("DARVIS_CONVERSATION_HOST_OK")
    }

    static func conversationStreamingCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-conversation-stream-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory)
        let gate = StreamingConversationGate()
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: .init { _, _, _, progress in
            await progress("첫 문장이에요.")
            await gate.wait()
            return "첫 문장이에요. 둘째 문장이에요."
        }, approvalDirectory: directory)
        let changes = host.changes()
        let events = StreamingEventCount()
        let listener = Task {
            for await _ in changes { await events.record() }
        }
        defer { listener.cancel() }
        let record = try await host.submit(.init(kind: .conversation, prompt: "말해 줘", target: "Darvis"))
        var observed = false
        for _ in 0..<200 {
            let listed = try await host.listTasks()
            if listed.first(where: { $0.id == record.id })?.result == "첫 문장이에요.", await events.count > 0 {
                observed = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(observed, "streaming overlay and change event arrive before completion")
        await gate.release()
        let completed = try await conversationResult(store, host: host, id: record.id)
        try require(completed.status == .completed && completed.result == "첫 문장이에요. 둘째 문장이에요.",
                    "streaming result completes in store")
        let visible = try await host.listTasks().first(where: { $0.id == record.id })
        let stored = await store.get(record.id)
        try require(visible == stored,
                    "completed record has no partial overlay")
        let codex = try await store.submit(.init(kind: .codex, prompt: "작성해 줘", target: "Codex"))
        await host.previewCodexAnswer("작성 중이에요.", id: codex.id)
        let preview = try await host.listTasks().first { $0.id == codex.id }
        try require(preview?.result == "작성 중이에요.", "a Codex answer in progress is shown without a store write")
        try require(await store.get(codex.id)?.result == nil, "the in-progress Codex text stays out of the store")
        print("CONVERSATION_STREAMING_OK")
    }

    static func conversationLiveCheck() async throws {
        setbuf(stdout, nil)
        try await conversationReferenceCheck()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-conversation-live-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        let first = try await host.submit(.init(kind: .conversation, prompt: "Hello, how are you?를 한국어로 번역해 줘", target: "Darvis"))
        let translated = try await conversationResult(store, host: host, id: first.id, attempts: 6_000)
        try require(translated.status == .completed, "real local translation completed: \(translated.error ?? "")")
        print("TRANSLATION \(translated.result ?? "")")
        try require(translated.result?.contains("안녕") == true, "real translation answers in Korean")
        let next = try await host.followUp(first.id, text: "방금 번역한 영어 문장의 첫 단어만 말해 줘", requestID: UUID())
        let continued = try await conversationResult(store, host: host, id: next.id, attempts: 6_000)
        try require(continued.status == .completed && continued.parentTaskID == first.id, "real local follow-up completed: \(continued.error ?? "")")
        print("FOLLOW_UP \(continued.result ?? "")")
        let word = continued.result?.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
        try require(word == "hello", "original-English-word extraction preserves the source")
        let explicit = try await host.followUp(next.id, text: "내 첫 요청에 있던 영어 원문을 그대로 다시 적어 줘. 한국어 번역문 말고 영어 원문이야.", requestID: UUID())
        let recalled = try await conversationResult(store, host: host, id: explicit.id, attempts: 6_000)
        try require(recalled.status == .completed && recalled.parentTaskID == next.id, "explicit context follow-up completed: \(recalled.error ?? "")")
        print("ORIGINAL_SOURCE \(recalled.result ?? "")")
        let original = (recalled.result ?? "").lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
        try require(original == "hellohowareyou", "third turn preserves the first request's exact English source")
        print("DARVIS_CONVERSATION_LIVE_OK")
    }

    private static func conversationReferenceCheck() async throws {
        let conversation = LocalConversation { _, _, _, _ in "MODEL_PASSTHROUGH" }
        let cases: [(String, String, String, String)] = [
            ("Hello, how are you?를 한국어로 번역해 줘", "안녕하세요, 어떻게 지내세요?", "방금 번역한 영어 문장의 첫 단어만 말해 줘", "Hello"),
            ("Silver clouds drift slowly.를 한국어로 번역해 줘", "은빛 구름이 천천히 떠다닙니다.", "방금 번역한 영어 문장의 마지막 단어만 말해 줘", "slowly"),
            ("오늘은 날씨가 좋아요.를 영어로 번역해 줘", "The weather is nice today.", "방금 번역한 한국어 문장의 첫 단어만 말해 줘", "오늘은"),
            ("오늘은 날씨가 좋아요.를 영어로 번역해 줘", "The weather is nice today.", "그 영어 번역문의 마지막 단어만 말해 줘", "today"),
            ("다음 문장을 한국어로 번역해 줘: Well-known birds sing.", "잘 알려진 새들이 노래합니다.", "영어 원문의 첫 단어만 말해 줘", "Well-known"),
            ("Translate Good morning, everyone! into Korean.", "여러분, 좋은 아침입니다!", "Only the last word of the original sentence", "everyone")
        ]
        for (prompt, answer, question, expected) in cases {
            let result = try await conversation.reply(to: question, context: [.init(role: .user, text: prompt), .init(role: .assistant, text: answer)])
            try require(result == expected, "exact text reference: \(expected), received \(result)")
        }
        let context: [ConversationMessage] = [.init(role: .user, text: "오늘은 날씨가 좋아요.를 영어로 번역해 줘"), .init(role: .assistant, text: "The weather is nice today.")]
        let ambiguous = try await conversation.reply(to: "방금 번역한 문장의 첫 단어만 말해 줘", context: context)
        try require(ambiguous.contains("어느 문장"), "ambiguous source asks instead of inventing a word")
        let truncated: [ConversationMessage] = [.init(role: .user, text: "오늘은 날씨가 좋아요.를 영어로 번역해 줘"), .init(role: .assistant, text: "The weather is\n[대화 내용 일부 생략]")]
        let missingEnd = try await conversation.reply(to: "영어 번역문의 마지막 단어만 말해 줘", context: truncated)
        try require(missingEnd.contains("어느 문장"), "incomplete context never claims the truncated tail is the last word")
        for prompt in ["번역한 문장의 첫 단어만 말하지 말고 전체를 설명해 줘", "번역문의 첫 단어를 한국어로 번역해 줘", "내가 좋아하는 색을 영어 한 단어로 말해 줘"] {
            let result = try await conversation.reply(to: prompt, context: context)
            try require(result == "MODEL_PASSTHROUGH", "non-extraction request retains model behavior")
        }
        print("DARVIS_CONVERSATION_REFERENCE_OK")
    }

    static func conversationResult(_ store: TaskStore, host: HostClient, id: UUID, attempts: Int = 500) async throws -> TaskRecord {
        for _ in 0..<attempts {
            if let record = await store.get(id), record.status.isTerminal { return record }
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try await host.cancel(id)
        throw CheckError.failed("conversation timeout")
    }
}

private actor ConversationProbe {
    var contexts: [[ConversationMessage]] = []
    var waiting = false
    var cancelled = false
    private var continuation: CheckedContinuation<String, Error>?
    func reply(_ prompt: String, context: [ConversationMessage]) async throws -> String {
        contexts.append(context)
        if prompt == "wait" {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation = $0; waiting = true }
            } onCancel: { Task { await self.failWait() } }
        }
        return "응답: " + prompt
    }
    private func failWait() {
        cancelled = true
        let pending = continuation
        continuation = nil
        pending?.resume(throwing: CancellationError())
    }
    func releaseLateAnswer() {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: "금지된 늦은 답변")
    }
}

private actor LegacyConversationProbe {
    let records: [TaskRecord]
    var unsupportedCalls = 0
    init(records: [TaskRecord]) { self.records = records }
    func handle(_ data: Data) throws -> Data {
        let reply: HostReply
        switch try JSONDecoder().decode(HostCall.self, from: data) {
        case .info: reply = .info(.init(name: "Old Mac", projectPath: nil))
        case .list: reply = .tasks(records, nextOffset: nil)
        default: unsupportedCalls += 1; reply = .failure("Unsupported fixture request")
        }
        return try JSONEncoder().encode(reply)
    }
}

private actor StreamingConversationGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

private actor StreamingEventCount {
    var count = 0
    func record() { count += 1 }
}
