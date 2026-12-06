import Foundation
import DarvisCore
import DarvisHost

private final class FakeDS4Transport: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Result<[String], Error>]
    private(set) var bodies: [Data] = []

    init(_ responses: [Result<[String], Error>]) { self.responses = responses }

    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        lock.lock()
        bodies.append(body)
        let response = responses.removeFirst()
        lock.unlock()
        return AsyncThrowingStream { continuation in
            switch response {
            case .success(let lines):
                for line in lines { continuation.yield(line) }
                continuation.finish()
            case .failure(let error): continuation.finish(throwing: error)
            }
        }
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return bodies.count }
    func body(at index: Int) -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return (try? JSONSerialization.jsonObject(with: bodies[index])) as? [String: Any] ?? [:]
    }
}

private actor DS4Recorder {
    var deltas: [String] = []
    var fallbacks = 0
    func delta(_ value: String) { deltas.append(value) }
    func fallback() -> String { fallbacks += 1; return "ChatGPT answer" }
}

private func chunk(_ delta: [String: Any]) throws -> String {
    let value: [String: Any] = ["choices": [["delta": delta]]]
    return "data: " + String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}

func ds4ConversationCheck() async throws {
    let recorder = DS4Recorder()
    let fallback: DS4Conversation.Fallback = { _, _, _ in await recorder.fallback() }
    let transport = FakeDS4Transport([.success([try chunk(["content": "서울"]), try chunk(["content": "이에요."]), "data: [DONE]"])])
    let ds4 = DS4Conversation(transport: transport)
    let answer = try await ds4.turn(prompt: "어디야?", history: [], onDelta: { await recorder.delta($0) }, fallback: fallback)
    let streamed = await recorder.deltas
    try require(answer == "서울이에요." && streamed == ["서울", "서울이에요."], "DS4 streams accumulated deltas and returns final answer")
    let firstBody = transport.body(at: 0)
    try require(firstBody["model"] as? String == "deepseek-chat" && firstBody["stream"] as? Bool == true
                && firstBody["max_tokens"] as? Int == 600 && !String(decoding: transport.bodies[0], as: UTF8.self).contains(":8080"),
                "DS4 request uses deepseek-chat and never targets port 8080")

    let toolTransport = FakeDS4Transport([.success([
        try chunk(["tool_calls": [["index": 0, "id": "call_1", "function": ["name": "calculate", "arguments": "{\"expression\":\"2+2\"}"]]]]),
        "data: [DONE]"
    ]), .success([try chunk(["content": "4예요."]), "data: [DONE]"])])
    let toolAnswer = try await DS4Conversation(transport: toolTransport).turn(prompt: "2+2?", history: [], onDelta: { _ in }, fallback: fallback)
    let toolMessages = toolTransport.body(at: 1)["messages"] as? [[String: Any]] ?? []
    try require(toolAnswer == "4예요." && toolMessages.contains(where: { ($0["role"] as? String) == "tool"
        && ($0["tool_call_id"] as? String) == "call_1" && (($0["content"] as? String) ?? "").contains("4") }),
        "calculate result is returned as a tool message before the final answer")

    let askTransport = FakeDS4Transport([.success([
        try chunk(["tool_calls": [["index": 0, "id": "call_2", "function": ["name": "ask_luna", "arguments": "{\"reason\":\"news\"}"]]]]),
        "data: [DONE]"
    ])])
    let askRecorder = DS4Recorder()
    let askAnswer = try await DS4Conversation(transport: askTransport).turn(prompt: "뉴스?", history: [],
        onDelta: { await askRecorder.delta($0) }, fallback: { _, _, _ in await askRecorder.fallback() })
    let askDeltas = await askRecorder.deltas
    let askFallbacks = await askRecorder.fallbacks
    try require(askAnswer == "ChatGPT answer" && askDeltas.isEmpty && askFallbacks == 1,
                "ask_luna falls back without emitting DS4 text")

    let downTransport = FakeDS4Transport([.failure(DS4Failure.connection)])
    let downRecorder = DS4Recorder()
    let down = DS4Conversation(transport: downTransport)
    let first = try await down.turn(prompt: "첫 질문", history: [], onDelta: { await downRecorder.delta($0) },
                                    fallback: { _, _, _ in await downRecorder.fallback() })
    let second = try await down.turn(prompt: "둘째 질문", history: [], onDelta: { await downRecorder.delta($0) },
                                     fallback: { _, _, _ in await downRecorder.fallback() })
    let downFallbacks = await downRecorder.fallbacks
    try require(first == "ChatGPT answer" && second == "ChatGPT answer" && downTransport.count == 1
                && downFallbacks == 2, "connection failure falls back and skips DS4 for 30 seconds")

    let partialTransport = FakeDS4Transport([.success([try chunk(["content": "앞부분"])])])
    let partialRecorder = DS4Recorder()
    do {
        _ = try await DS4Conversation(transport: partialTransport).turn(prompt: "질문", history: [],
            onDelta: { await partialRecorder.delta($0) }, fallback: { _, _, _ in await partialRecorder.fallback() })
        throw CheckError.failed("partial stream was accepted")
    } catch is DS4Failure {
        let partialDeltas = await partialRecorder.deltas
        let partialFallbacks = await partialRecorder.fallbacks
        try require(partialDeltas == ["앞부분"] && partialFallbacks == 0,
                    "failure after a delta throws without ChatGPT fallback")
    }

    try await ds4ToolsRanCheck()
    try ds4CancelReapCheck()
    try await ds4ContinuityAndEscalationCheck()
}

