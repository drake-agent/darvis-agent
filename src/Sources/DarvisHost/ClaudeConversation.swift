import Foundation
import Darwin
import DarvisCore

public actor ClaudeConversation {
    public enum Failure: Error, Equatable {
        case beforeStart(String)
        case failed(String)
    }

    private let executable: URL
    private let tools: ConversationTools
    private let server: ConversationMCPServer
    private let directory: URL
    private let timeout: Duration
    private let log: ProcessLog
    private let childEnvironment: [String: String]?
    private var contextBySession: [String: Int] = [:]

    public func contextTokens(chain: UUID) -> Int? { sessions[chain].flatMap { contextBySession[$0] } }

    private var sessions: [UUID: String] = [:] {
        didSet {
            guard let sessionsFile else { return }
            if sessionsFileDamaged { Self.refuseSave(file: sessionsFile) } else { Self.saveSessions(sessions, file: sessionsFile) }
        }
    }
    private let sessionsFile: URL?
    private let sessionsFileDamaged: Bool
    private var restored: Set<UUID> = []
    package static let restoredProfile = "restored"
    private var sentMemoryVersions: [UUID: Int] = [:]
    private var soulSections: [String: String] = [:]
    private var soulReceipts: [String: String] = [:]
    private var sentProfileDigests: [UUID: String?] = [:]
    private var busy = false
    private var waiting: [(UUID, CheckedContinuation<Void, Error>)] = []
    public private(set) var lastToolNames: [String] = []

    package static func chatEnvironment() -> [String: String] {
        SealedEnvironment.build(for: .claude)
    }

    public init(executable: URL, tools: ConversationTools, server: ConversationMCPServer? = nil,
                workingDirectory: URL = DarvisProfile.supportDirectory
                    .appendingPathComponent("claude-conversation", isDirectory: true),
                timeout: Duration = .seconds(300),
                logDirectory: URL = DarvisProfile.supportDirectory,
                environment: [String: String]? = nil, persistsSessions: Bool = false) {
        self.executable = executable
        self.tools = tools
        self.server = server ?? ConversationMCPServer(tools: tools)
        self.directory = workingDirectory
        self.timeout = timeout
        self.log = ProcessLog(directory: logDirectory, name: "claude-conversation")
        self.childEnvironment = environment
        let file = workingDirectory.deletingLastPathComponent()
            .appendingPathComponent(workingDirectory.lastPathComponent + "-sessions.json")
        self.sessionsFile = persistsSessions ? file : nil
        let found = persistsSessions ? Self.readSessions(file: file) : [:]
        self.sessionsFileDamaged = found == nil
        if persistsSessions {
            let saved = found ?? [:]
            self.sessions = saved
            self.restored = Set(saved.keys)
            for chain in saved.keys { self.sentProfileDigests[chain] = .some(Self.restoredProfile) }
        }
    }

    package static func loadSessions(file: URL) -> [UUID: String] { readSessions(file: file) ?? [:] }

    package static func readSessions(file: URL) -> [UUID: String]? {
        let data: Data
        switch StoreFileRead.read(file) {
        case .missing: return [:]
        case .unreadable: return nil
        case .read(let bytes): data = bytes
        }
        guard let raw = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        var out: [UUID: String] = [:]
        for (chain, session) in raw {
            guard let id = UUID(uuidString: chain), UUID(uuidString: session) != nil else { continue }
            out[id] = session
        }
        return out
    }

    package static func saveSessions(_ sessions: [UUID: String], file: URL) {
        let raw = Dictionary(uniqueKeysWithValues: sessions.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock) } catch {
            FileHandle.standardError.write(Data("claude: session map not saved: \(error.localizedDescription)\n".utf8))
        }
    }

    private static func refuseSave(file: URL) {
        FileHandle.standardError.write(Data("claude: session map not saved: \(file.lastPathComponent) could not be read at launch; kept as is\n".utf8))
    }

    public func turn(chain: UUID, prompt: String, history: [ConversationMessage], effort: String = "low", voice: Bool = false,
                     catchUp: ConversationCatchUp.Block = .empty, model: String? = nil, onAccepted: (@Sendable () -> Void)? = nil,
                     onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        try LocalConversation.validateTurn(prompt)
        guard !SecretText.containsCredentials(([prompt] + history.map(\.text)).joined(separator: "\n")) else {
            throw DarvisError.unsupported("인증키·비밀번호 같은 내용 있음 · 지운 뒤 다시 보내기")
        }
        try await acquireTurn()
        defer { releaseTurn() }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let grant = try await server.open(prompt: prompt, confirm: ConversationTools.confirmation, turn: ConversationTurn.id, chain: ConversationTurn.chain)
        let pointed = ConversationTurn.attachments
        let moment = ConversationTurn.moment, momentAllowed = ConversationTurn.momentAllowed
        do {
            let answer = try await converse(chain: chain, prompt: prompt, history: history, effort: effort, model: model, voice: voice, pointed: pointed,
                                            moment: moment, momentAllowed: momentAllowed,
                                            catchUp: catchUp, onAccepted: onAccepted, grant: grant, onDelta: onDelta)
            lastToolNames = await server.close(grant)
            log.append("turn ok tools=\(lastToolNames.joined(separator: ","))")
            return answer
        } catch {
            lastToolNames = await server.close(grant)
            log.append("turn failed: \(error)")
            if error is CancellationError { throw error }
            if case Failure.beforeStart(let message) = error { throw DarvisError.unsupported(message) }
            if case Failure.failed(let message) = error { throw DarvisError.unsupported(message) }
            throw error
        }
    }

    package func acquireTurn() async throws {
        if let delay = TimingFaults.shared.delay("claude.turn") { try? await Task.sleep(for: delay) }
        if !busy { busy = true; return }
        let token = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiting.append((token, continuation))
            }
        } onCancel: { Task { await self.cancelWaiting(token) } }
    }

    package func releaseTurn() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().1.resume() }
    }

    package var queuedTurnCount: Int { waiting.count }

    private func cancelWaiting(_ token: UUID) {
        guard let index = waiting.firstIndex(where: { $0.0 == token }) else { return }
        waiting.remove(at: index).1.resume(throwing: CancellationError())
    }

    private func converse(chain: UUID, prompt: String, history: [ConversationMessage], effort: String, model: String? = nil, voice: Bool,
                          pointed: [PointingAttachment] = [], moment: MomentSnapshot? = nil,
                          momentAllowed: @escaping @Sendable () -> Bool, catchUp: ConversationCatchUp.Block = .empty,
                          onAccepted: (@Sendable () -> Void)? = nil,
                          grant: ConversationMCPServer.Grant, onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let memory = await tools.memory.snapshot()
        let sendMemory = sessions[chain] == nil || sentMemoryVersions[chain] != memory.version
        let profileState = tools.profile?.profileState()
        func inputs(_ build: (MomentSnapshot?) -> String) throws -> (shared: String, unshared: String?) {
            let unshared = try Self.message(build(nil), images: pointed)
            guard moment != nil, momentAllowed() else { return (unshared, nil) }
            return (try Self.message(build(moment), images: pointed), unshared)
        }
        if let existing = sessions[chain] {
            let plan = ProfileDelivery.plan(profileState, last: sentProfileDigests[chain], newThread: false)
            let taken = AcceptedFlag()
            let accept: @Sendable () -> Void = { taken.set(); onAccepted?() }
            let soulNow = DarvisSoul.filesBlock()
            let soul = DarvisSoul.changedFiles(sent: soulReceipts[existing], current: soulNow)
            do {
                let firstAfterRelaunch = restored.contains(chain)
                let input = try inputs { Self.input(prompt: prompt, history: firstAfterRelaunch ? history : nil, memory: sendMemory ? memory : nil,
                                                    voice: voice, pointed: pointed, moment: $0, catchUp: catchUp, profile: plan.text, soul: soul) }
                let answer = try await run(session: existing, resume: true, input: input.shared, unshared: input.unshared, momentAllowed: momentAllowed,
                                           images: !pointed.isEmpty, effort: effort, model: model, grant: grant, onAccepted: accept, onDelta: onDelta)
                sentMemoryVersions[chain] = memory.version
                if let record = plan.record { sentProfileDigests[chain] = record }
                soulReceipts[existing] = soulNow
                restored.remove(chain)
                return answer
            } catch Failure.beforeStart {
                log.append("resume failed before start; starting a new session")
                sessions[chain] = nil
            } catch {
                if taken.value, let record = plan.record { sentProfileDigests[chain] = record }
                if taken.value { soulReceipts[existing] = soulNow }
                throw error
            }
        }
        let session = UUID().uuidString.lowercased()
        soulReceipts[session] = DarvisSoul.filesBlock()
        let fresh = ProfileDelivery.plan(profileState, last: nil, newThread: true)
        let input = try inputs { Self.input(prompt: prompt, history: history, memory: memory, voice: voice, pointed: pointed, moment: $0, profile: fresh.text) }
        let answer = try await run(session: session, resume: false, input: input.shared, unshared: input.unshared, momentAllowed: momentAllowed,
                                   images: !pointed.isEmpty, effort: effort, model: model, grant: grant, onAccepted: onAccepted, onDelta: onDelta)
        sessions[chain] = session
        restored.remove(chain)
        sentMemoryVersions[chain] = memory.version
        if let record = fresh.record { sentProfileDigests[chain] = record }
        return answer
    }

    package static func systemPrompt(computer: Bool) -> String {
        ConversationPrompting.instructions(computer: computer) + " " + developerInstructions
    }

    package static let developerInstructions = "각 사용자 메시지는 JSON입니다. prompt는 이번 요청, history는 이전 대화, replyLanguage는 답할 언어, today는 사용자의 오늘 날짜, now는 현재 시각입니다. inputMode가 voice이면 prompt는 음성을 받아 적은 글이라 잘못 들린 낱말이 있을 수 있습니다. replyLanguage로 답하세요. replyLanguage가 English이면 한국어를 섞지 말고 영어로만 답하세요. 단, prompt가 다른 답변 언어나 번역을 명시하면 그 요청을 따르세요. memory는 이전 대화에서 기억해 둔 사용자에 관한 사실입니다. memory가 없는 메시지는 이전에 받은 memory가 그대로라는 뜻입니다. 답에 필요하면 묻지 말고 바로 쓰고, 없는 사실을 있다고 하지 마세요. " + EstateProfile.glossary + " profile이 없는 메시지는 이전에 받은 profile이 그대로라는 뜻입니다. profile이 빈 문자열이면 이전 profile을 잊으세요. " + DarvisSoul.turnGlossary + " Darvis 도구는 mcp__darvis__ 로 시작하는 이름입니다. 예를 들어 날씨는 mcp__darvis__get_weather, 기억은 mcp__darvis__remember입니다. Darvis 자신의 설정을 바꿔 달라고 하면 mcp__darvis__change_setting을, 되돌려 달라고 하면 mcp__darvis__undo_setting을 쓰고, 고를 값이 애매하면 mcp__darvis__setting_options로 먼저 보세요. 웹 검색은 WebSearch를 쓰세요. " + ConversationPrompting.momentGlossary + " 자연스러운 답변만 출력하세요."

    package static func arguments(sessionID: String, resume: Bool, grant: ConversationMCPServer.Grant?, effort: String, systemPrompt: String,
                                  images: Bool = false, model: String? = nil) -> [String] {
        var servers: [String: Any] = [:]
        if let grant {
            servers["darvis"] = ["type": "http", "url": grant.url.absoluteString, "headers": ["Authorization": "Bearer \(grant.token)"]]
        }
        let config = (try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? #"{"mcpServers":{}}"#
        return ["--print", "--verbose", "--output-format", "stream-json", "--include-partial-messages", "--input-format", images ? "stream-json" : "text",
                "--setting-sources", "", "--strict-mcp-config", "--mcp-config", config,
                "--tools", "WebSearch,WebFetch", "--allowedTools", "WebSearch,WebFetch,mcp__darvis",
                "--permission-mode", "dontAsk", "--no-chrome", "--disable-slash-commands",
                "--effort", ["medium", "high", "xhigh", "max"].contains(effort) ? effort : "low",
                "--system-prompt", systemPrompt]
            + (model.map { DarvisSelfPreset.validModel($0) ? ["--model", $0] : [] } ?? [])
            + [resume ? "--resume" : "--session-id", sessionID]
    }

    package static func input(prompt: String, history: [ConversationMessage]?, memory: ConversationMemory.Snapshot?, voice: Bool = false,
                              pointed: [PointingAttachment] = [], moment: MomentSnapshot? = nil,
                              catchUp: ConversationCatchUp.Block = .empty, profile: String? = nil, soul: String? = nil) -> String {
        var payload = ConversationPrompting.turnPayload(prompt: prompt, voice: voice, pointed: pointed, moment: moment)
        payload.merge(ConversationCatchUp.payload(catchUp)) { current, _ in current }
        if let history, !history.isEmpty { payload["history"] = history.map { ["role": $0.role.rawValue, "text": $0.text] } }
        if let memory {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            payload["memory"] = memory.facts.map { ["text": $0.text, "since": formatter.string(from: $0.createdAt)] }
        }
        if let profile { payload["profile"] = profile }
        if let soul { payload["soul"] = soul }
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    package static func message(_ text: String, images: [PointingAttachment]) throws -> String {
        guard !images.isEmpty else { return text }
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": try content(text, images: images)]]
        return String(decoding: try JSONSerialization.data(withJSONObject: line), as: UTF8.self) + "\n"
    }

    package static func content(_ text: String, images: [PointingAttachment]) throws -> [[String: Any]] {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        for image in images {
            let data = try Data(contentsOf: URL(fileURLWithPath: image.path))
            guard data.count <= 12_000_000 else { throw DarvisError.unsupported("가리킨 화면 그림 보내기 실패 · 너무 큼") }
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": data.base64EncodedString()]])
        }
        return content
    }

    package static func environment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT"] {
            environment.removeValue(forKey: key)
        }
        return environment
    }

    private func run(session: String, resume: Bool, input: String, unshared: String? = nil, momentAllowed: (@Sendable () -> Bool)? = nil,
                     images: Bool = false, effort: String, model: String? = nil, grant: ConversationMCPServer.Grant,
                     onAccepted: (@Sendable () -> Void)? = nil,
                     onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let soul = resume ? soulSections[session] ?? DarvisSoul.section() : DarvisSoul.section()
        soulSections[session] = soul
        let systemPrompt = DarvisSoul.$pinned.withValue(soul) {
            Self.systemPrompt(computer: tools.computer != nil)
        }
        let arguments = Self.arguments(sessionID: session, resume: resume, grant: grant, effort: effort,
                                       systemPrompt: systemPrompt, images: images, model: model)
        let seconds = timeout.inSeconds
        let lines = Self.lines(executable: executable, arguments: arguments, input: input, unshared: unshared, momentAllowed: momentAllowed,
                               directory: directory, timeout: seconds, log: log,
                               onAccepted: onAccepted, environment: childEnvironment,
                               mcpPort: grant.url.port.map(UInt16.init))
        var parser = ClaudeStreamParser(sessionID: session)
        let activity = ConversationTools.activity
        for try await line in lines {
            try Task.checkCancellation()
            if let text = try parser.receive(line) { await onDelta(ConversationPrompting.spoken(text)) }
            if let tool = parser.takeStartedTool() { await activity?(tool) }
            if parser.finished { break }
        }
        if let tokens = parser.contextTokens { contextBySession[session] = tokens }
        return ConversationPrompting.spoken(try parser.answer())
    }

    package static func acceptsInput(_ line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return false }
        return ["assistant", "user", "stream_event", "result"].contains(type)
    }

    package static func lines(executable: URL, arguments: [String], input: String, unshared: String? = nil,
                              momentAllowed: (@Sendable () -> Bool)? = nil, directory: URL, timeout: TimeInterval,
                              log: ProcessLog, onAccepted: (@Sendable () -> Void)? = nil,
                              environment sealed: [String: String]? = nil,
                              mcpPort: UInt16? = nil) -> ClaudeLines {
        let trace = ConversationTurn.id
        func traced(_ kind: TraceEvent.Kind, _ text: @autoclosure () -> String) {
            if let trace { TraceRecorder.shared.record(.init(trace: trace, kind: kind, source: "claude-conversation", text: text())) }
        }
        return ClaudeLines(AsyncThrowingStream { continuation in
            let process = Process() // pattern-ok:
            if let remote = RemoteAgentConfig.target(for: executable, expected: .claude),
               let launch = RemoteAgentTransport.launch(
                   target: remote,
                   mode: "conversation",
                   arguments: arguments,
                   reverseForwards: mcpPort.map { [(remotePort: $0, localPort: $0)] } ?? []
               ) {
                process.executableURL = launch.executable
                process.arguments = launch.arguments
                process.environment = launch.environment
            } else {
                process.executableURL = executable
                process.arguments = arguments
                process.currentDirectoryURL = directory
                process.environment = sealed ?? environment()
            }
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
            let exit = ChildProcess.ExitWatch(process)
            let task = Task.detached {
                do {
                    try ChildPipe.ignoreSigpipe(stdin.fileHandleForWriting)
                    try process.run()
                    let limit = DispatchTime.now() + timeout + 6
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        guard process.isRunning else { return }
                        log.append("timeout after \(Int(timeout)) s; stopping Claude Code")
                        ChildProcess.stop(process)
                    }
                    do {
                        let input = unshared.map { momentAllowed?() == false ? $0 : input } ?? input
                        traced(.wireOut, input)
                        _ = ChildProcess.writeAll(stdin.fileHandleForWriting, Data(input.utf8), until: limit, stop: { exit.exited(for: 2) })
                        try stdin.fileHandleForWriting.close()
                    } catch { try? stdin.fileHandleForWriting.close() }
                    let errors = Task.detached {
                        var data = Data()
                        while case .data(let chunk) = ChildProcess.readSome(stderr.fileHandleForReading, until: limit, stop: { exit.exited(for: 2) }) {
                            data.append(chunk)
                            if data.count > 4_000 { data = Data(data.suffix(2_000)) }
                        }
                        let text = String(decoding: data.suffix(2_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { log.append("stderr: \(text)") }
                    }
                    var buffer = Data()
                    var total = 0
                    var accepted = false
                    while true {
                        try Task.checkCancellation()
                        guard case .data(let chunk) = ChildProcess.readSome(stdout.fileHandleForReading, until: limit,
                                                                        stop: { Task.isCancelled || exit.exited(for: 2) }) else {
                            if Task.isCancelled { throw CancellationError() }
                            break
                        }
                        total += chunk.count
                        guard total <= 8_000_000 else { throw ClaudeConversation.Failure.failed("Claude 응답이 너무 커서 중단했어요.") }
                        buffer.append(chunk)
                        while let newline = buffer.firstIndex(of: 10) {
                            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                            if !line.isEmpty {
                                if !accepted, acceptsInput(line) { accepted = true; onAccepted?() }
                                let text = String(decoding: line, as: UTF8.self)
                                traced(.wireIn, text)
                                continuation.yield(text)
                            }
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(String(decoding: buffer, as: UTF8.self)) }
                    if !exit.wait(until: limit) { ChildProcess.stop(process, grace: 0) }
                    await errors.value
                    if Task.isCancelled { throw CancellationError() }
                    continuation.finish()
                } catch {
                    if process.isRunning { process.terminate() }
                    continuation.finish(throwing: error is CancellationError ? error
                        : (error as? ClaudeConversation.Failure) ?? ClaudeConversation.Failure.beforeStart("Claude Code를 시작하지 못했어요. 설치와 로그인 상태를 확인해 주세요."))
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                ChildProcess.stop(process)
            }
        })
    }
}

package struct ClaudeLines: AsyncSequence, Sendable {
    package typealias Element = String
    private let stream: AsyncThrowingStream<String, Error>

    fileprivate init(_ stream: AsyncThrowingStream<String, Error>) {
        self.stream = stream
    }

    package struct Iterator: AsyncIteratorProtocol {
        private var base: AsyncThrowingStream<String, Error>.Iterator

        fileprivate init(_ base: AsyncThrowingStream<String, Error>.Iterator) {
            self.base = base
        }

        package mutating func next() async throws -> String? {
            try Task.checkCancellation()
            let value = try await base.next()
            try Task.checkCancellation()
            return value
        }
    }

    package func makeAsyncIterator() -> Iterator {
        Iterator(stream.makeAsyncIterator())
    }
}

package struct ClaudeStreamParser {
    private let sessionID: String
    private(set) var started = false
    private(set) var finished = false
    private(set) var toolNames: [String] = []
    private var startedTool: String?
    private var said = ""
    private var result: String?
    private var failure: String?
    package private(set) var contextTokens: Int?

    package init(sessionID: String) { self.sessionID = sessionID }

    package mutating func receive(_ line: String) throws -> String? {
        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = event["type"] as? String else { return nil }
        switch type {
        case "system":
            if event["subtype"] as? String == "init" {
                guard event["session_id"] as? String == sessionID else {
                    throw ClaudeConversation.Failure.failed("Claude Code가 다른 대화로 답하려 해서 멈췄어요.")
                }
                started = true
            }
        case "stream_event":
            guard started, event["parent_tool_use_id"] == nil || event["parent_tool_use_id"] is NSNull,
                  let inner = event["event"] as? [String: Any] else { return nil }
            if inner["type"] as? String == "content_block_start",
               let block = inner["content_block"] as? [String: Any], block["type"] as? String == "tool_use" {
                said = ""
                startedTool = block["name"] as? String
                return nil
            }
            if inner["type"] as? String == "content_block_start",
               (inner["content_block"] as? [String: Any])?["type"] as? String == "text", !said.isEmpty, said.last?.isWhitespace == false {
                said += " "
            }
            if inner["type"] as? String == "content_block_delta", let delta = inner["delta"] as? [String: Any],
               delta["type"] as? String == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                said += text
                guard said.utf8.count <= 12_000 else { throw ClaudeConversation.Failure.failed("Claude 답변이 너무 길어 멈췄어요.") }
                return said
            }
        case "assistant":
            if event["error"] as? String == "authentication_failed" {
                failure = "이 Mac의 Claude Code에 로그인이 필요해요. 터미널에서 claude를 실행해 로그인한 뒤 다시 보내 주세요."
            }
            if event["parent_tool_use_id"] == nil || event["parent_tool_use_id"] is NSNull,
               let usage = (event["message"] as? [String: Any])?["usage"] as? [String: Any] {
                let count = { (key: String) in max(0, (usage[key] as? NSNumber)?.intValue ?? 0) }
                let total = count("input_tokens") + count("cache_read_input_tokens") + count("cache_creation_input_tokens") + count("output_tokens")
                if total > 0 { contextTokens = total }
            }
            if let content = (event["message"] as? [String: Any])?["content"] as? [[String: Any]] {
                for block in content where block["type"] as? String == "tool_use" {
                    if let name = block["name"] as? String { toolNames.append(name) }
                }
            }
        case "result":
            finished = true
            if event["is_error"] as? Bool != false || event["subtype"] as? String != "success" {
                failure = failure ?? "Claude가 답변을 끝내지 못했어요. 로그인과 사용량을 확인해 주세요."
            } else {
                result = event["result"] as? String
            }
        default: break
        }
        return nil
    }

    package mutating func takeStartedTool() -> String? {
        defer { startedTool = nil }
        return startedTool
    }

    package func answer() throws -> String {
        guard started else {
            throw ClaudeConversation.Failure.beforeStart(failure ?? "Claude Code를 시작하지 못했어요. 설치와 로그인 상태를 확인해 주세요.")
        }
        if let failure { throw failed(failure) }
        guard finished else { throw failed("Claude가 답변을 끝내지 못하고 멈췄어요.") }
        let final = (result ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = final.isEmpty ? said.trimmingCharacters(in: .whitespacesAndNewlines) : final
        guard !text.isEmpty else { throw failed("Claude가 빈 답변을 보냈어요.") }
        return text
    }

    private func failed(_ message: String) -> Error {
        let failure = ClaudeConversation.Failure.failed(message)
        return toolNames.isEmpty ? failure : ConversationToolsRan(underlying: failure)
    }
}

public struct ConversationToolsRan: LocalizedError {
    public let underlying: Error
    public init(underlying: Error) { self.underlying = underlying }
    public var errorDescription: String? { "도구를 이미 실행해서 다시 시도하지 않았어요. 결과를 확인해 주세요." }
}

public enum ConversationFallback {
    public static func primaryFirst(onDelta: @escaping @Sendable (String) async -> Void,
                                    primary: (@escaping @Sendable (String) async -> Void) async throws -> String,
                                    fallback: (@escaping @Sendable (String) async -> Void) async throws -> String) async throws -> String {
        let spoke = SpokeOnce()
        do {
            return try await primary { text in
                await spoke.set()
                await onDelta(text)
            }
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            if await spoke.value || error is ConversationToolsRan { throw error }
            return try await fallback(onDelta)
        }
    }
}

private actor SpokeOnce {
    private(set) var value = false
    func set() { value = true }
}

private final class AcceptedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func set() { lock.withLock { taken = true } }
    var value: Bool { lock.withLock { taken } }
}
