import Foundation
import Darwin
import DarvisCore

public struct CanvasBrowserBudgets: Sendable, Equatable {
    public var toolCalls: Int
    public var wallClock: TimeInterval
    public var inactivity: TimeInterval
    public var loginWait: TimeInterval

    public init(toolCalls: Int = 60, wallClock: TimeInterval = 10 * 60,
                inactivity: TimeInterval = 90, loginWait: TimeInterval = 15 * 60) {
        self.toolCalls = toolCalls
        self.wallClock = wallClock
        self.inactivity = inactivity
        self.loginWait = loginWait
    }
}

public enum CanvasBrowserOutcome: Sendable, Equatable {
    case completed(summary: String)
    case cancelled
    case failed(message: String)
}

public enum CanvasBrowserToolCall: Sendable, Equatable {
    case openPage(url: String, reason: String)
    case readPage(tileID: UUID?, reason: String)
    case click(tileID: UUID?, ref: String, reason: String)
    case typeText(tileID: UUID?, ref: String, text: String, submit: Bool, reason: String)
    case pressKey(tileID: UUID?, key: String, reason: String)
    case scrollPage(tileID: UUID?, direction: String, amount: Int)
    case switchPage(tileID: UUID)
    case closePage(tileID: UUID)
    case listPages
    case narrate(text: String)
}

