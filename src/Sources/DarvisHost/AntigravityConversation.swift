import Foundation
import Darwin
import DarvisCore

public actor AntigravityConversation {
    public enum Failure: Error, Equatable {
        case beforeStart(String)
        case failed(String)
    }

    public static let defaultModel = "gemini-4-neon"

    private let executable: URL
    private let localFallbackExecutable: URL?
    private let tools: ConversationTools?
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
    private var sentMemoryVersions: [UUID: Int] = [:]
    private var soulReceipts: [String: String] = [:]
    private var sentProfileDigests: [UUID: String?] = [:]
    private var remoteBackoffUntil: ContinuousClock.Instant?
    private var busy = false
    private var waiting: [(UUID, CheckedContinuation<Void, Error>)] = []

    package static func chatEnvironment() -> [String: String] {
        SealedEnvironment.acp(overrides: [:])
    }

    public init(executable: URL, localFallbackExecutable: URL? = nil, tools: ConversationTools? = nil,
                workingDirectory: URL = DarvisProfile.supportDirectory
                    .appendingPathComponent("antigravity-conversation", isDirectory: true),
                timeout: Duration = .seconds(300),
                logDirectory: URL = DarvisProfile.supportDirectory,
                environment: [String: String]? = nil, persistsSessions: Bool = false) {
        self.executable = executable
        self.localFallbackExecutable = localFallbackExecutable
        self.tools = tools
        self.directory = workingDirectory
        self.timeout = timeout
        self.log = ProcessLog(directory: logDirectory, name: "antigravity-conversation")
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
            for chain in saved.keys { self.sentProfileDigests[chain] = .some(ClaudeConversation.restoredProfile) }
        }
    }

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
            guard let id = UUID(uuidString: chain), Self.validConversationID(session) else { continue }
            out[id] = session
        }
        return out
    }

    package static func validConversationID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)
        } && id.unicodeScalars.allSatisfy(\.isASCII)
    }

    package static func saveSessions(_ sessions: [UUID: String], file: URL) {
        let raw = Dictionary(uniqueKeysWithValues: sessions.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock) } catch {
            FileHandle.standardError.write(Data("antigravity: session map not saved: \(error.localizedDescription)\n".utf8))
        }
    }

    private static func refuseSave(file: URL) {
        FileHandle.standardError.write(Data("antigravity: session map not saved: \(file.lastPathComponent) could not be read at launch; kept as is\n".utf8))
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
        let pointed = ConversationTurn.attachments
        let moment = ConversationTurn.moment, momentAllowed = ConversationTurn.momentAllowed
        do {
            let answer = try await converse(chain: chain, prompt: prompt, history: history, effort: effort, model: model, voice: voice,
                                            pointed: pointed, moment: moment, momentAllowed: momentAllowed,
                                            catchUp: catchUp, onAccepted: onAccepted, onDelta: onDelta)
            log.append("turn ok")
            return answer
        } catch {
            log.append("turn failed: \(error)")
            if error is CancellationError { throw error }
            if case Failure.beforeStart(let message) = error { throw DarvisError.unsupported(message) }
            if case Failure.failed(let message) = error { throw DarvisError.unsupported(message) }
            throw error
        }
    }

    private func acquireTurn() async throws {
        if !busy { busy = true; return }
        let token = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiting.append((token, continuation))
            }
        } onCancel: { Task { await self.cancelWaiting(token) } }
    }

    private func releaseTurn() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().1.resume() }
    }

    private func cancelWaiting(_ token: UUID) {
        guard let index = waiting.firstIndex(where: { $0.0 == token }) else { return }
        waiting.remove(at: index).1.resume(throwing: CancellationError())
    }

    private func converse(chain: UUID, prompt: String, history: [ConversationMessage], effort: String, model: String?, voice: Bool,
                          pointed: [PointingAttachment], moment: MomentSnapshot?, momentAllowed: @escaping @Sendable () -> Bool,
                          catchUp: ConversationCatchUp.Block, onAccepted: (@Sendable () -> Void)?,
                          onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let memory = await tools?.memory.snapshot()
        let sendMemory = sessions[chain] == nil || (memory.map { sentMemoryVersions[chain] != $0.version } ?? false)
        let profileState = tools?.profile?.profileState()
        let resolvedModel = Self.normalizedModel(model)
        let resolvedEffort = Self.normalizedEffort(effort, for: resolvedModel)

        func frames(_ build: (MomentSnapshot?) -> String) throws -> (shared: String, unshared: String?) {
            let unshared = try Self.streamInputLine(build(nil))
            guard moment != nil, momentAllowed() else { return (unshared, nil) }
            return (try Self.streamInputLine(build(moment)), unshared)
        }

        if let existing = sessions[chain] {
            let plan = ProfileDelivery.plan(profileState, last: sentProfileDigests[chain], newThread: false)
            let taken = AntigravityAcceptedFlag()
            let accept: @Sendable () -> Void = { taken.set(); onAccepted?() }
            let soulNow = DarvisSoul.filesBlock()
            let soul = DarvisSoul.changedFiles(sent: soulReceipts[existing], current: soulNow)
            do {
                let firstAfterRelaunch = restored.contains(chain)
                let frame = try frames {
                    Self.turnMessage(prompt: prompt, history: firstAfterRelaunch ? history : nil,
                                     memory: sendMemory ? memory : nil, voice: voice, pointed: pointed,
                                     moment: $0, catchUp: catchUp, profile: plan.text, soul: soul,
                                     includeInstructions: firstAfterRelaunch)
                }
                let result = try await runWithFallback(conversationID: existing, input: frame.shared, unshared: frame.unshared,
                                                       momentAllowed: momentAllowed, model: resolvedModel, effort: resolvedEffort,
                                                       onAccepted: accept, onDelta: onDelta)
                let finalID = result.conversationID ?? existing
                sessions[chain] = finalID
                if let memory { sentMemoryVersions[chain] = memory.version }
                if let record = plan.record { sentProfileDigests[chain] = record }
                soulReceipts[finalID] = soulNow
                restored.remove(chain)
                return result.answer
            } catch Failure.beforeStart {
                log.append("resume failed before start; starting a new session")
                sessions[chain] = nil
            } catch {
                if taken.value, let record = plan.record { sentProfileDigests[chain] = record }
                if taken.value { soulReceipts[existing] = soulNow }
                throw error
            }
        }

        let fresh = ProfileDelivery.plan(profileState, last: nil, newThread: true)
        let frame = try frames {
            Self.turnMessage(prompt: prompt, history: history, memory: memory, voice: voice, pointed: pointed,
                             moment: $0, catchUp: .empty, profile: fresh.text, soul: nil, includeInstructions: true)
        }
        let result = try await runWithFallback(conversationID: nil, input: frame.shared, unshared: frame.unshared,
                                               momentAllowed: momentAllowed, model: resolvedModel, effort: resolvedEffort,
                                               onAccepted: onAccepted, onDelta: onDelta)
        if let newID = result.conversationID {
            sessions[chain] = newID
            soulReceipts[newID] = DarvisSoul.filesBlock()
        }
        restored.remove(chain)
        if let memory { sentMemoryVersions[chain] = memory.version }
        if let record = fresh.record { sentProfileDigests[chain] = record }
        return result.answer
    }

    public static func normalizedModel(_ model: String?) -> String {
        guard let raw = model?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, DarvisSelfPreset.validModel(raw) else { return defaultModel }
        return raw
    }

    public static func normalizedEffort(_ effort: String, for model: String) -> String {
        let lower = effort.lowercased()
        let isCarbon = model.lowercased().hasPrefix("gemini-4-carbon")
        switch lower {
        case "low": return "low"
        case "medium": return "medium"
        case "high": return "high"
        case "xhigh", "max": return isCarbon ? "high" : "xhigh"
        default: return "low"
        }
    }

    package static func arguments(model: String, effort: String, conversationID: String?) -> [String] {
        var args = ["--input-format", "stream-json", "--output-format", "stream-json",
                    "--disable-slash-commands", "--model", model, "--effort", effort]
        if let conversationID, validConversationID(conversationID) {
            args += ["--conversation", conversationID]
        }
        return args
    }

    package static func turnMessage(prompt: String, history: [ConversationMessage]?, memory: ConversationMemory.Snapshot?,
                                    voice: Bool = false, pointed: [PointingAttachment] = [], moment: MomentSnapshot? = nil,
                                    catchUp: ConversationCatchUp.Block = .empty, profile: String? = nil, soul: String? = nil,
                                    includeInstructions: Bool) -> String {
        let json = ClaudeConversation.input(prompt: prompt, history: history, memory: memory, voice: voice,
                                            pointed: pointed, moment: moment, catchUp: catchUp, profile: profile, soul: soul)
        guard includeInstructions else { return json }
        let instructions = ConversationPrompting.instructions(computer: false)
            + " 이 대화는 Antigravity 직접 대화 모드입니다. 파일 수정·터미널 명령 실행·권한 요청 없이 대화와 지식만으로 자연스럽게 답하세요. "
            + "아래 JSON의 prompt가 현재 요청이며, replyLanguage로 답하세요."
        return instructions + "\n\n" + json
    }

    package static func streamInputLine(_ content: String) throws -> String {
        let envelope: [String: Any] = ["event": "user", "message": ["content": content]]
        let data = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private struct RunResult {
        let conversationID: String?
        let answer: String
    }

    private func runWithFallback(conversationID: String?, input: String, unshared: String?,
                                 momentAllowed: (@Sendable () -> Bool)?, model: String, effort: String,
                                 onAccepted: (@Sendable () -> Void)?,
                                 onDelta: @escaping @Sendable (String) async -> Void) async throws -> RunResult {
        let args = Self.arguments(model: model, effort: effort, conversationID: conversationID)
        let remoteTarget = RemoteAgentConfig.target(for: executable, expected: .antigravity)
        let localURL = Self.usableLocalExecutable(primary: executable, fallback: localFallbackExecutable)
        let now = ContinuousClock.now

        if remoteTarget != nil, let localURL, let until = remoteBackoffUntil, now < until {
            return try await runOnce(executable: localURL, remote: nil, arguments: args, input: input, unshared: unshared,
                                     momentAllowed: momentAllowed, onAccepted: onAccepted, onDelta: onDelta)
        }

        do {
            let result = try await runOnce(executable: executable, remote: remoteTarget, arguments: args, input: input,
                                           unshared: unshared, momentAllowed: momentAllowed, onAccepted: onAccepted, onDelta: onDelta)
            if remoteTarget != nil { remoteBackoffUntil = nil }
            return result
        } catch Failure.beforeStart(let message) where remoteTarget != nil && localURL != nil {
            log.append("remote agy failed before start (\(message)); falling back to local \(localURL!.path)")
            remoteBackoffUntil = ContinuousClock.now + .seconds(300)
            let localArgs = Self.arguments(model: model, effort: effort, conversationID: nil)
            return try await runOnce(executable: localURL!, remote: nil, arguments: localArgs, input: input, unshared: unshared,
                                     momentAllowed: momentAllowed, onAccepted: onAccepted, onDelta: onDelta)
        }
    }

    package static func usableLocalExecutable(primary: URL, fallback: URL?,
                                              isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        if let fallback, !RemoteAgentConfig.isVirtual(fallback), isExecutable(fallback.path) { return fallback }
        if !RemoteAgentConfig.isVirtual(primary), isExecutable(primary.path) { return primary }
        return nil
    }

    private func runOnce(executable: URL, remote: RemoteAgentConfig.Target?, arguments: [String],
                         input: String, unshared: String?, momentAllowed: (@Sendable () -> Bool)?,
                         onAccepted: (@Sendable () -> Void)?,
                         onDelta: @escaping @Sendable (String) async -> Void) async throws -> RunResult {
        let lines = Self.lines(executable: executable, remote: remote, arguments: arguments, input: input,
                               unshared: unshared, momentAllowed: momentAllowed, directory: directory,
                               timeout: timeout.inSeconds, log: log, onAccepted: onAccepted,
                               environment: childEnvironment)
        var parser = AntigravityStreamParser()
        for try await line in lines {
            try Task.checkCancellation()
            if let text = try parser.receive(line) {
                await onDelta(ConversationPrompting.spoken(text))
            }
            if parser.finished { break }
        }
        if let id = parser.conversationID, let tokens = parser.contextTokens {
            contextBySession[id] = tokens
        }
        return RunResult(conversationID: parser.conversationID, answer: ConversationPrompting.spoken(try parser.answer()))
    }

    package static func acceptsInput(_ line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let event = object["event"] as? String else { return false }
        if event == "step_update" { return true }
        if event == "result", let result = object["result"] as? [String: Any],
           (result["status"] as? String) == "SUCCESS" { return true }
        return false
    }

    package static func lines(executable: URL, remote: RemoteAgentConfig.Target?, arguments: [String],
                              input: String, unshared: String? = nil, momentAllowed: (@Sendable () -> Bool)? = nil,
                              directory: URL, timeout: TimeInterval, log: ProcessLog,
                              onAccepted: (@Sendable () -> Void)? = nil,
                              environment sealed: [String: String]? = nil) -> AsyncThrowingStream<String, Error> {
        let trace = ConversationTurn.id
        func traced(_ kind: TraceEvent.Kind, _ text: @autoclosure () -> String) {
            if let trace { TraceRecorder.shared.record(.init(trace: trace, kind: kind, source: "antigravity-conversation", text: text())) }
        }
        return AsyncThrowingStream { continuation in
            let process = Process() // pattern-ok:
            if let remote,
               let launch = RemoteAgentTransport.launch(target: remote, mode: "conversation", arguments: arguments) {
                process.executableURL = launch.executable
                process.arguments = launch.arguments
                process.environment = launch.environment
            } else {
                process.executableURL = executable
                process.arguments = arguments
                process.currentDirectoryURL = directory
                process.environment = sealed ?? chatEnvironment()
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
                        log.append("timeout after \(Int(timeout)) s; stopping Antigravity")
                        ChildProcess.stop(process)
                    }
                    do {
                        let payload = unshared.map { momentAllowed?() == false ? $0 : input } ?? input
                        traced(.wireOut, payload)
                        _ = ChildProcess.writeAll(stdin.fileHandleForWriting, Data(payload.utf8), until: limit, stop: { exit.exited(for: 2) })
                        try stdin.fileHandleForWriting.close()
                    } catch { try? stdin.fileHandleForWriting.close() }
                    let errors = Task.detached { () -> String in
                        var data = Data()
                        while case .data(let chunk) = ChildProcess.readSome(stderr.fileHandleForReading, until: limit, stop: { exit.exited(for: 2) }) {
                            data.append(chunk)
                            if data.count > 4_000 { data = Data(data.suffix(2_000)) }
                        }
                        let text = String(decoding: data.suffix(2_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { log.append("stderr: \(text)") }
                        return text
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
                        guard total <= 8_000_000 else { throw AntigravityConversation.Failure.failed("Antigravity 응답이 너무 커서 중단했어요.") }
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
                    let stderrText = await errors.value
                    if Task.isCancelled { throw CancellationError() }
                    if !accepted && process.terminationStatus != 0 {
                        let detail = Self.userFacingAuthOrLaunchError(stderrText)
                        throw AntigravityConversation.Failure.beforeStart(detail)
                    }
                    continuation.finish()
                } catch {
                    if process.isRunning { process.terminate() }
                    continuation.finish(throwing: error is CancellationError ? error
                        : (error as? AntigravityConversation.Failure)
                        ?? AntigravityConversation.Failure.beforeStart("Antigravity(agy)를 시작하지 못했어요. 설치와 로그인 상태를 확인해 주세요."))
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                ChildProcess.stop(process)
            }
        }
    }

    package static func userFacingAuthOrLaunchError(_ stderr: String) -> String {
        let lower = stderr.lowercased()
        if lower.contains("sign in") || lower.contains("authentication required") || lower.contains("not authenticated") || lower.contains("login") {
            return "Antigravity(agy) 로그인이 필요해요. 터미널에서 agy를 실행해 Google 로그인해 주세요."
        }
        return "Antigravity(agy)를 시작하지 못했어요. 설치와 로그인 상태를 확인해 주세요."
    }
}

package struct AntigravityStreamParser {
    private(set) var conversationID: String?
    private(set) var contextTokens: Int?
    private(set) var finished = false
    private var started = false
    private var streamed = ""
    private var finalResponse: String?
    private var errorMessage: String?

    package init() {}

    package mutating func receive(_ line: String) throws -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = object["event"] as? String else { return nil }

        if let id = object["conversation_id"] as? String, !id.isEmpty {
            conversationID = id
        }

        switch event {
        case "init":
            started = true
            return nil
        case "step_update":
            started = true
            guard let update = object["step_update"] as? [String: Any] else { return nil }
            if let id = update["conversation_id"] as? String, !id.isEmpty { conversationID = id }
            recordUsage(update["usage"] as? [String: Any])
            if (update["step_type"] as? String) == "agent_response",
               let delta = update["text_delta"] as? String, !delta.isEmpty {
                streamed += delta
                return streamed
            }
            return nil
        case "result":
            finished = true
            guard let result = object["result"] as? [String: Any] else { return nil }
            if let id = result["conversation_id"] as? String, !id.isEmpty { conversationID = id }
            recordUsage(result["usage"] as? [String: Any])
            let status = (result["status"] as? String ?? "").uppercased()
            if status == "SUCCESS" {
                let text = (result["response"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { finalResponse = text }
            } else {
                let rawError = (result["error"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                errorMessage = rawError.isEmpty ? "Antigravity 응답 실패 (\(status))" : rawError
            }
            return nil
        default:
            return nil
        }
    }

    private mutating func recordUsage(_ usage: [String: Any]?) {
        guard let usage else { return }
        if let total = usage["total_tokens"] as? Int, total > 0 {
            contextTokens = total
        } else if let input = usage["input_tokens"] as? Int, input > 0 {
            contextTokens = input + (usage["output_tokens"] as? Int ?? 0)
        }
    }

    package func answer() throws -> String {
        if let errorMessage {
            let formatted = AntigravityConversation.isAuthError(errorMessage)
                ? AntigravityConversation.userFacingAuthOrLaunchError(errorMessage)
                : errorMessage
            if !started || AntigravityConversation.isAuthError(errorMessage) {
                throw AntigravityConversation.Failure.beforeStart(formatted)
            }
            throw AntigravityConversation.Failure.failed(formatted)
        }
        let text = (finalResponse ?? streamed).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw started
                ? AntigravityConversation.Failure.failed("Antigravity가 빈 응답을 돌려줬어요.")
                : AntigravityConversation.Failure.beforeStart("Antigravity(agy)가 시작하지 못했어요. 로그인 상태를 확인해 주세요.")
        }
        return text
    }
}

private extension AntigravityConversation {
    static func isAuthError(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("sign in") || lower.contains("authentication required") || lower.contains("not authenticated")
    }
}

private final class AntigravityAcceptedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var accepted = false
    var value: Bool { lock.withLock { accepted } }
    func set() { lock.withLock { accepted = true } }
}
