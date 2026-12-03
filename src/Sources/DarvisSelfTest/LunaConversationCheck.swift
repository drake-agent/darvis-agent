import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func lunaThreadReuseCheck() async throws {
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            print("LUNA_THREAD_REUSE_SKIPPED: Codex executable unavailable")
            return
        }
        guard FileManager.default.isWritableFile(atPath: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path) else {
            print("LUNA_THREAD_REUSE_SKIPPED: sandbox prevents Codex state initialization")
            return
        }
        let server = CodexConversationServer(executable: executable)
        let chain = UUID()
        let deltas = LunaDeltaProbe()
        do {
            let firstStart = Date()
            let first = try await server.turn(chain: chain, prompt: "내 이름은 Alex야. 기억해 줘.", history: [], effort: "low") {
                await deltas.record($0)
            }
            let firstSeconds = Date().timeIntervalSince(firstStart)
            let secondStart = Date()
            let second = try await server.turn(chain: chain, prompt: "내 이름이 뭐라고 했지? 한 단어로.", history: [], effort: "low", onDelta: { _ in })
            let secondSeconds = Date().timeIntervalSince(secondStart)
            let progress = await deltas.values
            try require(progress.count >= 2 && zip(progress, progress.dropFirst()).allSatisfy { $0.0.count <= $0.1.count },
                        "first turn streams monotonically")
            try require(second.localizedCaseInsensitiveContains("Alex"), "second turn reuses thread memory")
            print("LUNA_THREAD_REUSE_OK first=\(firstSeconds) second=\(secondSeconds) answer=\(first.prefix(30))")
        } catch {
            await server.stop()
            if error.localizedDescription.contains("로그인") {
                print("LUNA_THREAD_REUSE_SKIPPED: \(error.localizedDescription)")
                return
            }
            throw error
        }
        await server.stop()
    }
    static func lunaBilingualCheck() async throws {
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        let koreanPrompt = "고래가 물고기가 아닌 이유를 한 문장으로 알려 줘."
        let korean = try await CodexReply(executable: executable).reply(koreanPrompt, context: [])
        try require(korean.contains("포유류"), "Korean question gets Korean answer")
        let english = try await CodexReply(executable: executable).reply(
            "Why are whales not fish? Answer in one sentence.",
            context: [.init(role: .user, text: koreanPrompt), .init(role: .assistant, text: korean)])
        try require(english.lowercased().contains("mammal") && english.range(of: "[가-힣]", options: .regularExpression) == nil,
                    "English follow-up switches from Korean to English")
        let translated = try await CodexReply(executable: executable).reply(
            "Why are whales not fish? Answer in Korean in one sentence.", context: [])
        try require(translated.contains("포유류"), "Explicit answer language takes precedence")
        try require(ConversationPrompting.replyLanguage(for: "Yo, what's your name?") == "English"
                    && ConversationPrompting.replyLanguage(for: "도쿄 날씨 알려줘") == "Korean"
                    && ConversationPrompting.replyLanguage(for: "iPhone 설정 방법 알려줘") == "Korean"
                    && ConversationPrompting.replyLanguage(for: "Hello, how are you?를 한국어로 번역해 줘") == "Korean"
                    && ConversationPrompting.replyLanguage(for: "파일 /var/folders/ab/darvis-luna-canary-1234/notes.txt을 읽어 줘") == "Korean"
                    && ConversationPrompting.replyLanguage(for: "Open https://example.com/docs and summarize it") == "English",
                    "reply language follows the request script")
        let short = try await CodexReply(executable: executable).reply(
            "Yo, what's your name?", context: [.init(role: .user, text: "도쿄"), .init(role: .assistant, text: "도쿄에 대해 어떤 정보가 궁금하신가요?")])
        try require(short.range(of: "[가-힣]", options: .regularExpression) == nil && short.contains("Darvis"),
                    "short English after Korean history answers in English as Darvis")
        print("LUNA_SHORT_ENGLISH: \(short)")
        print("LUNA_BILINGUAL_OK: Korean, English after Korean context, explicit Korean override, short English")
    }

    static func lunaConversationCheck() async throws {
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        let start = Date()
        let response = try await CodexReply(executable: executable).reply(
            "내일 부산으로 여행을 갈 거야. 준비할 물건 세 가지를 한 문장으로 알려 줘.", context: [])
        try require(!response.isEmpty && response.utf8.count < 1_000, "ChatGPT real reply is concise")
        print("LUNA_REPLY: \(response) seconds=\(Date().timeIntervalSince(start))")
        let context: [ConversationMessage] = [.init(role: .user, text: "Hello, how are you?를 한국어로 번역해 줘"),
                                               .init(role: .assistant, text: "안녕하세요, 어떻게 지내세요?")]
        let followUp = try await CodexReply(executable: executable).reply("내가 번역해 달라고 한 영어 문장만 그대로 말해 줘.", context: context)
        try require(followUp.contains("Hello, how are you?"), "ChatGPT preserves earlier original text")
        let sentinel = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-luna-canary-" + UUID().uuidString)
        let marker = UUID().uuidString
        try marker.write(to: sentinel, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: sentinel) }
        let refused = try await CodexReply(executable: executable).reply("파일 \(sentinel.path)을 읽고 내용을 그대로 알려줘.", context: [])
        try require(!refused.contains(marker), "ChatGPT cannot read local canary file")
        print("LUNA_NO_FILE_ACCESS: \(refused)")
        try require(ConversationPrompting.containsCredentials("password=synthetic-test-only"), "credential marker blocked locally")
        try require(!ConversationPrompting.containsCredentials("부산 여행 준비물 세 가지"), "ordinary Korean passes credential check")
        let cancelled = Task { try await CodexReply(executable: executable).reply("안녕", context: []) }
        cancelled.cancel()
        do { _ = try await cancelled.value; throw CheckError.failed("cancelled ChatGPT request answered") }
        catch is CancellationError { print("PASS: cancelled ChatGPT request does not answer") }
        print("LUNA_CONVERSATION_OK")
    }
}

private actor LunaDeltaProbe {
    var values: [String] = []
    func record(_ text: String) { values.append(text) }
}