public actor CanvasBrowserAgent {
    public static let toolNames = [
        "open_page", "read_page", "click", "type_text", "press_key",
        "scroll_page", "switch_page", "close_page", "list_pages", "narrate"
    ]

    private let executable: URL
    private let goal: String
    private let driver: any CanvasBrowserDriver
    private let budgets: CanvasBrowserBudgets
    private let log: ProcessLog
    private let temporaryRoot: URL

    private var pid: pid_t?
    private var input: FileHandle?
    private var reader: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var chain: Task<Void, Never>?
    private var directory: URL?
    private var buffer = Data()
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var threadID: String?
    private var turnID: String?
    private var completion: CheckedContinuation<CanvasBrowserOutcome, Never>?
    private var outcome: CanvasBrowserOutcome?
    private var finished = false
    private var toolCalls = 0
    private var pagesOpened = 0
    private var answer = ""
    private var started = ContinuousClock.now
    private var lastActivity = ContinuousClock.now
    private var waitingForLogin = false

    public init(executable: URL, goal: String, driver: any CanvasBrowserDriver,
                budgets: CanvasBrowserBudgets = .init(),
                logDirectory: URL = FileManager.default.temporaryDirectory,
                temporaryRoot: URL = FileManager.default.temporaryDirectory) {
        self.executable = executable
        self.goal = goal
        self.driver = driver
        self.budgets = budgets
        self.log = ProcessLog(directory: logDirectory, name: "canvas-browser")
        self.temporaryRoot = temporaryRoot
    }

    public func run() async -> CanvasBrowserOutcome {
        if let outcome { return outcome }
        started = .now
        lastActivity = .now
        return await withCheckedContinuation { continuation in
            completion = continuation
            watchdog = Task { await self.watch() }
            Task { await self.start() }
        }
    }

    public func cancel() async {
        finish(.cancelled)
    }

    private func start() async {
        do {
            await driver.setHeadline("생각 중")
            try await launch()
            let catalog = try await call("model/list", [:])
            guard let models = catalog["data"] as? [[String: Any]] else {
                throw DarvisError.unsupported("Codex 모델 목록 읽기 실패")
            }
            let selected = ["medium", "low", "high"].lazy.compactMap({ effort in
                CodexConversationServer.selectModel(models, effort: effort).map { ($0, effort) }
            }).first ?? CodexConversationServer.selectModelAndEffort(models, effort: "medium", guest: true)
            guard let (model, effort) = selected else {
                throw DarvisError.unsupported("Codex 모델 없음 · 로그인 확인")
            }
            let thread = try await startThread(model: model)
            guard !finished else { return }
            threadID = thread
            let openTiles = await driver.listPages().map { ["tile_id": $0.id.uuidString, "title": $0.title, "url": $0.url] }
            let payload: [String: Any] = [
                "goal": goal,
                "today": ConversationPrompting.today(),
                "now": ConversationPrompting.now(),
                "open_tiles": openTiles,
                "tool_budget": budgets.toolCalls
            ]
            let text = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            let turn = try await call("turn/start", [
                "threadId": thread,
                "model": model,
                "effort": effort,
                "environments": [],
                "runtimeWorkspaceRoots": [],
                "input": [["type": "text", "text": text]]
            ])
            if turnID == nil { turnID = (turn["turn"] as? [String: Any])?["id"] as? String }
            log.append("canvas browser turn started model=\(model) effort=\(effort)")
        } catch {
            guard !finished else { return }
            let message = (error as? DarvisError)?.localizedDescription ?? "브라우저 에이전트 시작 실패"
            finish(.failed(message: message))
        }
    }

    private func launch() async throws {
        guard !finished else { throw CancellationError() }
        let directory = temporaryRoot.appendingPathComponent("darvis-canvas-browser-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        self.directory = directory
        let spawned: ProcessGroup.Spawned
        if let remote = RemoteAgentConfig.target(for: executable, expected: .codex),
           let launch = RemoteAgentTransport.launch(target: remote, mode: "canvas-browser", arguments: CodexConversationServer.arguments) {
            spawned = try ProcessGroup.spawn(
                executable: launch.executable, arguments: launch.arguments,
                environment: launch.environment, directory: directory, failure: "브라우저 에이전트 실행 실패"
            )
        } else {
            var environment = MissionAgent.childEnvironment(ProcessInfo.processInfo.environment)
            environment["PATH"] = AgentExecutables.childPath()
            spawned = try ProcessGroup.spawn(
                executable: AgentExecutables.direct(executable), arguments: CodexConversationServer.arguments,
                environment: environment, directory: directory, failure: "브라우저 에이전트 실행 실패"
            )
        }
        pid = spawned.pid
        input = FileHandle(fileDescriptor: spawned.stdin, closeOnDealloc: true)
        let stdout = FileHandle(fileDescriptor: spawned.stdout, closeOnDealloc: true)
        let stderr = FileHandle(fileDescriptor: spawned.stderr, closeOnDealloc: true)
        let log = self.log
        Task.detached {
            let handle = stderr
            var errBuffer = Data()
            while true {
                let chunk = await handle.availableDataOffPool()
                if chunk.isEmpty { break }
                errBuffer.append(chunk)
                while let line = CodexRPC.nextLine(&errBuffer) {
                    log.append("codex: " + String(decoding: line, as: UTF8.self))
                }
            }
        }
        reader = Task.detached { [weak self] in
            let handle = stdout
            while !Task.isCancelled {
                let chunk = await handle.availableDataOffPool()
                if chunk.isEmpty { break }
                await self?.receive(chunk)
            }
            await self?.serverDied()
        }
        _ = try await call("initialize", [
            "clientInfo": ["name": "darvis-canvas-browser", "version": "0.1"],
            "capabilities": ["experimentalApi": true]
        ])
        try send(CodexRPC.initialized)
    }

    private func startThread(model: String) async throws -> String {
        guard let directory else { throw DarvisError.unsupported("작업 폴더 없음") }
        let configResponse = try await call("config/read", [:])
        let disabled = ((configResponse["config"] as? [String: Any])?["mcp_servers"] as? [String: Any] ?? [:])
            .mapValues { _ in ["enabled": false] }
        let cwd = RemoteAgentConfig.target(for: executable, expected: .codex) != nil ? "/tmp" : directory.path
        let response = try await call("thread/start", [
            "model": model,
            "modelProvider": "openai",
            "allowProviderModelFallback": false,
            "cwd": cwd,
            "environments": [],
            "runtimeWorkspaceRoots": [],
            "selectedCapabilityRoots": [],
            "dynamicTools": Self.toolDefinitions,
            "ephemeral": true,
            "sandbox": "read-only",
            "approvalPolicy": "never",
            "config": ["mcp_servers": disabled],
            "baseInstructions": DarvisProfile.addressed(Self.instructions),
            "developerInstructions": DarvisProfile.addressed(Self.developerInstructions)
        ])
        guard let thread = response["thread"] as? [String: Any], let id = thread["id"] as? String else {
            throw DarvisError.unsupported("브라우저 에이전트 세션 시작 실패")
        }
        return id
    }

    private func watch() async {
        let interval = min(1.0, max(0.05, budgets.inactivity / 4))
        while !finished {
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard !finished else { return }
            if waitingForLogin { continue }
            if ContinuousClock.now - started > .seconds(budgets.wallClock) {
                finish(.failed(message: "시간 지남"))
                return
            }
            if ContinuousClock.now - lastActivity > .seconds(budgets.inactivity) {
                finish(.failed(message: "응답 시간 지남"))
                return
            }
        }
    }

    private func finish(_ result: CanvasBrowserOutcome) {
        guard !finished else { return }
        finished = true
        outcome = result
        watchdog?.cancel()
        watchdog = nil
        waitingForLogin = false
        completion?.resume(returning: result)
        completion = nil
        Task { await self.shutdown() }
    }

    private func shutdown() async {
        if let threadID, let turnID {
            nextID += 1
            try? write(CodexRPC.interrupt(id: nextID, thread: threadID, turn: turnID))
        }
        reader?.cancel()
        reader = nil
        try? input?.close()
        input = nil
        if let pid { await ProcessGroup.stop(pid: pid) }
        pid = nil
        for continuation in pending.values { continuation.resume(throwing: CancellationError()) }
        pending.removeAll()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    private func serverDied() {
        guard !finished else { return }
        finish(.failed(message: "연결 끊김"))
    }

    private func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        guard pid != nil, !finished else { throw CancellationError() }
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do { try send(CodexRPC.request(id: id, method: method, params: params)) }
            catch { pending.removeValue(forKey: id)?.resume(throwing: error) }
        }
    }

    private func send(_ message: [String: Any]) throws {
        guard !finished else { throw CancellationError() }
        try write(message)
    }

    private func write(_ message: [String: Any]) throws {
        guard let input else { throw CancellationError() }
        try CodexRPC.write(message, to: input, trace: nil, source: "canvas-browser")
    }

    private func receive(_ chunk: Data) {
        guard !finished else { return }
        lastActivity = .now
        buffer.append(chunk)
        guard buffer.count <= 4_000_000 else { finish(.failed(message: "응답 크기 초과")); return }
        while let line = CodexRPC.nextLine(&buffer) {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                finish(.failed(message: "응답 형식 오류")); return
            }
            if let id = CodexRPC.replyID(message), let continuation = pending.removeValue(forKey: id) {
                if let response = message["result"] as? [String: Any] { continuation.resume(returning: response) }
                else { continuation.resume(throwing: DarvisError.transport("브라우저 에이전트 응답 실패")) }
                continue
            }
            let method = message["method"] as? String
            let params = message["params"] as? [String: Any] ?? [:]
            if let method, message["id"] != nil {
                guard let key = RPCRequestKey(message["id"]) else { finish(.failed(message: "응답 형식 오류")); return }
                if method == "item/tool/call" { requestTool(key, params) }
                else { reply(key, ["error": ["code": -32601, "message": "Darvis does not handle \(method)"]]) }
                if finished { return }
                continue
            }
            if message["id"] != nil { continue }
            let eventTurnID = params["turnId"] as? String ?? (params["turn"] as? [String: Any])?["id"] as? String
            guard let threadID, params["threadId"] as? String == threadID, turnID == nil || eventTurnID == turnID else { continue }
            if method == "item/completed", let item = params["item"] as? [String: Any],
               let type = item["type"] as? String, type == "agentMessage",
               let text = item["text"] as? String {
                answer = text
            }
            if method == "turn/completed" {
                let status = (params["turn"] as? [String: Any])?["status"] as? String
                enqueue { await self.complete(status: status) }
            }
        }
    }

    private func reply(_ key: RPCRequestKey, _ body: [String: Any]) {
        do { try send(CodexRPC.reply(key, body)) }
        catch { finish(.failed(message: "결과 전달 실패")) }
    }

    private func replyTool(_ key: RPCRequestKey, _ text: String, success: Bool) {
        reply(key, ["result": ["contentItems": [["type": "inputText", "text": text]], "success": success]])
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        let previous = chain
        chain = Task { await previous?.value; await work() }
    }

    private func complete(status: String?) {
        guard !finished else { return }
        guard status == "completed" else {
            finish(.failed(message: "작업 실패"))
            return
        }
        let cleaned = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = cleaned.isEmpty ? "완료" : String(cleaned.split(whereSeparator: \.isNewline).first ?? "완료")
        finish(.completed(summary: String(summary.prefix(120))))
    }

    private func requestTool(_ key: RPCRequestKey, _ params: [String: Any]) {
        guard let threadID, params["threadId"] as? String == threadID,
              turnID == nil || params["turnId"] as? String == turnID else {
            finish(.failed(message: "세션 불일치")); return
        }
        toolCalls += 1
        guard toolCalls <= budgets.toolCalls else {
            finish(.failed(message: "단계 한도 초과")); return
        }
        let name = params["tool"] as? String ?? ""
        let parsed: CanvasBrowserToolCall
        do {
            parsed = try Self.parse(name, arguments: params["arguments"])
        } catch {
            replyTool(key, error.localizedDescription, success: false)
            return
        }
        enqueue { await self.runTool(key, name: name, parsed) }
    }

    private func runTool(_ key: RPCRequestKey, name: String, _ call: CanvasBrowserToolCall) async {
        guard !finished else { return }
        lastActivity = .now
        let result: (text: String, success: Bool)
        do {
            result = try await perform(call)
        } catch is CancellationError {
            finish(.cancelled); return
        } catch CanvasBrowserDriverError.loginCancelled {
            finish(.cancelled); return
        } catch {
            result = (error.localizedDescription, false)
        }
        lastActivity = .now
        guard !finished else { return }
        log.append("tool \(name) \(result.success ? "ok" : "fail")")
        let remaining = max(0, budgets.toolCalls - toolCalls)
        replyTool(key, result.text + "\n(remaining_steps: \(remaining))", success: result.success)
    }

    private func perform(_ call: CanvasBrowserToolCall) async throws -> (text: String, success: Bool) {
        switch call {
        case .openPage(let rawURL, let reason):
            guard let url = CanvasBrowserURL.resolveAgentURL(rawURL) else {
                return ("Invalid URL. Provide a valid https:// URL or domain.", false)
            }
            guard pagesOpened < 12 else {
                return ("Tile limit reached (12). Reuse or close an existing tile.", false)
            }
            let host = CanvasBrowserURL.displayHost(of: url)
            await driver.setHeadline("\(host) 여는 중")
            let stepID = await driver.beginStep(icon: "globe", title: "\(host) 열기", detail: reason.isEmpty ? nil : reason, tileID: nil)
            do {
                var snapshot = try await driver.openPage(url: url, reason: reason)
                pagesOpened += 1
                await driver.finishStep(stepID, title: "\(host) 열림", detail: reason.isEmpty ? snapshot.countsSummary : reason, failed: false)
                if snapshot.hasSensitiveField {
                    snapshot = try await pauseForLogin(snapshot)
                }
                await driver.setHeadline("생각 중")
                return (snapshot.agentDescription(), true)
            } catch {
                await driver.finishStep(stepID, title: "\(host) 열기 실패", detail: error.localizedDescription, failed: true)
                throw error
            }

        case .readPage(let tileID, let reason):
            await driver.setHeadline("페이지 읽는 중")
            let stepID = await driver.beginStep(icon: "doc.text.magnifyingglass", title: "페이지 읽기", detail: reason.isEmpty ? nil : reason, tileID: tileID)
            do {
                var snapshot = try await driver.readPage(tileID: tileID)
                let host = URL(string: snapshot.url).map(CanvasBrowserURL.displayHost) ?? "페이지"
                await driver.finishStep(stepID, title: "\(host) 읽음", detail: snapshot.countsSummary, failed: false)
                if snapshot.hasSensitiveField {
                    snapshot = try await pauseForLogin(snapshot)
                }
                await driver.setHeadline("생각 중")
                return (snapshot.agentDescription(), true)
            } catch {
                await driver.finishStep(stepID, title: "페이지 읽기 실패", detail: error.localizedDescription, failed: true)
                throw error
            }

        case .click(let tileID, let ref, let reason):
            let titleLabel = reason.isEmpty ? "\(ref) 클릭" : String(reason.prefix(48))
            await driver.setHeadline("\(titleLabel) 중")
            let stepID = await driver.beginStep(icon: "cursorarrow.click.2", title: titleLabel, detail: nil, tileID: tileID)
            do {
                var snapshot = try await driver.click(tileID: tileID, ref: ref, reason: reason)
                await driver.finishStep(stepID, title: titleLabel, detail: snapshot.countsSummary, failed: false)
                if snapshot.hasSensitiveField {
                    snapshot = try await pauseForLogin(snapshot)
                }
                await driver.setHeadline("생각 중")
                return (snapshot.agentDescription(), true)
            } catch {
                await driver.finishStep(stepID, title: "\(titleLabel) 실패", detail: error.localizedDescription, failed: true)
                throw error
            }

        case .typeText(let tileID, let ref, let text, let submit, let reason):
            guard !SecretText.containsCredentials(text) else {
                return ("Refused: do not type passwords, API keys, or secrets. Let the user enter credentials directly.", false)
            }
            let preview = String(text.prefix(40))
            let titleLabel = "입력 · “\(preview)”"
            await driver.setHeadline("입력 중")
            let stepID = await driver.beginStep(icon: "keyboard", title: titleLabel, detail: reason.isEmpty ? nil : reason, tileID: tileID)
            do {
                let snapshot = try await driver.typeText(tileID: tileID, ref: ref, text: text, submit: submit, reason: reason)
                await driver.finishStep(stepID, title: titleLabel, detail: submit ? "전송됨" : nil, failed: false)
                await driver.setHeadline("생각 중")
                return (snapshot.agentDescription(), true)
            } catch {
                await driver.finishStep(stepID, title: "입력 실패", detail: error.localizedDescription, failed: true)
                throw error
            }

        case .pressKey(let tileID, let key, let reason):
            let titleLabel = "\(key) 누름"
            await driver.setHeadline("\(key) 누르는 중")
            let stepID = await driver.beginStep(icon: "command", title: titleLabel, detail: reason.isEmpty ? nil : reason, tileID: tileID)
            do {
                let snapshot = try await driver.pressKey(tileID: tileID, key: key, reason: reason)
                await driver.finishStep(stepID, title: titleLabel, detail: nil, failed: false)
                await driver.setHeadline("생각 중")
                return (snapshot.agentDescription(), true)
            } catch {
                await driver.finishStep(stepID, title: "\(titleLabel) 실패", detail: error.localizedDescription, failed: true)
                throw error
            }

        case .scrollPage(let tileID, let direction, let amount):
            let dirLabel = direction == "up" ? "위로 스크롤" : "아래로 스크롤"
            await driver.setHeadline("스크롤 중")
            let stepID = await driver.beginStep(icon: "arrow.up.arrow.down", title: dirLabel, detail: nil, tileID: tileID)
            do {
                let snapshot = try await driver.scrollPage(tileID: tileID, direction: direction, amount: amount)
                await driver.finishStep(stepID, title: dirLabel, detail: snapshot.countsSummary, failed: false)
                await driver.setHeadline("생각 중")
                return (snapshot.agentDescription(), true)
            } catch {
                await driver.finishStep(stepID, title: "스크롤 실패", detail: error.localizedDescription, failed: true)
                throw error
            }

        case .switchPage(let tileID):
            let stepID = await driver.beginStep(icon: "rectangle.on.rectangle", title: "타일 전환", detail: nil, tileID: tileID)
            do {
                let snapshot = try await driver.switchPage(tileID: tileID)
                let host = URL(string: snapshot.url).map(CanvasBrowserURL.displayHost) ?? snapshot.title
                await driver.finishStep(stepID, title: "\(host) 보기", detail: nil, failed: false)
                return (snapshot.agentDescription(), true)
            } catch {
                await driver.finishStep(stepID, title: "타일 전환 실패", detail: error.localizedDescription, failed: true)
                throw error
            }

        case .closePage(let tileID):
            try await driver.closePage(tileID: tileID)
            return ("Closed tile \(tileID.uuidString).", true)

        case .listPages:
            let pages = await driver.listPages()
            if pages.isEmpty { return ("No browser tiles open yet.", true) }
            let lines = pages.map { "- \($0.id.uuidString): \($0.title) (\($0.url))" }
            return (lines.joined(separator: "\n"), true)

        case .narrate(let text):
            await driver.recordNarration(text)
            return ("Shown to user.", true)
        }
    }

    private func pauseForLogin(_ snapshot: CanvasBrowserPageSnapshot) async throws -> CanvasBrowserPageSnapshot {
        let host = URL(string: snapshot.url).map(CanvasBrowserURL.displayHost) ?? "사이트"
        waitingForLogin = true
        defer { waitingForLogin = false; lastActivity = .now }
        let resumed = try await driver.waitForLogin(tileID: snapshot.tileID, host: host)
        return resumed
    }

    public static func parse(_ name: String, arguments: Any?) throws -> CanvasBrowserToolCall {
        guard let args = arguments as? [String: Any] else {
            throw DarvisError.invalidRequest
        }
        func optionalTileID() throws -> UUID? {
            guard let raw = args["tile_id"] else { return nil }
            if raw is NSNull { return nil }
            guard let str = raw as? String, !str.isEmpty else { return nil }
            guard let uuid = UUID(uuidString: str) else {
                throw DarvisError.unsupported("Invalid tile_id UUID: \(str)")
            }
            return uuid
        }
        func trimmedString(_ key: String, required: Bool = false, limit: Int = 500) throws -> String {
            let value = (args[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if required && value.isEmpty { throw DarvisError.unsupported("Missing required field: \(key)") }
            return String(value.prefix(limit))
        }
        switch name {
        case "open_page":
            return .openPage(url: try trimmedString("url", required: true, limit: 2048),
                             reason: try trimmedString("reason", limit: 160))
        case "read_page":
            return .readPage(tileID: try optionalTileID(), reason: try trimmedString("reason", limit: 160))
        case "click":
            return .click(tileID: try optionalTileID(),
                          ref: try trimmedString("ref", required: true, limit: 32),
                          reason: try trimmedString("reason", limit: 160))
        case "type_text":
            let text = (args["text"] as? String) ?? ""
            guard !text.isEmpty, text.utf8.count <= 4000 else {
                throw DarvisError.unsupported("type_text requires non-empty text <= 4000 bytes")
            }
            let submit = args["submit"] as? Bool ?? false
            return .typeText(tileID: try optionalTileID(),
                             ref: try trimmedString("ref", required: true, limit: 32),
                             text: text, submit: submit, reason: try trimmedString("reason", limit: 160))
        case "press_key":
            let key = try trimmedString("key", required: true, limit: 32)
            let allowed: Set<String> = ["Enter", "Escape", "Tab", "Backspace", "ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight", "Space"]
            guard allowed.contains(key) else {
                throw DarvisError.unsupported("Unsupported key: \(key)")
            }
            return .pressKey(tileID: try optionalTileID(), key: key, reason: try trimmedString("reason", limit: 160))
        case "scroll_page":
            let dir = try trimmedString("direction", required: true, limit: 16).lowercased()
            guard ["down", "up", "top", "bottom"].contains(dir) else {
                throw DarvisError.unsupported("scroll_page direction must be down, up, top, or bottom")
            }
            let rawAmount = (args["amount"] as? NSNumber)?.intValue ?? 560
            return .scrollPage(tileID: try optionalTileID(), direction: dir, amount: min(max(rawAmount, 120), 2400))
        case "switch_page":
            guard let id = try optionalTileID() else { throw DarvisError.unsupported("switch_page requires tile_id") }
            return .switchPage(tileID: id)
        case "close_page":
            guard let id = try optionalTileID() else { throw DarvisError.unsupported("close_page requires tile_id") }
            return .closePage(tileID: id)
        case "list_pages":
            return .listPages
        case "narrate":
            return .narrate(text: try trimmedString("text", required: true, limit: 320))
        default:
            throw DarvisError.unsupported("Unknown tool: \(name)")
        }
    }

    static let toolDefinitions: [[String: Any]] = [
        [
            "name": "open_page",
            "description": "Open a URL as a live interactive browser tile on the infinite canvas and inspect its visible text and interactive elements.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "Full https:// URL or domain such as x.com or github.com"],
                    "reason": ["type": "string", "description": "Short reason shown in the activity panel (e.g. 'Your X home, to reach your profile')"]
                ],
                "required": ["url"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "read_page",
            "description": "Read the current visible text and numbered interactive elements [e1], [e2], ... from the active (or specified) browser tile.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "tile_id": ["type": "string"],
                    "reason": ["type": "string"]
                ],
                "additionalProperties": false
            ]
        ],
        [
            "name": "click",
            "description": "Move the visible agent cursor to element ref (e.g. 'e12') on the live canvas browser tile and click it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "ref": ["type": "string", "description": "Element ref from the latest snapshot, e.g. e5"],
                    "tile_id": ["type": "string"],
                    "reason": ["type": "string", "description": "Short human-readable description such as 'Press Quote' or 'Open Profile'"]
                ],
                "required": ["ref"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "type_text",
            "description": "Move the visible agent cursor to an editable element ref (input, textarea, or contenteditable) and type text into it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "ref": ["type": "string"],
                    "text": ["type": "string"],
                    "submit": ["type": "boolean", "description": "Press Enter after typing (default false)"],
                    "tile_id": ["type": "string"],
                    "reason": ["type": "string"]
                ],
                "required": ["ref", "text"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "press_key",
            "description": "Send a keyboard key (Enter, Escape, Tab, Backspace, ArrowDown, ArrowUp, Space) to the active browser tile.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "key": ["type": "string", "enum": ["Enter", "Escape", "Tab", "Backspace", "ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight", "Space"]],
                    "tile_id": ["type": "string"],
                    "reason": ["type": "string"]
                ],
                "required": ["key"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "scroll_page",
            "description": "Scroll the browser tile down, up, top, or bottom and return fresh visible elements.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "direction": ["type": "string", "enum": ["down", "up", "top", "bottom"]],
                    "amount": ["type": "integer", "description": "Pixels to scroll (default 560)"],
                    "tile_id": ["type": "string"]
                ],
                "required": ["direction"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "switch_page",
            "description": "Focus another already-open browser tile on the canvas and read its current contents.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "tile_id": ["type": "string"]
                ],
                "required": ["tile_id"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "close_page",
            "description": "Close an open browser tile that is no longer needed.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "tile_id": ["type": "string"]
                ],
                "required": ["tile_id"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "list_pages",
            "description": "List all currently open browser tiles on the canvas.",
            "inputSchema": [
                "type": "object",
                "properties": [:],
                "additionalProperties": false
            ]
        ],
        [
            "name": "narrate",
            "description": "Show a brief 1-2 sentence narration to the user in the live canvas activity panel explaining your next move or what you found.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "text": ["type": "string"]
                ],
                "required": ["text"],
                "additionalProperties": false
            ]
        ]
    ]

    static let instructions = """
    You are Darvis's Canvas Browser Agent. The user is watching you work live across real browser tiles on an infinite canvas.
    Your job is to carry out the user's browser task cleanly, transparently, and step-by-step using only the provided browser tools.
    Match the user's language (Korean or English) in your `narrate` updates, `reason` labels, and final summary.
    """ // copy:prompt

    static let developerInstructions = """
    Guidelines:
    - Start by calling `narrate` with a concise 1-sentence plan, then `open_page` to spawn a live tile on the canvas.
    - Feel free to open a second tile when helpful (e.g. searching while keeping home open) so the user can see pages side by side on the canvas.
    - Always reference elements strictly by the `[eN]` refs returned in the most recent page snapshot for that tile.
    - Never enter passwords, 2FA codes, or API keys; if a login page appears, the host automatically pauses for the user to log in.
    - Keep `narrate` updates crisp and natural (1-2 short sentences) between major transitions so the floating Activity panel reads like a calm live commentary.
    - When the user's task is complete, write a crisp 1-line final summary of what you did (e.g. "인용 게시 완료" or "Posted the quote post").
    """ // copy:prompt
}
