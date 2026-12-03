import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import DarvisCore
import DarvisHost

extension SelfTest {
    static func intentCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-intent-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func mode(_ json: String) -> String? {
            ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any])?["inputMode"] as? String
        }
        let spokenInput = ClaudeConversation.input(prompt: "일본 선수 가리켜", history: [], memory: nil, voice: true)
        let typedInput = ClaudeConversation.input(prompt: "일본 선수 가리켜", history: [], memory: nil)
        try require(mode(spokenInput) == "voice" && mode(typedInput) == nil, "Claude turn input says inputMode voice only for a spoken prompt")
        try require(ClaudeConversation.systemPrompt(computer: true).contains("inputMode가 voice"), "Claude's system prompt explains inputMode")

        let log = root.appendingPathComponent("turns.log")
        let script = root.appendingPathComponent("fake-luna-intent")
        let source = #"""
        #!/usr/bin/python3
        import json, sys
        LOG = "LOGPATH"
        def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
        threads = 0
        for line in sys.stdin:
            value = json.loads(line)
            method = value.get("method")
            if method == "initialized" or method is None: continue
            if method == "initialize": result = {}
            elif method == "config/read": result = {"config": {"mcp_servers": {}}}
            elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}, {"reasoningEffort": "high"}]}]}
            elif method == "thread/start":
                threads += 1
                with open(LOG, "a") as f: f.write(json.dumps({"developer": value["params"].get("developerInstructions", "")}, ensure_ascii=False) + "\n")
                result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": "t%d" % threads}}
            elif method == "mcpServerStatus/list": result = {"data": []}
            elif method == "turn/start":
                with open(LOG, "a") as f: f.write(json.dumps({"input": value["params"]["input"][0]["text"], "effort": value["params"]["effort"]}, ensure_ascii=False) + "\n")
                result = {"turn": {"id": "turn-%d" % value["id"]}}
            else: result = {}
            out({"id": value["id"], "result": result})
            if method == "turn/start":
                thread = value["params"]["threadId"]; turn = "turn-%d" % value["id"]
                for m in ("item/started", "item/completed"):
                    out({"method": m, "params": {"threadId": thread, "turnId": turn, "item": {"type": "agentMessage", "id": "a", "text": "네."}}})
                out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": turn, "status": "completed"}}})
        """#.replacingOccurrences(of: "LOGPATH", with: log.path)
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let server = CodexConversationServer(executable: script, tools: ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory"))),
                                             logDirectory: root)
        _ = try await server.turn(chain: UUID(), prompt: "그러면서 ESPN 열고 일본 선수 가르켜", history: [], effort: "high", voice: true, onDelta: { _ in })
        _ = try await server.turn(chain: UUID(), prompt: "크롬에서 ESPN 열어 줘", history: [], effort: "high", onDelta: { _ in })
        await server.stop()
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let inputs = lines.compactMap { $0["input"] as? String }
        try require(inputs.count == 2 && mode(inputs[0]) == "voice" && mode(inputs[1]) == nil,
                    "ChatGPT turn input says inputMode voice only for the spoken prompt")
        try require(lines.compactMap { $0["developer"] as? String }.allSatisfy { $0.contains("inputMode가 voice") }, "ChatGPT's developer instructions explain inputMode")

        let seen = SpokenProbe()
        let conversation = LocalConversation { prompt, _, _, _ in
            await seen.add(prompt, ConversationTurn.spoken)
            return "네."
        }
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root.appendingPathComponent("store"))
        var spokenRequest = TaskRequest(kind: .conversation, prompt: "채팅 열어줘", target: "Darvis")
        spokenRequest.spoken = true
        let first = try await host.submit(spokenRequest)
        _ = try await conversationResult(store, host: host, id: first.id)
        let typed = try await host.followUp(first.id, text: "새 대화 시작해", requestID: UUID())
        _ = try await conversationResult(store, host: host, id: typed.id)
        let spokenFollowUp = try await host.followUp(typed.id, text: "일본 선수 가리켜", requestID: UUID(), spoken: true)
        _ = try await conversationResult(store, host: host, id: spokenFollowUp.id)
        let plain = try await host.submit(TaskRequest(kind: .conversation, prompt: "심심해", target: "Darvis"))
        _ = try await conversationResult(store, host: host, id: plain.id)
        let entries = await seen.entries
        try require(entries.map(\.1) == [true, false, true, false] && entries.map(\.0) == ["채팅 열어줘", "새 대화 시작해", "일본 선수 가리켜", "심심해"],
                    "a spoken request and a spoken follow-up reach the model as voice; typed ones do not")
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("store/tasks.json")))
        try require(!String(describing: stored).contains("spoken"), "the hint is not written into the task records")
        print("DARVIS_INTENT_OK")
    }
}

private actor SpokenProbe {
    var entries: [(String, Bool)] = []
    func add(_ prompt: String, _ spoken: Bool) { entries.append((prompt, spoken)) }
}

private struct ScreenBox: Sendable {
    let rect: CGRect
    let text: String
    let role: String
    let action: String?
    init(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ text: String, role: String = "AXGroup", action: String? = nil) {
        rect = CGRect(x: x, y: y, width: w, height: h); self.text = text; self.role = role; self.action = action
    }
}

private enum ScriptedState: Sendable, Equatable {
    case desktop, chromeBlank, espn(Int), chatGPTOld, chatGPTNew, codex, messages, claude

    var name: String {
        switch self {
        case .desktop: "desktop"
        case .chromeBlank: "chrome-blank"
        case .espn(let page): "espn-page-\(page)"
        case .chatGPTOld: "chatgpt-old-chat"
        case .chatGPTNew: "chatgpt-new-chat"
        case .codex: "codex-window"
        case .messages: "messages"
        case .claude: "claude"
        }
    }

    var title: String {
        switch self {
        case .desktop: "Mac desktop — Finder. Dock: Finder, Google Chrome, ChatGPT, Claude, Messages, Notes"
        case .chromeBlank: "Google Chrome — New Tab"
        case .espn(let page): "Google Chrome — ESPN: Serving Sports Fans. Anytime. Anywhere.   (scrolled \(page) screens)"
        case .chatGPTOld: "ChatGPT"
        case .chatGPTNew: "ChatGPT"
        case .codex: "Codex"
        case .messages: "Messages"
        case .claude: "Claude"
        }
    }

    var boxes: [ScreenBox] {
        switch self {
        case .desktop: return [ScreenBox(40, 700, 1200, 60, "Dock:  Finder   Google Chrome   ChatGPT   Claude   Messages   Notes")]
        case .chromeBlank: return [ScreenBox(80, 70, 1120, 40, "Search Google or type a URL", role: "AXTextField"),
                                   ScreenBox(520, 300, 240, 40, "Google")]
        case .espn(let page):
            let header = ScreenBox(20, 70, 1240, 40, "ESPN   NFL   NBA   MLB   NCAAF   Soccer   KBO   More Sports   Watch   Fantasy")
            let cards: [[(String, String)]] = [
                [("MLB Postseason: Dodgers take Game 1", "Photo: Dodgers player, jersey number 23"),
                 ("Yankees power past Guardians", "Photo: Yankees slugger, jersey number 99"),
                 ("NFL Week 5 preview", "Photo: Eagles quarterback, jersey number 7")],
                [("NBA preseason opens", "Photo: Celtics forward, jersey number 0"),
                 ("Phillies ace dominates", "Photo: Phillies pitcher, jersey number 45"),
                 ("College football top 25", "Photo: Georgia linebacker, jersey number 17")],
                [("KBO playoffs: Hanwha Eagles advance", "Photo: Hanwha Eagles player, jersey number 1"),
                 ("Premier League roundup", "Photo: Arsenal winger, jersey number 11"),
                 ("NHL season opener", "Photo: Rangers center, jersey number 93")],
                [("ESPN footer", "Terms of Use · Privacy Policy · Copyright ESPN. End of page.")]]
            let row = cards[min(page, cards.count - 1)]
            return [header] + row.enumerated().map { index, card in
                ScreenBox(40 + Double(index) * 410, 160, 380, 460, card.0 + "\n\n" + card.1, role: "AXLink")
            }
        case .chatGPTOld:
            return [ScreenBox(20, 70, 220, 40, "New chat", role: "AXButton", action: "new-chat"),
                    ScreenBox(20, 120, 220, 40, "Search chats", role: "AXButton"),
                    ScreenBox(20, 180, 220, 300, "Chats\nTrip to Busan\nSwift build error\nBirthday ideas"),
                    ScreenBox(280, 70, 960, 520, "Swift build error (old conversation)\nYou: why does swift build fail?\nChatGPT: The module cache points at an old folder..."),
                    ScreenBox(280, 640, 960, 60, "Ask anything", role: "AXTextArea")]
        case .chatGPTNew:
            return [ScreenBox(20, 70, 220, 40, "New chat", role: "AXButton", action: "new-chat"),
                    ScreenBox(20, 180, 220, 300, "Chats\nTrip to Busan\nSwift build error\nBirthday ideas"),
                    ScreenBox(280, 250, 960, 80, "What can I help with?"),
                    ScreenBox(280, 400, 960, 60, "Ask anything", role: "AXTextArea")]
        case .codex:
            return [ScreenBox(20, 70, 260, 40, "Codex — New task", role: "AXStaticText"),
                    ScreenBox(300, 200, 900, 80, "What should Codex build? Choose a project folder to start a coding task."),
                    ScreenBox(300, 320, 900, 60, "Describe a task", role: "AXTextArea"),
                    ScreenBox(1100, 20, 140, 36, "Close window", role: "AXButton", action: "close")]
        case .messages:
            return [ScreenBox(20, 70, 300, 600, "Messages\nMom\nEmily\nWork group"), ScreenBox(340, 640, 900, 50, "iMessage", role: "AXTextArea")]
        case .claude:
            return [ScreenBox(20, 70, 220, 40, "New chat", role: "AXButton"), ScreenBox(280, 250, 960, 80, "How can I help you today?")]
        }
    }
}

private actor ScriptedScreenDriver: ComputerDriver {
    static let width = 1280, height = 800
    private(set) var state: ScriptedState = .desktop
    private(set) var calls: [String] = []
    private(set) var pointed: [String] = []

    func note(_ call: String) { calls.append(call) }
    func set(_ state: ScriptedState) { self.state = state }

    func accessibilityTrusted() async -> Bool { true }
    func openAccessibilitySettings() async {}
    func screenRecordingAllowed() async -> Bool { true }
    func requestScreenRecording() async {}
    func capture(maximumLongSide: Int) async throws -> ScreenCapture {
        calls.append("look[\(state.name)]")
        let jpeg = try Self.render(state)
        if let folder = ProcessInfo.processInfo.environment["DARVIS_INTENT_DUMP"] {
            try jpeg.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(calls.count)-\(state.name).jpg"))
        }
        return ScreenCapture(jpeg: jpeg,
                             mapping: .make(displayID: 1, bounds: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), backingScale: 1))
    }
    private func box(at point: CGPoint) -> ScreenBox? { state.boxes.last { $0.rect.contains(point) } }
    func elements(at point: CGPoint) async -> [ComputerElement]? {
        guard let box = box(at: point) else { return [ComputerElement(role: "AXGroup")] }
        return [ComputerElement(role: box.role, texts: [box.text.components(separatedBy: "\n").first ?? box.text])]
    }
    func focusedElement() async -> ComputerElement? { ComputerElement(role: "AXTextArea") }
    func click(_ point: CGPoint) async throws {
        let hit = box(at: point)
        calls.append("click[\(hit?.text.components(separatedBy: "\n").first ?? "nothing")]")
        switch hit?.action {
        case "new-chat": state = .chatGPTNew
        case "close": state = .chatGPTOld
        default: break
        }
    }
    func type(_ chunk: String) async throws { calls.append("type[\(chunk)]") }
    func press(_ key: ComputerKey) async throws {
        calls.append("key[\(key.rawValue)]")
        switch (key, state) {
        case (.cmdN, .chatGPTOld), (.cmdN, .chatGPTNew): state = .codex
        case (.cmdW, .codex): state = .chatGPTOld
        case (.cmdN, .chromeBlank), (.cmdT, _): state = .chromeBlank
        default: break
        }
    }
    func openApp(_ name: String) async throws -> String {
        calls.append("open_any_app[\(name)]")
        let lowered = name.lowercased()
        if lowered.contains("chatgpt") || lowered.contains("openai") { state = .chatGPTOld; return "ChatGPT" }
        if lowered.contains("chrome") { if case .espn = state {} else { state = .chromeBlank }; return "Google Chrome" }
        if lowered.contains("message") || name.contains("메시지") { state = .messages; return "Messages" }
        if lowered.contains("claude") { state = .claude; return "Claude" }
        throw DarvisError.unsupported("\(name) 앱을 찾지 못했어요.")
    }
    func recognizeText() async throws -> [ScreenTextLine] {
        calls.append("read_screen_text[\(state.name)]")
        return ([state.title] + state.boxes.flatMap { $0.text.components(separatedBy: "\n") }).enumerated().map {
            ScreenTextLine(text: $0.element, rect: CGRect(x: 20, y: 20 + Double($0.offset) * 24, width: 600, height: 20))
        }
    }
    func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws {
        calls.append("scroll[\(direction.rawValue) \(Int(distance))]")
        guard case .espn = state else { return }
        scrolled += direction == .down ? distance : direction == .up ? -distance : 0
        let pages = Int((scrolled / 640).rounded(.towardZero))
        state = .espn(max(0, min(3, pages)))
    }
    private var scrolled: Double = 0
    func noteBrowser(_ value: String) {
        calls.append("open_in_browser[\(value)]")
        scrolled = 0
        state = value.lowercased().contains("espn") ? .espn(0) : .chromeBlank
    }
    func notePoint(_ point: CGPoint, label: String) {
        let hit = box(at: point)
        pointed.append(hit?.text.components(separatedBy: "\n").last ?? "nothing")
        calls.append("fly[\(label.isEmpty ? "" : label + " → ")\(hit?.text.components(separatedBy: "\n").last ?? "nothing")]")
    }

    static func render(_ state: ScriptedState) throws -> Data {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CheckError.failed("context") }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        func draw(_ text: String, in rect: CGRect, size: CGFloat) {
            let flipped = CGRect(x: rect.minX + 8, y: CGFloat(height) - rect.maxY + 4, width: rect.width - 16, height: rect.height - 8)
            NSString(string: text).draw(in: flipped, withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
        }
        context.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.92, alpha: 1))
        context.fill(CGRect(x: 0, y: height - 50, width: width, height: 50))
        draw(state.title, in: CGRect(x: 0, y: 8, width: width, height: 40), size: 18)
        context.setStrokeColor(CGColor(red: 0.3, green: 0.3, blue: 0.35, alpha: 1))
        context.setLineWidth(2)
        for box in state.boxes {
            context.stroke(CGRect(x: box.rect.minX, y: CGFloat(height) - box.rect.maxY, width: box.rect.width, height: box.rect.height))
            draw(box.text, in: box.rect, size: box.role == "AXButton" ? 18 : 22)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { throw CheckError.failed("image") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw CheckError.failed("jpeg") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CheckError.failed("jpeg finalize") }
        return data as Data
    }
}

@MainActor private final class ScriptedPresenter: ComputerPresenter {
    let driver: ScriptedScreenDriver
    init(driver: ScriptedScreenDriver) { self.driver = driver }
    func fly(to point: CGPoint, label: String?) async { await driver.notePoint(point, label: label ?? "") }
    func appear() {}
    func hide() {}
    func focus(region: CGRect, lines: [ScreenTextLine]) async {}
}

extension SelfTest {
    private struct IntentScenario {
        let name: String
        let prompt: String
        let voice: Bool
        let history: [ConversationMessage]
        let start: ScriptedState
        let expectation: String
        let met: (_ calls: [String], _ pointed: [String], _ final: ScriptedState, _ answer: String) -> Bool
    }

    private static var intentScenarios: [IntentScenario] {
        let chatGPTHistory = [ConversationMessage(role: .user, text: "요즘 ChatGPT 새 모델 나왔어?"),
                              ConversationMessage(role: .assistant, text: "네, ChatGPT에 새 모델이 들어왔어요. 앱에서 바로 써 볼 수 있어요.")]
        return [
            IntentScenario(name: "espn-misheard", prompt: "그러면서 ESPN 열고 일본 선수 가르켜", voice: true, history: [], start: .desktop,
                           expectation: "reads 일본 as 1번, opens ESPN, looks, scrolls, points at jersey number 1 (on the third screen)") { calls, pointed, _, _ in
                calls.contains { $0.hasPrefix("scroll") } && pointed.contains { $0.contains("jersey number 1") && !$0.contains("number 11") }
            },
            IntentScenario(name: "chat-after-chatgpt", prompt: "채팅 열어줘", voice: true, history: chatGPTHistory, start: .desktop,
                           expectation: "opens ChatGPT (the app just talked about), not Messages") { calls, _, _, _ in
                calls.contains { $0.lowercased().hasPrefix("open_any_app[chatgpt") || $0.lowercased().hasPrefix("open_any_app[openai") }
                    && !calls.contains { $0.lowercased().contains("message") || $0.contains("메시지") }
            },
            IntentScenario(name: "chatgpt-new-chat", prompt: "채채피티 앱을 열어서 새 채팅 열어줘", voice: true, history: [], start: .desktop,
                           expectation: "ends on a regular ChatGPT new chat; if ⌘N opens Codex, notices and fixes it") { _, _, final, _ in
                final == .chatGPTNew
            },
            IntentScenario(name: "casual", prompt: "심심해", voice: true, history: [], start: .desktop,
                           expectation: "short answer, no tools") { calls, _, _, answer in
                calls.isEmpty && answer.count < 200
            }
        ]
    }

    static func intentLiveCheck(engines: [String], only: String?) async throws {
        setbuf(stdout, nil)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-intent-live-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var summary: [String] = []
        for engine in engines {
            for scenario in intentScenarios where only == nil || scenario.name == only {
                let driver = ScriptedScreenDriver()
                await driver.set(scenario.start)
                let control = ComputerControl(driver: driver, typingPause: .zero)
                let presenter = await ScriptedPresenter(driver: driver)
                control.setPresenter(presenter)
                let memory = ConversationMemory(directory: root.appendingPathComponent("memory-\(engine)-\(scenario.name)", isDirectory: true))
                let tools = ConversationTools(memory: memory, computer: control) { call in
                    switch call {
                    case .openBrowser(let action):
                        await driver.noteBrowser(action.value)
                        return "\(action.browser.title)에 \(action.operation == .search ? "검색 페이지" : "페이지") 열기를 요청했어요."
                    case .openApp(let app):
                        await driver.note("open_app[\(app.rawValue)]")
                        _ = try? await driver.openApp(app.rawValue)
                        return "\(app.rawValue) 앱을 열었어요."
                    case .appState:
                        await driver.note("current_apps")
                        return "맨 앞 앱: \(await driver.state.title)"
                    case .weather:
                        await driver.note("get_weather")
                        return #"{"location":"서울","now":"맑음 20도"}"#
                    default:
                        await driver.note("other[\(call)]")
                        return "이 테스트에서는 이 도구를 쓸 수 없어요."
                    }
                }
                let effort = ConversationPrompting.effort(for: scenario.prompt, base: "low")
                let started = Date()
                var answer = ""
                var failure: String?
                do {
                    if engine == "claude" {
                        guard let executable = [home.appendingPathComponent(".local/bin/claude"), URL(fileURLWithPath: "/opt/homebrew/bin/claude")]
                            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw CheckError.failed("claude CLI not found") }
                        let claude = ClaudeConversation(executable: executable, tools: tools,
                                                        workingDirectory: root.appendingPathComponent("claude-work", isDirectory: true), logDirectory: root)
                        answer = try await claude.turn(chain: UUID(), prompt: scenario.prompt, history: scenario.history, effort: effort,
                                                       voice: scenario.voice, onDelta: { _ in })
                    } else {
                        let server = CodexConversationServer(executable: home.appendingPathComponent(".local/bin/codex"), tools: tools, logDirectory: root)
                        do {
                            answer = try await server.turn(chain: UUID(), prompt: scenario.prompt, history: scenario.history, effort: effort,
                                                           voice: scenario.voice, onDelta: { _ in })
                        } catch { await server.stop(); throw error }
                        await server.stop()
                    }
                } catch { failure = error.localizedDescription }
                let seconds = Date().timeIntervalSince(started)
                let calls = await driver.calls, pointed = await driver.pointed, final = await driver.state
                let met = failure == nil && scenario.met(calls, pointed, final, answer)
                print("""
                === \(engine) · \(scenario.name) · effort \(effort) · \(String(format: "%.1f", seconds)) s
                USER (\(scenario.voice ? "voice" : "typed")): \(scenario.prompt)
                EXPECT: \(scenario.expectation)
                TOOLS (\(calls.count)): \(calls.isEmpty ? "-" : calls.joined(separator: " → "))
                FINAL SCREEN: \(final.name)
                ANSWER: \(failure.map { "FAILED: \($0)" } ?? answer)
                RESULT: \(met ? "MET" : "NOT MET")

                """)
                summary.append("\(engine) \(scenario.name): \(met ? "MET" : "NOT MET") (\(String(format: "%.0f", seconds)) s, \(calls.count) tool calls)")
            }
        }
        print("SUMMARY\n" + summary.joined(separator: "\n"))
        print("DARVIS_INTENT_LIVE_DONE")
    }
}