private func ds4ContinuityAndEscalationCheck() async throws {
    let instructions = DS4Conversation.systemMessage(profile: nil)
    try require(instructions.contains("ask_luna") && instructions.contains("카카오톡") && instructions.contains("화면"),
                "DS4 system message instructs ask_luna escalation for screen/app control")
    let now = Date()
    let old = TaskRecord(kind: .conversation, title: "이전", prompt: "옛날 얘기", target: "Darvis",
                         status: .completed, result: "옛날 답", createdAt: now.addingTimeInterval(-600))
    let kakao = TaskRecord(kind: .conversation, title: "카톡", prompt: "너가 내 카톡에 Alex (나) 한테 안녕하세요 보내봐", target: "Darvis",
                           status: .completed, result: "Mac이 사용 중이라 못 했어요.", createdAt: now.addingTimeInterval(-120))
    let fakeToken = "sk-" + "proj-" + String(repeating: "0", count: 20)
    let secret = TaskRecord(kind: .conversation, title: "비밀", prompt: "내 키는 \(fakeToken)", target: "Darvis",
                            status: .completed, result: "알겠어요", createdAt: now.addingTimeInterval(-60))
    let history = DS4Conversation.historyWithRecent([], records: [old, kakao, secret], since: now.addingTimeInterval(-300), excluding: nil)
    try require(history.count == 2 && history[0].text.contains("카톡") && history[1].id == kakao.id
                && history.allSatisfy { !$0.text.contains(fakeToken) },
                "historyWithRecent prepends post-reset recent turns and omits credentials (\(history))")
    let deduped = DS4Conversation.historyWithRecent(history, records: [old, kakao], since: now.addingTimeInterval(-300), excluding: nil)
    try require(deduped.count == 2, "historyWithRecent does not duplicate turns already in context")
    try require(DS4Conversation.isScreenEscalation(prompt: "카톡으로 나한테 안녕하세요 보내봐", reason: nil, history: [])
                && DS4Conversation.isScreenEscalation(prompt: "다시해봐", reason: nil, history: history)
                && DS4Conversation.isScreenEscalation(prompt: "응 해줘", reason: "카카오톡 앱 조작 필요", history: [])
                && !DS4Conversation.isScreenEscalation(prompt: "오늘 뉴스 알려줘", reason: "웹 검색", history: []),
                "isScreenEscalation detects screen/app control from prompt, ask_luna reason, or recent history")
    let screenAskTransport = FakeDS4Transport([.success([
        try chunk(["tool_calls": [["index": 0, "id": "call_screen", "function": ["name": "ask_luna", "arguments": "{\"reason\":\"카카오톡 메시지 전송\"}"]]]]),
        "data: [DONE]"
    ])])
    let sawScreenEscalation = LockedBox(false)
    let escalatedReply = try await DS4Conversation(transport: screenAskTransport).turn(prompt: "다시해봐", history: history, onDelta: { _ in }, fallback: { _, _, _ in
        sawScreenEscalation.set(DS4Conversation.escalatedForScreen)
        return "Sol handled"
    })
    try require(escalatedReply == "Sol handled" && sawScreenEscalation.value,
                "ask_luna passes escalatedForScreen=true to fallback for screen/app control escalations")
    let failingDS4 = DS4Conversation(transport: FakeDS4Transport([.failure(DS4Failure.connection)]))
    let failFlags = LockedBox<[Bool]>([])
    for _ in 0..<2 {
        _ = try await failingDS4.turn(prompt: "다시해봐", history: history, onDelta: { _ in }, fallback: { _, _, _ in
            failFlags.mutate { $0.append(DS4Conversation.escalatedForScreen) }
            return "Sol fallback"
        })
    }
    try require(failFlags.value == [true, true], "connection failure and down-cooldown fallbacks also set escalatedForScreen=true")
    print("PASS: DS4 recent-turn continuity and screen/app escalation")
}

