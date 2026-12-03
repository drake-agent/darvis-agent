import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost

extension SelfTest {
    static func pointAskCheck() async throws {
        try await toolActivityCheck()
        try await pointingChecks()
        try await agentBriefChecks()
        try pointAskVerificationCheck()
        print("DARVIS_POINT_ASK_OK: tool chips, agent tool line, live activity overlay, strokes, crops, markers, deictic, attachment coding, prune, host turn, brief prompt/accept/fallback/timeout/credential, host brief + images")
    }

    static func toolActivityCheck() async throws {
        try require(ToolActivity.chip(forTool: "mcp__darvis__look_at_screen") == "화면 보는 중"
                    && ToolActivity.chip(forTool: "WebSearch") == "검색 중" && ToolActivity.chip(forTool: "webSearch") == "검색 중"
                    && ToolActivity.chip(forTool: "click") == "클릭 중" && ToolActivity.chip(forTool: "type_text") == "입력 중"
                    && ToolActivity.chip(forTool: "scroll") == "스크롤 중" && ToolActivity.chip(forTool: "open_any_app") == "앱 여는 중"
                    && ToolActivity.chip(forTool: "remember") == nil && ToolActivity.agentChip(.claude) == "Claude Code 일하는 중",
                    "tool names map to the conversation chips")
        try require(ToolActivity.line(tool: "Read", input: ["file_path": "/Users/x/site/index.html"]) == "Read · index.html"
                    && ToolActivity.line(tool: "Bash", input: ["command": "npm run dev\n  --port 3000"]) == "Bash · npm run dev --port 3000"
                    && ToolActivity.line(tool: "Glob", input: [:]) == "Glob",
                    "agent tool line shows the tool and its short argument")
        var parser = ClaudeStreamParser(sessionID: "s")
        _ = try parser.receive(#"{"type":"system","subtype":"init","session_id":"s"}"#)
        _ = try parser.receive(#"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","name":"mcp__darvis__look_at_screen"}}}"#)
        try require(parser.takeStartedTool() == "mcp__darvis__look_at_screen" && parser.takeStartedTool() == nil,
                    "Claude stream reports the tool it starts once")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-point-ask-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory), gate = ActivityGate()
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [],
                              conversation: .init { _, _, _, _ in
                                  await ConversationTools.activity?("mcp__darvis__look_at_screen")
                                  await gate.wait()
                                  return "봤어요."
                              }, approvalDirectory: directory)
        let record = try await host.submit(.init(kind: .conversation, prompt: "이거 뭐야", target: "Darvis"))
        var visible: TaskRecord?
        for _ in 0..<200 {
            visible = try await host.listTasks().first { $0.id == record.id }
            if visible?.activity != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(visible?.activity == "화면 보는 중", "running conversation lists its live tool chip")
        try require(await store.get(record.id)?.activity == nil, "the chip is never written to the task store")
        await gate.open()
        for _ in 0..<200 {
            if await store.get(record.id)?.status == .completed { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(try await host.listTasks().first { $0.id == record.id }?.activity == nil, "a finished conversation drops its chip")
        let weatherGate = ActivityGate()
        let weatherHost = HostClient(store: try TaskStore(directory: directory.appendingPathComponent("weather")), codexExecutable: nil, allowedProjects: [],
                                     conversation: .init(responder: { _, _, _, _ in "모델" }, weather: { _ in
                                         await weatherGate.wait(); throw DarvisError.invalidRequest
                                     }), approvalDirectory: directory)
        let weather = try await weatherHost.submit(.init(kind: .conversation, prompt: "서울 날씨 어때", target: "Darvis"))
        var marked: String?
        for _ in 0..<200 {
            marked = try await weatherHost.listTasks().first { $0.id == weather.id }?.activity
            if marked != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await weatherGate.open()
        try require(marked == ToolActivity.directAnswer && LocalConversation.answersDirectly("서울 날씨 어때", context: [], pointed: false)
                    && !LocalConversation.answersDirectly("서울 날씨 어때", context: [], pointed: true)
                    && !LocalConversation.answersDirectly("오늘 기분이 어때", context: [], pointed: false),
                    "weather and quoting turns are marked as direct answers; pointed or ordinary turns are not")
    }
}

extension SelfTest {
    static func pointAskLiveCheck(keep: URL?) async throws {
        setbuf(stdout, nil)
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let executable = [home.appendingPathComponent(".local/bin/claude"), URL(fileURLWithPath: "/opt/homebrew/bin/claude")]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw CheckError.failed("claude CLI not found") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-point-ask-live-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let picture = try syntheticPointing(digit: 7, base: root)
        if let keep {
            try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
            let copy = keep.appendingPathComponent("point-ask-live-ref-1.png")
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: picture.path), to: copy)
            print("picture sent: \(copy.path)")
        }
        let memory = ConversationMemory(directory: root.appendingPathComponent("memory", isDirectory: true))
        let conversation = ClaudeConversation(executable: executable, tools: ConversationTools(memory: memory),
                                              workingDirectory: root.appendingPathComponent("work", isDirectory: true), logDirectory: root)
        let started = Date()
        let answer = try await ConversationTurn.$attachments.withValue([picture]) {
            try await conversation.turn(chain: UUID(), prompt: "이거 숫자 뭐야 [이미지 1]", history: [], voice: true) { _ in }
        }
        print("USER: 이거 숫자 뭐야 [이미지 1]\nCLAUDE: \(answer)  (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)")
        try require(answer.contains("7") || answer.contains("칠"), "Claude saw the circled 7 in the pointed picture")
        let words = "클로드한테 이 숫자를 제목으로 쓰는 README 만들어 달라고 해 [이미지 1]"
        let briefStarted = Date()
        let brief = await AgentBrief.write(words: words, request: "이 숫자를 제목으로 쓰는 README 만들어 줘 [이미지 1]", agent: "Claude Code",
                                           context: .init(frontmost: "Preview · synthetic.png"), attachments: [picture],
                                           writer: AgentBrief.claudeWriter(executable: executable, directory: root.appendingPathComponent("brief"),
                                                                           log: ProcessLog(directory: root, name: "agent-brief")))
        print("BRIEF (\(brief.byModel ? "model" : "fallback"), \(String(format: "%.1f", Date().timeIntervalSince(briefStarted))) s):\n\(brief.text)")
        try require(brief.byModel && brief.text.hasSuffix("원문: \(words)") && brief.text.contains(picture.path),
                    "the real model wrote a brief within 12 s; words and picture path end it")
        if CommandLine.arguments.contains("--luna"),
           let codex = [home.appendingPathComponent(".local/bin/codex"), URL(fileURLWithPath: "/opt/homebrew/bin/codex")]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            let server = CodexConversationServer(executable: codex, tools: ConversationTools(memory: memory), logDirectory: root)
            let lunaStarted = Date()
            let luna = try await ConversationTurn.$attachments.withValue([picture]) {
                try await server.turn(chain: UUID(), prompt: "이거 숫자 뭐야 [이미지 1]", history: [], effort: "low", voice: true) { _ in }
            }
            await server.stop()
            print("LUNA: \(luna)  (\(String(format: "%.1f", Date().timeIntervalSince(lunaStarted))) s)")
            try require(luna.contains("7") || luna.contains("칠"), "ChatGPT saw the circled 7 through a localImage item")
        }
        print("DARVIS_POINT_ASK_LIVE_OK")
    }

    static func syntheticPointing(digit: Int, base: URL) throws -> PointingAttachment {
        let (screen, center) = PointingImage.syntheticScreen(digit: digit)
        let display = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let stroke = PointingImage.circleStroke(around: center, radius: 85)
        let box = StrokeDetector.Stroke(points: stroke, endTime: 1.2).bounds
        let crop = PointingGeometry.crop(around: box, in: display)
        let data = try PointingImage.render(screen: screen, display: display, crop: crop, stroke: stroke, number: 1)
        let folder = PointingStore.directory(base: base).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("ref-1.png")
        try data.write(to: file)
        return PointingAttachment(number: 1, kind: .stroke, path: file.path, seconds: 1.2, screenRect: PointingRect(box))
    }
}

private actor ActivityGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters = [] }
}
