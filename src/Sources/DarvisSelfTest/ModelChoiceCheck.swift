import Foundation
import Network
import DarvisCore
import DarvisHost

extension SelfTest {
    static func modelChoiceCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-model-choice-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try preferencesCheck()
        try await localModelsCheck()
        try await mcpServerCheck(root: root)
        try await claudeConversationCheck(root: root)
        try claudeNarrationCheck()
        try await fallbackCheck()
        try await toolsRanFallbackCheck()
        try await answerSourceCheck(root: root)
        try await alexChainCheck()
        try await alexChainOverlapCheck()
        print("DARVIS_MODEL_CHOICE_OK")
    }

    private static func answerSourceCheck(root: URL) async throws {
        let directory = root.appendingPathComponent("answer-source")
        let store = try TaskStore(directory: directory)
        let conversation = LocalConversation { prompt, _, _, _ in
            let parts = prompt.split(separator: ">").map(String.init)
            ConversationAnswer.requested(parts[0])
            ConversationAnswer.answered(parts[1])
            return "답: \(prompt)"
        }
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: directory)
        func ask(_ prompt: String) async throws -> TaskRecord {
            let task = try await host.submit(.init(kind: .conversation, prompt: prompt, target: "Darvis"))
            return try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        }
        let same = try await ask("claude>claude")
        try require(same.answeredBy == AnswerSource(model: "claude", requested: "claude") && same.answeredBy?.isStandIn == false
            && same.answeredBy?.label == "Claude가 답함", "chosen model answering is recorded plainly")
        let standIn = try await ask("claude>gpt")
        try require(standIn.answeredBy?.isStandIn == true && standIn.answeredBy?.label == "Claude 응답 실패 · GPT가 대신 답함",
                    "a GPT stand-in for Claude is marked")
        let local = try await ask("gpt>local")
        try require(local.answeredBy?.label == "GPT 응답 실패 · 로컬 모델이 대신 답함", "a DS4 stand-in for GPT is marked")
        let reference = LocalConversation { _, _, _, _ in throw CheckError.failed("reference must not reach a model") }
        let answer = ConversationAnswer()
        _ = try await ConversationAnswer.$current.withValue(answer) {
            try await reference.reply(to: "영어 원문의 첫 단어만 말해 줘",
                                      context: [.init(role: .user, text: "다음 문장을 한국어로 번역해 줘: Well-known birds sing."), .init(role: .assistant, text: "잘 알려진 새들이 노래합니다.")])
        }
        try require(answer.source?.model == "darvis" && answer.source?.isStandIn == false && answer.source?.label == "Darvis가 바로 답함",
                    "answers made by Darvis itself are not called a stand-in")
        try require(ConversationAnswer().source == nil, "no engine, no label")
        var record = same
        record.answeredBy = nil
        let legacy = try JSONEncoder().encode(record)
        try require(try JSONDecoder().decode(TaskRecord.self, from: legacy).answeredBy == nil, "records from older apps decode without a source")
        let reopened = try TaskStore(directory: directory)
        try require(await reopened.get(standIn.id)?.answeredBy?.isStandIn == true, "the source survives a restart")
    }

    private static func claudeNarrationCheck() throws {
        func stream(_ type: String, _ body: String) -> String {
            #"{"type":"stream_event","event":{"type":"\#(type)","index":0,\#(body)},"session_id":"s","parent_tool_use_id":null}"#
        }
        let start = #"{"type":"system","subtype":"init","session_id":"s"}"#
        let narration = [stream("content_block_start", #""content_block":{"type":"text","text":""}"#),
                         stream("content_block_delta", #""delta":{"type":"text_delta","text":"Still loading; look again."}"#),
                         stream("content_block_start", #""content_block":{"type":"tool_use","id":"t","name":"look_at_screen","input":{}}"#),
                         stream("content_block_start", #""content_block":{"type":"text","text":""}"#),
                         stream("content_block_delta", #""delta":{"type":"text_delta","text":"ESPN을 열고 가리켰어요."}"#)]
        var parser = ClaudeStreamParser(sessionID: "s")
        for line in [start] + narration { _ = try parser.receive(line) }
        _ = try parser.receive(#"{"type":"result","subtype":"success","is_error":false,"result":"ESPN을 열고 가리켰어요.","session_id":"s"}"#)
        try require(try parser.answer() == "ESPN을 열고 가리켰어요.", "text before a tool call is dropped from the answer")
        var noResult = ClaudeStreamParser(sessionID: "s")
        for line in [start] + narration { _ = try noResult.receive(line) }
        _ = try noResult.receive(#"{"type":"result","subtype":"success","is_error":false,"session_id":"s"}"#)
        try require(try noResult.answer() == "ESPN을 열고 가리켰어요.", "without a result field the text after the last tool call is the answer")
    }

    private static func speechLanguagesCheck() throws {
        try require(SpeechLanguages.parse(nil) == ["ko", "en"] && SpeechLanguages.parse("") == ["ko", "en"], "no choice listens for Korean and English")
        try require(SpeechLanguages.parse("ja,ko,xx, en") == ["ko", "en", "ja"], "unknown codes dropped, display order kept")
        try require(SpeechLanguages.parse("xx") == ["ko", "en"], "nothing known falls back to the defaults")
        let store = ScratchDefaults.suite("darvis-speech-languages-\(UUID())")!
        SpeechLanguages.save(["fr", "ja"], to: store)
        try require(SpeechLanguages.current(store) == ["ja", "fr"] && SpeechLanguages.locale(store) == "ja-JP", "saved choice and on-device locale")
        SpeechLanguages.save([], to: store)
        try require(SpeechLanguages.current(store) == ["ko", "en"], "an empty choice is never stored")
    }

    private static func preferencesCheck() throws {
        try speechLanguagesCheck()
        let suite = "darvis.selftest.model-choice.\(UUID().uuidString)"
        guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("suite defaults") }
        defer { ScratchDefaults.discard(suite) }
        try require(ModelPreferences(defaults: defaults, guest: false).speech == .mac, "no local model computer → this Mac listens")
        MachineRegistry.save([Machine(id: "box", name: "Box", sshHost: "box", roles: [.localModel])], to: defaults)
        var preferences = ModelPreferences(defaults: defaults)
        try require(preferences.conversation == .gpt && preferences.coding == .codex && preferences.speech == .remote,
                    "missing model choices fall back to GPT, Codex and Studio Whisper")
        defaults.set("gemini", forKey: ModelPreferences.conversationKey)
        defaults.set("cursor", forKey: ModelPreferences.codingKey)
        defaults.set("cloud", forKey: ModelPreferences.speechKey)
        preferences = ModelPreferences(defaults: defaults)
        try require(preferences.conversation == .gpt && preferences.coding == .codex && preferences.speech == .remote,
                    "unknown model choices fall back to the defaults")
        defaults.set("claude", forKey: ModelPreferences.conversationKey)
        defaults.set("claude", forKey: ModelPreferences.codingKey)
        defaults.set("mac", forKey: ModelPreferences.speechKey)
        preferences = ModelPreferences(defaults: defaults)
        try require(preferences.conversation == .claude && preferences.coding == .claude && preferences.speech == .mac,
                    "stored choices are read back")
        defaults.set("antigravity", forKey: ModelPreferences.conversationKey)
        try require(ModelPreferences(defaults: defaults).conversation == .antigravity, "Antigravity choice is read back")
        defaults.set("local", forKey: ModelPreferences.conversationKey)
        try require(ModelPreferences(defaults: defaults).conversation == .local
                    && ModelPreferences.Conversation.allCases.map(\.title) == ["GPT", "Claude", "Antigravity", "로컬 모델"]
                    && ModelPreferences.Coding.allCases.map(\.title) == ["Codex", "Claude Code"]
                    && ModelPreferences.Speech.allCases.map(\.title) == ["\(MachineRegistry.name(for: .localModel)) Whisper", "이 Mac", "xAI (Grok)"],
                    "a change is read at the next request; Korean titles")
    }

    private static func localModelsCheck() async throws {
        let base = { LocalModels.normalizedBase($0)?.absoluteString }
        try require(base("localhost:11434") == "http://localhost:11434/v1" && base("http://127.0.0.1:1234/v1/") == "http://127.0.0.1:1234/v1"
                    && base("https://box.lan/api/v1/chat/completions") == "https://box.lan/api/v1"
                    && base("http://h:8080/v1/models?x=1") == "http://h:8080/v1",
                    "an address becomes the server root: scheme and /v1 added, a path kept, endpoints and query cut")
        try require(base("") == nil && base("ftp://h/v1") == nil && base("file:///tmp") == nil && base("http://user:pw@h:1/v1") == nil
                    && base("local host") == nil, "blank, non-http, credentialed or spaced addresses are refused")
        let suite = "app.darvis.local-models-check.\(UUID().uuidString)"
        guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("suite defaults") }
        defer { ScratchDefaults.discard(suite) }
        try require(LocalModels.all(defaults, guest: false).isEmpty && LocalModels.selected(defaults, guest: false) == nil,
                    "with no local model machine (Settings → 컴퓨터) and nothing added, there is no local model")
        MachineRegistry.save([Machine(id: "box", name: "Box", sshHost: "box", roles: [.localModel])], to: defaults)
        guard let studio = LocalModels.remote(MachineRegistry.load(defaults)) else { throw CheckError.failed("machine DS4") }
        try require(studio.name == "Box DS4" && studio.isRemote, "the machine's DS4 is named after the machine")
        try require(LocalModels.all(defaults, guest: false) == [studio] && LocalModels.selected(defaults, guest: false) == studio,
                    "with nothing added, Studio DS4 is the only and chosen local model")
        try require(LocalModels.all(defaults, guest: true).isEmpty && LocalModels.selected(defaults, guest: true) == nil,
                    "a guest build has no Studio DS4")
        let ollama = LocalModel(name: "Ollama", baseURL: "http://localhost:11434/v1", model: "qwen3:32b")
        LocalModels.save(ollama, to: defaults)
        try require(LocalModels.all(defaults, guest: false) == [studio, ollama]
                    && LocalModels.selected(defaults, guest: false) == ollama, "an added server is listed after Studio and chosen")
        LocalModels.save(LocalModel(id: ollama.id, name: "Renamed", baseURL: ollama.baseURL, model: ollama.model), to: defaults)
        try require(LocalModels.added(defaults).map(\.name) == ["Renamed"], "saving the same id replaces it")
        LocalModels.remove(ollama.id, from: defaults)
        try require(LocalModels.added(defaults).isEmpty && LocalModels.selected(defaults, guest: false) == studio,
                    "removing the chosen one goes back to Studio DS4")
        defaults.set(Data("not json".utf8), forKey: LocalModels.listKey)
        try require(LocalModels.all(defaults, guest: false) == [studio], "a broken stored list reads as none added")

        let seen = Box<URLRequest?>(nil)
        let list = try await LocalModels.models(at: URL(string: "http://h:1/v1")!) { request in
            seen.value = request
            return (Data(#"{"object":"list","data":[{"id":"qwen3:32b"},{"id":"llama3.2"},{"id":""}]}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        try require(list == ["qwen3:32b", "llama3.2"] && seen.value?.url?.absoluteString == "http://h:1/v1/models"
                    && seen.value?.httpMethod ?? "GET" == "GET", "the model list is GET <base>/models and keeps non-empty ids")
        for (status, body) in [(404, "{}"), (200, "<html>")] {
            do {
                _ = try await LocalModels.models(at: URL(string: "http://h:1/v1")!) { request in
                    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
                }
                throw CheckError.failed("a \(status) answer was taken as a model list")
            } catch is LocalModelFailure {}
        }

        let sent = Box<[Data]>([])
        let transport = RecordingDS4(sent: sent)
        let qwen = LocalModel(name: "Ollama", baseURL: "http://localhost:11434/v1", model: "qwen3:32b")
        _ = try await DS4Conversation(transport: transport, selection: { qwen })
            .turn(prompt: "안녕", history: [], onDelta: { _ in }, fallback: { _, _, _ in "fallback" })
        let plain = try JSONSerialization.jsonObject(with: sent.value.last ?? Data()) as? [String: Any]
        let names = { (payload: [String: Any]?) in
            (payload?["tools"] as? [[String: Any]] ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        }
        try require(plain?["model"] as? String == "qwen3:32b" && !names(plain).contains("change_setting") && names(plain).contains("ask_luna"),
                    "the chosen local model is named in the request; no settings tools without a settings host")
        let memory = ConversationMemory(directory: FileManager.default.temporaryDirectory.appendingPathComponent("local-models-\(UUID())"))
        let tools = ConversationTools(memory: memory, settings: NoSettings())
        _ = try await DS4Conversation(transport: transport, tools: tools, selection: { qwen })
            .turn(prompt: "안녕", history: [], onDelta: { _ in }, fallback: { _, _, _ in "fallback" })
        let withSettings = try JSONSerialization.jsonObject(with: sent.value.last ?? Data()) as? [String: Any]
        try require(Set(ConversationTools.settingsNames).isSubset(of: Set(names(withSettings))),
                    "a local model can change settings in conversation when the host can (change_setting, undo_setting, setting_options)")
        let renamed = try JSONSerialization.jsonObject(with: LocalModelTransport.naming(Data(#"{"model":"deepseek-chat","stream":true}"#.utf8), "qwen3:32b")) as? [String: Any]
        try require(renamed?["model"] as? String == "qwen3:32b" && renamed?["stream"] as? Bool == true
                    && LocalModelTransport.naming(Data("x".utf8), "m") == Data("x".utf8),
                    "the transport names the request after the server it sends to; a non-JSON body is left alone")
        print("PASS: local models (address, list, choice, model list, request)")
    }

    private static func mcpServerCheck(root: URL) async throws {
        let memory = ConversationMemory(directory: root.appendingPathComponent("memory", isDirectory: true))
        let tools = ConversationTools(confirmationWindow: 5, memory: memory, perform: { call in "fake: \(call)" })
        let server = ConversationMCPServer(tools: tools)
        defer { Task { await server.stop() } }
        let confirmations = ConfirmationScript()
        let grant = try await server.open(prompt: "테스트", confirm: { approval in await confirmations.next(approval) })
        try require(grant.url.host == "127.0.0.1" && grant.url.path == "/mcp" && grant.token.count == 64
                    && grant.token.allSatisfy(\.isHexDigit), "the tool server listens on 127.0.0.1 with a 32-byte token per turn")
        let port = UInt16(grant.url.port ?? 0)

        func rpc(_ method: String, _ params: [String: Any]? = nil, id: Int? = 1, token: String? = grant.token,
                 extraHeaders: [String] = []) async throws -> (Int, [String: Any]?) {
            var object: [String: Any] = ["jsonrpc": "2.0", "method": method]
            if let id { object["id"] = id }
            if let params { object["params"] = params }
            let body = try JSONSerialization.data(withJSONObject: object)
            var head = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: application/json\r\nAccept: application/json, text/event-stream\r\nContent-Length: \(body.count)\r\n"
            if let token { head += "Authorization: Bearer \(token)\r\n" }
            for header in extraHeaders { head += header + "\r\n" }
            let (status, reply) = try await rawHTTP(port: port, Data((head + "\r\n").utf8) + body)
            return (status, reply.isEmpty ? nil : try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        }
        func toolCall(_ name: String, _ arguments: [String: Any], token: String = grant.token) async throws -> (text: String, isError: Bool) {
            let (status, reply) = try await rpc("tools/call", ["name": name, "arguments": arguments], token: token)
            guard status == 200, let result = reply?["result"] as? [String: Any],
                  let content = result["content"] as? [[String: Any]], let text = content.first?["text"] as? String,
                  let isError = result["isError"] as? Bool else { throw CheckError.failed("tools/call \(name) reply shape: \(status) \(String(describing: reply))") }
            return (text, isError)
        }

        let (initStatus, initReply) = try await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                                                   "clientInfo": ["name": "selftest", "version": "1"]])
        let initResult = initReply?["result"] as? [String: Any]
        try require(initStatus == 200 && initResult?["protocolVersion"] as? String == "2025-06-18"
                    && (initResult?["capabilities"] as? [String: Any])?["tools"] != nil
                    && (initResult?["serverInfo"] as? [String: Any])?["name"] as? String == "darvis",
                    "initialize echoes the protocol version and offers tools")
        let (notifyStatus, notifyReply) = try await rpc("notifications/initialized", id: nil)
        try require(notifyStatus == 202 && notifyReply == nil, "notifications get 202 with no body")
        let (listStatus, listReply) = try await rpc("tools/list", id: 2)
        let names = (((listReply?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        try require(listStatus == 200 && names == ConversationTools.names && names.contains("remember") && names.contains("get_weather")
                    && !names.contains("look_at_screen"),
                    "tools/list gives the shared Darvis tools (\(names.count)), no computer tools without computer control")
        let listed = ((listReply?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.first
        try require(listed?["inputSchema"] is [String: Any] && listed?["type"] == nil, "tool entries are MCP-shaped (name, description, inputSchema)")

        let rememberGrant = try await server.open(prompt: "기억", confirm: { _ in .accepted })
        let remembered = try await toolCall("remember", ["text": "테스트 과일은 파란사과예요."], token: rememberGrant.token)
        await server.close(rememberGrant)
        let stored = await memory.snapshot().facts.map(\.text)
        try require(!remembered.isError && remembered.text.hasPrefix("기억했어요") && stored.contains("테스트 과일은 파란사과예요."),
                    "tools/call remember stores in the isolated memory")
        let calculated = try await toolCall("calculate", ["expression": "(12 + 3) / 5"])
        try require(!calculated.isError && calculated.text.hasPrefix("fake: calculate"), "tools/call reaches the shared perform path")
        let bad = try await toolCall("calculate", ["expression": "1+1", "extra": true])
        let unknown = try await toolCall("run_shell", ["command": "ls"])
        try require(bad.isError && bad.text.contains("인수가 올바르지") && unknown.isError && unknown.text.contains("등록되지 않은 도구"),
                    "bad arguments and unregistered tools come back as tool errors")
        let computer = try await toolCall("click", ["x": 1, "y": 1])
        try require(computer.isError && computer.text.contains("등록되지 않은 도구"), "computer tools are refused without computer control")

        await confirmations.set([.declined, .accepted])
        let declined = try await toolCall("textedit_new_document", [:])
        let accepted = try await toolCall("textedit_new_document", [:])
        let asked = await confirmations.asked
        try require(declined.isError && declined.text == ConversationTools.declined && !accepted.isError && accepted.text.hasPrefix("fake: newDocument")
                    && asked == ["텍스트 편집기에서 새 문서 만들기", "텍스트 편집기에서 새 문서 만들기"],
                    "approval tools ask the turn's on-screen confirmation; declined does not run")
        let noConfirm = try await server.open(prompt: "확인 없음", confirm: nil)
        let refused = try await toolCall("textedit_new_document", [:], token: noConfirm.token)
        try require(refused.isError && refused.text.contains("확인을 받을 수 없어"), "without a confirmation gate approval tools do not run")
        await server.close(noConfirm)

        let (noToken, _) = try await rpc("tools/list", token: nil)
        let (wrongToken, _) = try await rpc("tools/list", token: String(repeating: "0", count: 64))
        try require(noToken == 401 && wrongToken == 401, "requests without the turn's bearer token get 401")
        let (getStatus, _) = try await rawHTTP(port: port, Data("GET /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(grant.token)\r\n\r\n".utf8))
        let (otherPath, _) = try await rawHTTP(port: port, Data("POST /other HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(grant.token)\r\nContent-Length: 2\r\n\r\n{}".utf8))
        try require(getStatus == 405 && otherPath == 404, "GET /mcp gets 405; other paths 404")
        let (oversize, _) = try await rawHTTP(port: port, Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(grant.token)\r\nContent-Type: application/json\r\nContent-Length: \(ConversationMCPServer.maximumBodyBytes + 1)\r\n\r\n".utf8))
        let (chunked, _) = try await rawHTTP(port: port, Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n".utf8))
        try require(oversize == 413 && chunked == 411, "bodies over 256 KB are refused (413) before reading; chunked bodies are refused")
        let (foreign, _) = try await rpc("tools/list", extraHeaders: ["Origin: https://evil.example"])
        try require(foreign == 403, "a non-loopback Origin is refused")

        let budget = try await server.open(prompt: "예산", confirm: nil)
        var last: (text: String, isError: Bool) = ("", false)
        for _ in 0..<ConversationTools.maximumCalls { last = try await toolCall("calculate", ["expression": "1 + 1"], token: budget.token) }
        try require(!last.isError, "the first \(ConversationTools.maximumCalls) calls of a turn run")
        let over = try await toolCall("calculate", ["expression": "1 + 1"], token: budget.token)
        try require(over.isError && over.text.hasPrefix("tool budget exceeded"), "call \(ConversationTools.maximumCalls + 1) of a turn is refused")
        let called = await server.close(budget)
        let (closed, _) = try await rpc("tools/list", token: budget.token)
        try require(called.count == ConversationTools.maximumCalls + 1 && closed == 401, "a closed turn's token stops working and reports its calls")
        await server.close(grant)
    }

    static func rawHTTP(port: UInt16, _ request: Data) async throws -> (Int, Data) {
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "selftest.raw-http")
        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            func finish(_ result: Result<(Int, Data), Error>) {
                guard once.take() else { return }
                connection.cancel()
                continuation.resume(with: result)
            }
            var received = Data()
            func read() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
                    if let data { received.append(data) }
                    if complete || error != nil {
                        guard let end = received.range(of: Data("\r\n\r\n".utf8)),
                              let line = String(data: received[..<end.lowerBound], encoding: .utf8)?.split(separator: "\r\n").first,
                              let status = Int(line.split(separator: " ").dropFirst().first ?? "") else {
                            finish(.failure(CheckError.failed("no HTTP response"))); return
                        }
                        finish(.success((status, Data(received[end.upperBound...]))))
                    } else { read() }
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: request, completion: .contentProcessed { _ in })
                    read()
                case .failed(let error): finish(.failure(error))
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 10) { finish(.failure(CheckError.failed("raw HTTP timed out"))) }
        }
    }

    static let fakeClaude = #"""
    #!/bin/bash
    dir="$(cd "$(dirname "$0")" && pwd)"
    n=$(ls "$dir"/argv-* 2>/dev/null | wc -l | tr -d ' ')
    printf '%s\n' "$@" > "$dir/argv-$n"
    cat > "$dir/stdin-$n"
    pwd > "$dir/cwd-$n"
    env > "$dir/env-$n"
    sid=""; prev=""; resume=0
    for a in "$@"; do
      if [ "$prev" = "--session-id" ]; then sid="$a"; fi
      if [ "$prev" = "--resume" ]; then sid="$a"; resume=1; fi
      prev="$a"
    done
    if [ -f "$dir/fail" ]; then echo "synthetic failure" >&2; exit 1; fi
    if [ -f "$dir/gone" ] && [ $resume = 1 ]; then
      echo "No conversation found with session ID: $sid" >&2
      echo '{"type":"result","subtype":"error_during_execution","is_error":true,"num_turns":0,"session_id":"00000000-0000-0000-0000-000000000000"}'
      exit 1
    fi
    echo '{"type":"system","subtype":"init","session_id":"'$sid'","tools":["WebFetch","WebSearch","mcp__darvis__remember"],"mcp_servers":[{"name":"darvis","status":"connected"}]}'
    echo '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}},"session_id":"'$sid'","parent_tool_use_id":null}'
    echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"안녕하세요"}},"session_id":"'$sid'","parent_tool_use_id":null}'
    echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":", Darvis예요."}},"session_id":"'$sid'","parent_tool_use_id":null}'
    echo '{"type":"assistant","message":{"content":[{"type":"text","text":"안녕하세요, Darvis예요."}]},"session_id":"'$sid'"}'
    echo '{"type":"result","subtype":"success","is_error":false,"result":"안녕하세요, Darvis예요.","session_id":"'$sid'"}'
    """#

    private static func claudeConversationCheck(root: URL) async throws {
        let bin = root.appendingPathComponent("fake-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("claude")
        try fakeClaude.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let memory = ConversationMemory(directory: root.appendingPathComponent("claude-memory", isDirectory: true))
        _ = try await memory.remember("사용자는 테스트 도시를 좋아해요.")
        let tools = ConversationTools(memory: memory, perform: { _ in "fake" })
        let work = root.appendingPathComponent("claude-work", isDirectory: true)
        let conversation = ClaudeConversation(executable: script, tools: tools, workingDirectory: work, timeout: .seconds(20),
                                              logDirectory: root.appendingPathComponent("logs", isDirectory: true))
        func argv(_ n: Int) throws -> [String] {
            try String(contentsOf: bin.appendingPathComponent("argv-\(n)"), encoding: .utf8).components(separatedBy: "\n").dropLast().map { $0 }
        }
        func stdin(_ n: Int) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(contentsOf: bin.appendingPathComponent("stdin-\(n)"))) as? [String: Any] ?? [:]
        }
        func value(after flag: String, in arguments: [String]) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        let chain = UUID()
        let history = [ConversationMessage(role: .user, text: "어제 질문"), ConversationMessage(role: .assistant, text: "어제 답")]
        let deltas = DeltaLog()
        let answer = try await conversation.turn(chain: chain, prompt: "안녕?", history: history) { await deltas.add($0) }
        let first = try argv(0)
        let seen = await deltas.items
        try require(answer == "안녕하세요, Darvis예요." && seen == ["안녕하세요", "안녕하세요, Darvis예요."],
                    "the answer streams as partial text deltas and matches the result")
        let session = value(after: "--session-id", in: first) ?? ""
        try require(UUID(uuidString: session) != nil && !first.contains("--resume"), "the first turn starts a new session with --session-id")
        try require(value(after: "--tools", in: first) == "WebSearch,WebFetch" && value(after: "--allowedTools", in: first) == "WebSearch,WebFetch,mcp__darvis"
                    && value(after: "--permission-mode", in: first) == "dontAsk" && first.contains("--strict-mcp-config")
                    && value(after: "--setting-sources", in: first) == "" && first.contains("--no-chrome") && first.contains("--disable-slash-commands")
                    && first.contains("--include-partial-messages") && !first.contains("--dangerously-skip-permissions"),
                    "Claude gets web search and fetch plus the Darvis MCP tools, with no prompts and only the given settings")
        let toolValues = [value(after: "--tools", in: first) ?? "", value(after: "--allowedTools", in: first) ?? ""].joined(separator: ",")
            .split(separator: ",").map(String.init)
        try require(!toolValues.contains { ["Bash", "Edit", "Write", "Read", "Glob", "Grep", "NotebookEdit"].contains($0) },
                    "no Bash, Edit, Write or file tools are offered or allowed")
        let config = try JSONSerialization.jsonObject(with: Data((value(after: "--mcp-config", in: first) ?? "").utf8)) as? [String: Any]
        let darvis = (config?["mcpServers"] as? [String: Any])?["darvis"] as? [String: Any]
        let url = URL(string: darvis?["url"] as? String ?? "")
        let authorization = (darvis?["headers"] as? [String: String])?["Authorization"] ?? ""
        try require((config?["mcpServers"] as? [String: Any])?.count == 1 && darvis?["type"] as? String == "http"
                    && url?.host == "127.0.0.1" && url?.path == "/mcp" && authorization.hasPrefix("Bearer ") && authorization.count == 7 + 64,
                    "the strict MCP config holds only the loopback Darvis server with its bearer token")
        let system = first.firstIndex(of: "--system-prompt")
            .map { first[($0 + 1)...].prefix { !$0.hasPrefix("--") }.joined(separator: "\n") } ?? ""
        try require(system.contains("당신의 이름은 Darvis입니다") && system.contains("mcp__darvis__") && !system.contains("look_at_screen"),
                    "the system prompt is the Darvis soul plus how the tools are named (no screen tools without computer control)")
        let firstInput = try stdin(0)
        try require(firstInput["prompt"] as? String == "안녕?" && (firstInput["history"] as? [[String: Any]])?.count == 2
                    && ((firstInput["memory"] as? [[String: Any]])?.first?["text"] as? String) == "사용자는 테스트 도시를 좋아해요."
                    && firstInput["now"] is String && firstInput["today"] is String && firstInput["replyLanguage"] as? String == "Korean",
                    "the first message carries prompt, history, memory, time, date and reply language on stdin (not argv)")
        try require(!first.contains("안녕?"), "the prompt never appears in the process arguments")
        let cwd = try String(contentsOf: bin.appendingPathComponent("cwd-0"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try require(URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == work.resolvingSymlinksInPath().path,
                    "Claude runs in the empty scratch folder")
        try require(ClaudeConversation.environment(["ANTHROPIC_API_KEY": "x", "ANTHROPIC_AUTH_TOKEN": "y", "CLAUDECODE": "1", "PATH": "/bin"]) == ["PATH": "/bin"],
                    "API-key variables never reach the child, so the subscription login is used")

        _ = try await conversation.turn(chain: chain, prompt: "두 번째", history: history) { _ in }
        let second = try argv(1), secondInput = try stdin(1)
        try require(value(after: "--resume", in: second) == session && !second.contains("--session-id")
                    && secondInput["history"] == nil && secondInput["memory"] == nil,
                    "a later turn resumes the same session without resending history or unchanged memory")
        _ = try await memory.remember("새 테스트 사실이에요.")
        _ = try await conversation.turn(chain: chain, prompt: "세 번째", history: history) { _ in }
        try require(((try stdin(2))["memory"] as? [[String: Any]])?.count == 2, "changed memory is sent again")

        FileManager.default.createFile(atPath: bin.appendingPathComponent("gone").path, contents: Data())
        let recovered = try await conversation.turn(chain: chain, prompt: "네 번째", history: history) { _ in }
        try FileManager.default.removeItem(at: bin.appendingPathComponent("gone"))
        let retried = try argv(4), retriedInput = try stdin(4)
        let newSession = value(after: "--session-id", in: retried) ?? ""
        try require(value(after: "--resume", in: try argv(3)) == session && UUID(uuidString: newSession) != nil && newSession != session
                    && (retriedInput["history"] as? [[String: Any]])?.count == 2 && recovered == "안녕하세요, Darvis예요.",
                    "a resume whose session is gone starts a new session with the history as text")
        _ = try await conversation.turn(chain: chain, prompt: "다섯 번째", history: history) { _ in }
        try require(value(after: "--resume", in: try argv(5)) == newSession, "later turns resume the replacement session")
        _ = try await conversation.turn(chain: UUID(), prompt: "다른 대화", history: []) { _ in }
        let other = value(after: "--session-id", in: try argv(6)) ?? ""
        try require(UUID(uuidString: other) != nil && other != session && other != newSession, "another conversation gets its own session")

        FileManager.default.createFile(atPath: bin.appendingPathComponent("fail").path, contents: Data())
        do {
            _ = try await conversation.turn(chain: UUID(), prompt: "실패", history: []) { _ in }
            throw CheckError.failed("a failing CLI produced an answer")
        } catch let error as DarvisError {
            try require(error.localizedDescription.contains("Claude Code를 시작하지 못했어요"), "a CLI that stops before starting fails with a clear message")
        }
        try FileManager.default.removeItem(at: bin.appendingPathComponent("fail"))
        let before = (try FileManager.default.contentsOfDirectory(atPath: bin.path)).filter { $0.hasPrefix("argv-") }.count
        do {
            _ = try await conversation.turn(chain: UUID(), prompt: "비밀번호: hunter2abc1", history: []) { _ in }
            throw CheckError.failed("credential prompt was sent")
        } catch is DarvisError {}
        let after = (try FileManager.default.contentsOfDirectory(atPath: bin.path)).filter { $0.hasPrefix("argv-") }.count
        try require(before == after, "a prompt that looks like a credential never launches Claude")
    }

    private static func fallbackCheck() async throws {
        struct Synthetic: Error {}
        let deltas = DeltaLog()
        let answer = try await ConversationFallback.primaryFirst(onDelta: { await deltas.add($0) }) { _ in
            throw Synthetic()
        } fallback: { onDelta in
            await onDelta("GPT 답")
            return "GPT 답"
        }
        let fallbackDeltas = await deltas.items
        try require(answer == "GPT 답" && fallbackDeltas == ["GPT 답"], "Claude failing before any text falls back to GPT")
        do {
            _ = try await ConversationFallback.primaryFirst(onDelta: { _ in }) { onDelta in
                await onDelta("절반")
                throw Synthetic()
            } fallback: { _ in "중복 답" }
            throw CheckError.failed("fallback answered after the primary spoke")
        } catch is Synthetic {
            print("PASS: after Claude has spoken, its failure is shown instead of a second answer")
        }
    }

    private static func toolsRanFallbackCheck() async throws {
        struct Synthetic: Error {}
        var failures: [String] = []
        let fallbacks = LockedState(0)
        var rethrown = false
        do {
            _ = try await ConversationFallback.primaryFirst(onDelta: { _ in }) { _ in
                throw ConversationToolsRan(underlying: Synthetic())
            } fallback: { _ in fallbacks.withLock { $0 += 1 }; return "GPT 답" }
        } catch is ConversationToolsRan { rethrown = true } catch {}
        let afterTools = fallbacks.withLock { $0 }
        if !(rethrown && afterTools == 0) { failures.append("10d: tools ran -> rethrown \(rethrown), fallbacks \(afterTools)") }
        let plain = try? await ConversationFallback.primaryFirst(onDelta: { _ in }) { _ in
            throw Synthetic()
        } fallback: { _ in fallbacks.withLock { $0 += 1 }; return "GPT 답" }
        let afterPlain = fallbacks.withLock { $0 }
        if !(plain == "GPT 답" && afterPlain == 1) { failures.append("10d: plain error -> \(String(describing: plain)), fallbacks \(afterPlain)") }

        let start = #"{"type":"system","subtype":"init","session_id":"s"}"#
        let toolUse = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"remember","input":{}}]},"session_id":"s","parent_tool_use_id":null}"#
        let failed = #"{"type":"result","subtype":"error_during_execution","is_error":true,"session_id":"s"}"#
        var withTool = ClaudeStreamParser(sessionID: "s")
        for line in [start, toolUse, failed] { _ = try withTool.receive(line) }
        var toolError: Error?
        do { _ = try withTool.answer() } catch { toolError = error }
        if !(toolError is ConversationToolsRan) { failures.append("10e: tool_use then failure -> \(String(describing: toolError))") }
        var withoutTool = ClaudeStreamParser(sessionID: "s")
        for line in [start, failed] { _ = try withoutTool.receive(line) }
        var textError: Error?
        do { _ = try withoutTool.answer() } catch { textError = error }
        if case .failed? = textError as? ClaudeConversation.Failure {} else {
            failures.append("10e: no tool then failure -> \(String(describing: textError))")
        }
        try require(failures.isEmpty, "a failure after a tool ran is rethrown, not answered again: " + failures.joined(separator: "; "))
        print("PASS: Claude failures after a tool ran are not retried by the fallback (10d-e)")
    }

    static func claudeConversationLiveCheck() async throws {
        setbuf(stdout, nil)
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let executable = [home.appendingPathComponent(".local/bin/claude"), URL(fileURLWithPath: "/opt/homebrew/bin/claude")]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw CheckError.failed("claude CLI not found") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-live-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let memoryDirectory = root.appendingPathComponent("memory", isDirectory: true)
        let memory = ConversationMemory(directory: memoryDirectory)
        let tools = ConversationTools(memory: memory)
        let conversation = ClaudeConversation(executable: executable, tools: tools,
                                              workingDirectory: root.appendingPathComponent("work", isDirectory: true),
                                              logDirectory: root)
        print("memory folder (isolated): \(memoryDirectory.path)")
        let chain = UUID()
        var history: [ConversationMessage] = []
        func say(_ prompt: String) async throws -> (String, [String]) {
            let started = Date()
            let first = FirstDelta()
            let answer = try await conversation.turn(chain: chain, prompt: prompt, history: history) { _ in await first.mark() }
            let toolsUsed = await conversation.lastToolNames
            let firstText = await first.seconds(since: started)
            print("USER: \(prompt)\nCLAUDE: \(answer)\nTOOLS: \(toolsUsed.isEmpty ? "-" : toolsUsed.joined(separator: ", "))"
                  + "  first text \(String(format: "%.1f", firstText ?? -1)) s, total \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            history += [ConversationMessage(role: .user, text: prompt), ConversationMessage(role: .assistant, text: answer)]
            return (answer, toolsUsed)
        }
        let (time, _) = try await say("지금 몇 시야? 한 문장으로")
        try require(!time.isEmpty, "a plain turn answers")
        let (_, rememberTools) = try await say("테스트용 사실이야: 내가 좋아하는 테스트 과일은 파란사과야. 기억해 줘.")
        let afterRemember = await memory.snapshot().facts.map(\.text)
        print("memory now: \(afterRemember)")
        try require(rememberTools.contains("remember") && afterRemember.contains { $0.contains("파란사과") },
                    "Claude called the Darvis remember tool and the fact landed in the isolated memory")
        let (recalled, recallTools) = try await say("내가 좋아하는 테스트 과일이 뭐였지? recall 도구로 확인해서 한 문장으로 답해 줘.")
        try require(recalled.contains("파란사과"), "the next turn of the same session recalls it (tools: \(recallTools.joined(separator: ",")))")
        let (_, forgetTools) = try await say("방금 기억한 테스트 과일 사실은 잊어 줘.")
        let afterForget = await memory.snapshot().facts.map(\.text)
        print("memory now: \(afterForget)")
        try require(forgetTools.contains("forget") && !afterForget.contains { $0.contains("파란사과") }, "Claude called forget and the fact is gone")
        print("DARVIS_CLAUDE_CONVERSATION_LIVE_OK")
    }
}

private actor ConfirmationScript {
    private var queue: [ConversationConfirmation] = []
    private(set) var asked: [String] = []
    func set(_ decisions: [ConversationConfirmation]) { queue = decisions }
    func next(_ approval: CodexApprovalRequest) -> ConversationConfirmation {
        asked.append(approval.command ?? "")
        return queue.isEmpty ? .declined : queue.removeFirst()
    }
}

private actor DeltaLog {
    private(set) var items: [String] = []
    func add(_ text: String) { items.append(text) }
}

private actor FirstDelta {
    private var at: Date?
    func mark() { if at == nil { at = Date() } }
    func seconds(since start: Date) -> Double? { at.map { $0.timeIntervalSince(start) } }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}

private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private struct RecordingDS4: DS4Transport {
    let sent: Box<[Data]>
    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        sent.value.append(body)
        return AsyncThrowingStream { continuation in
            continuation.yield(#"data: {"choices":[{"delta":{"content":"네"}}]}"#)
            continuation.yield("data: [DONE]")
            continuation.finish()
        }
    }
}

private struct NoSettings: SettingsChanging {
    func pin(_ call: SettingsCall) -> SettingsPin? { nil }
    func perform(_ call: SettingsCall) async -> String { "" }
    func perform(_ pin: SettingsPin) async -> String { "" }
}