private func ds4ToolsRanCheck() async throws {
    var failures: [String] = []
    let calculate = try chunk(["tool_calls": [["index": 0, "id": "call_c", "function": ["name": "calculate", "arguments": "{\"expression\":\"2+2\"}"]]]])
    let askLuna = try chunk(["tool_calls": [["index": 0, "id": "call_l", "function": ["name": "ask_luna", "arguments": "{\"reason\":\"news\"}"]]]])

    let failing = FakeDS4Transport([.success([calculate, "data: [DONE]"]), .failure(DS4Failure.stream)])
    let failingRecorder = DS4Recorder()
    var failingError: Error?
    do {
        _ = try await DS4Conversation(transport: failing).turn(prompt: "2+2?", history: [], onDelta: { _ in },
                                                               fallback: { _, _, _ in await failingRecorder.fallback() })
    } catch { failingError = error }
    let failingFallbacks = await failingRecorder.fallbacks
    if !(failingError is ConversationToolsRan && failingFallbacks == 0 && failing.count == 2) {
        failures.append("10a: tool ran then request failed -> \(String(describing: failingError)), fallbacks \(failingFallbacks), calls \(failing.count)")
    }

    let asking = FakeDS4Transport([.success([calculate, "data: [DONE]"]), .success([askLuna, "data: [DONE]"])])
    let askingRecorder = DS4Recorder()
    var askingError: Error?
    do {
        _ = try await DS4Conversation(transport: asking).turn(prompt: "2+2 뉴스?", history: [], onDelta: { _ in },
                                                              fallback: { _, _, _ in await askingRecorder.fallback() })
    } catch { askingError = error }
    let askingFallbacks = await askingRecorder.fallbacks
    if !(askingError is ConversationToolsRan && askingFallbacks == 0) {
        failures.append("10b: tool ran then ask_luna -> \(String(describing: askingError)), fallbacks \(askingFallbacks)")
    }

    let early = FakeDS4Transport([.failure(DS4Failure.stream)])
    let earlyRecorder = DS4Recorder()
    let earlyAnswer = try? await DS4Conversation(transport: early).turn(prompt: "질문", history: [], onDelta: { _ in },
                                                                        fallback: { _, _, _ in await earlyRecorder.fallback() })
    let earlyFallbacks = await earlyRecorder.fallbacks
    if !(earlyAnswer == "ChatGPT answer" && earlyFallbacks == 1) {
        failures.append("10c: no tool, first request failed -> \(String(describing: earlyAnswer)), fallbacks \(earlyFallbacks)")
    }
    try require(failures.isEmpty, "a failure after a tool ran is not retried by the fallback: " + failures.joined(separator: "; "))
    print("PASS: DS4 does not fall back after a tool ran (10a-c)")
}

private func ds4CancelReapCheck() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "trap \"\" TERM; while true; do :; done"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let gate = ChildExit.Gate(process)
    try process.run()
    gate.markStarted()
    defer { gate.requestStop(grace: 0.2) }
    let start = Date()
    gate.requestStop(grace: 0.35)
    let elapsed = Date().timeIntervalSince(start)
    let running = process.isRunning
    let again = Date()
    gate.join()
    let second = Date().timeIntervalSince(again)
    try require(!running && elapsed < 3, "a TERM-ignoring DS4 child is reaped after SIGKILL")
    try require(second < 0.5, "a second join returns without waiting")
}

func ds4LiveCheck() async throws {
    let body: [String: Any] = ["model": "deepseek-chat", "stream": true, "temperature": 0,
                               "max_tokens": 600, "messages": [["role": "user", "content": "미국 수도가 어디야?"]]]
    let start = Date()
    let transport = RemoteDS4Transport()
    do {
        var first: TimeInterval?
        var text = ""
        let lines = transport.lines(body: try JSONSerialization.data(withJSONObject: body))
        for try await line in lines {
            guard line.hasPrefix("data: ") else { continue }
            if line == "data: [DONE]" { break }
            guard let data = line.dropFirst(6).data(using: .utf8),
                  let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choice = (value["choices"] as? [[String: Any]])?.first,
                  let delta = choice["delta"] as? [String: Any] else { throw DS4Failure.stream }
            if let content = delta["content"] as? String, !content.isEmpty {
                if first == nil { first = Date().timeIntervalSince(start) }
                text += content
            }
        }
        guard let first else { throw DS4Failure.stream }
        print(String(format: "DS4 live first token %.2f s, total %.2f s: %@", first, Date().timeIntervalSince(start), text))
    } catch {
        print("DS4 down → fallback path")
    }
}

func ds4LiveTurnCheck() async throws {
    let tools = ConversationTools { call in
        switch call {
        case .weather, .calculate: return try await ConversationTools.run(call)
        default: return "이 점검에서는 실행하지 않았어요."
        }
    }
    let conversation = DS4Conversation(tools: tools)
    for prompt in ["미국 수도가 어디야?", "서울 지금 날씨 어때?", "오늘 코스피 얼마야?", "37 곱하기 48은?"] {
        let start = Date()
        let first = FirstDelta()
        let answer = try await conversation.turn(prompt: prompt, history: [], onDelta: { _ in await first.mark(start) },
                                                 fallback: { _, _, _ in "[LUNA]" })
        let firstText = await first.seconds.map { String(format: "%.2f s", $0) } ?? "-"
        print(String(format: "%@ | first %@ | total %.2f s | %@", prompt, firstText, Date().timeIntervalSince(start), answer))
    }
}

private actor FirstDelta {
    var seconds: TimeInterval?
    func mark(_ start: Date) { if seconds == nil { seconds = Date().timeIntervalSince(start) } }
}

func lunaLiveTurnCheck() async throws {
    let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
    let tools = ConversationTools { call in
        switch call {
        case .weather, .calculate: return try await ConversationTools.run(call)
        default: return "이 점검에서는 실행하지 않았어요."
        }
    }
    let server = CodexConversationServer(executable: executable, tools: tools)
    defer { Task { await server.stop() } }
    _ = try await server.turn(chain: UUID(), prompt: "안녕", history: [], effort: "low", onDelta: { _ in })
    for prompt in ["미국 수도가 어디야?", "서울 지금 날씨 어때?", "오늘 코스피 얼마야?", "37 곱하기 48은?"] {
        let start = Date()
        let first = FirstDelta()
        let answer = try await server.turn(chain: UUID(), prompt: prompt, history: [], effort: "low",
                                           onDelta: { _ in await first.mark(start) })
        let firstText = await first.seconds.map { String(format: "%.2f s", $0) } ?? "-"
        print(String(format: "%@ | first %@ | total %.2f s | %@", prompt, firstText, Date().timeIntervalSince(start), answer))
    }
}

private struct LunaDown: Error {}

func lunaFirstCheck() async throws {
    let ds4Reply: Result<[String], Error> = .success([try chunk(["content": "DS4 답"]), "data: [DONE]"])

    let quiet = FakeDS4Transport([ds4Reply])
    let lunaOK = try await DS4Conversation(transport: quiet).lunaFirst(prompt: "질문", history: [], onDelta: { _ in }) { _, _, onDelta in
        await onDelta("ChatGPT 답"); return "ChatGPT 답"
    }
    try require(lunaOK == "ChatGPT 답" && quiet.count == 0, "ChatGPT answers first and DS4 is not called")

    let recorder = DS4Recorder()
    let backup = FakeDS4Transport([ds4Reply])
    let rescued = try await DS4Conversation(transport: backup).lunaFirst(prompt: "질문", history: [],
        onDelta: { await recorder.delta($0) }) { _, _, _ in throw LunaDown() }
    let rescuedDeltas = await recorder.deltas
    try require(rescued == "DS4 답" && backup.count == 1 && rescuedDeltas == ["DS4 답"], "ChatGPT failure before text falls back to DS4")

    let spoken = FakeDS4Transport([ds4Reply])
    do {
        _ = try await DS4Conversation(transport: spoken).lunaFirst(prompt: "질문", history: [], onDelta: { _ in }) { _, _, onDelta in
            await onDelta("앞부분"); throw LunaDown()
        }
        throw CheckError.failed("partial ChatGPT answer was followed by DS4")
    } catch is LunaDown {
        try require(spoken.count == 0, "ChatGPT failure after text does not start DS4")
    }

    let toolRan = FakeDS4Transport([ds4Reply])
    do {
        _ = try await DS4Conversation(transport: toolRan).lunaFirst(prompt: "크롬에서 열어줘", history: [], onDelta: { _ in }) { _, _, _ in
            throw ConversationToolsRan(underlying: LunaDown())
        }
        throw CheckError.failed("a ChatGPT failure after a tool ran was replayed by DS4")
    } catch is ConversationToolsRan {
        try require(toolRan.count == 0, "ChatGPT failure after a tool ran does not start DS4")
    }

    let askLuna = try chunk(["tool_calls": [["index": 0, "id": "call_1", "type": "function",
                                              "function": ["name": "ask_luna", "arguments": "{\"reason\":\"web\"}"]]]])
    let handBack = FakeDS4Transport([.success([askLuna, "data: [DONE]"])])
    do {
        _ = try await DS4Conversation(transport: handBack).lunaFirst(prompt: "코스피", history: [], onDelta: { _ in }) { _, _, _ in
            throw LunaDown()
        }
        throw CheckError.failed("ask_luna during fallback did not surface ChatGPT's error")
    } catch is LunaDown {
        try require(handBack.count == 1, "ask_luna during fallback surfaces ChatGPT's error without looping")
    }
}

func lunaFirstLiveCheck() async throws {
    let broken = CodexConversationServer(executable: URL(fileURLWithPath: "/nonexistent/codex"))
    let start = Date()
    let answer = try await DS4Conversation().lunaFirst(prompt: "미국 수도가 어디야?", history: [], onDelta: { _ in }) { prompt, history, onDelta in
        try await broken.turn(chain: UUID(), prompt: prompt, history: history, effort: "low", onDelta: onDelta)
    }
    print(String(format: "LUNA_FIRST_LIVE fallback answered in %.2f s: %@", Date().timeIntervalSince(start), answer))
}
