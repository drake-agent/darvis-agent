import Foundation
import Darwin
import DarvisCore

public enum CodexEvent: Sendable {
    case started(thread: String, turn: String)
    case text(String)
    case completed(String)
    case failed(String)
    case interrupted
    case needsInput(CodexInputRequest)
    case inputResolved(UUID)
    case needsApproval(CodexApprovalRequest)
    case approvalResolved(UUID)
    case automaticApproval(CodexApprovalRequest, String)
    case activity(String)
    case step(AgentStep)
    case stepFinished(String, failed: Bool)
    case plan([AgentPlanItem])
    case narration(String)
}

public enum CodexRecordedTurn: Sendable {
    case completed(String)
    case interrupted
    case failed(String)
    case unresolved(String)
}

public actor CodexSession {
    private let trace: UUID?
    private let executable: URL
    private let project: URL
    private let prompt: String
    private let existingThread: String?
    private let requireIdle: Bool
    private let conversationOnly: Bool
    private let mode: AgentMode
    private let modeInstruction: String?
    private let images: [String]
    private let onEvent: @Sendable (CodexEvent) async -> Void
    private let inactivityTimeout: Int
    private let interruptGrace: Int
    private let log: ProcessLog
    private var pid: pid_t?
    private var remoteTarget: RemoteAgentConfig.Target?
    private var remoteCwd: String?
    private var worker: WorkerTag?
    private var input: FileHandle?
    private var buffer = Data()
    private var nextID = 0
    private struct PendingCall {
        let method: String
        let continuation: CheckedContinuation<[String: Any], Error>
    }
    private var pending: [Int: PendingCall] = [:]
    private var threadID: String?
    private var turnID: String?
    private var turnRequested = false
    public private(set) var reportedModel: String?
    public private(set) var usageLimitResetAt: Date?
    private var latestLimits: UsageReading?
    public var startUnconfirmed: Bool { turnRequested && turnID == nil }
    private var output = ""
    private var narrationItem: (id: String, text: String)?
    private var lastNarration: String?
    private var completedMessages: [(id: String, phase: String?, text: String)] = []
    private var finished = false
    private var cancellationRequested = false
    private var interruptSent = false
    private var deadline: Task<Void, Never>?
    private var receivedLines: UInt64 = 0
    private var dispatches: UInt64 = 0
    private var deadlineToken = 0
    private let clock: SessionClock
    private var reader: Task<Void, Never>?
    private var errorReader: Task<Void, Never>?
    private struct PendingApproval {
        let wireID: InputWireID
        let itemID: String
        let request: CodexApprovalRequest
        let method: String
        let params: [String: Any]
    }
    private enum PendingInteraction {
        case input(wireID: InputWireID, request: CodexInputRequest)
        case approval(PendingApproval)
    }
    private var pendingInteraction: PendingInteraction?
    private var inputCount = 0
    private var inspecting = false
    private var cleanup: Task<Bool, Never>?
    private var fileItems: [String: [String: Any]] = [:]
    private var inactivityExpired = false
    private var resumesAfterDecline = false
    private var resumedAfterDecline = false

    private var approvalWindow: TimeInterval = 600
    public func setApprovalWindow(_ window: Duration) {
        let (seconds, attoseconds) = window.components
        approvalWindow = Double(seconds) + Double(attoseconds) / 1e18
    }

    public init(executable: URL, project: URL, prompt: String, existingThread: String? = nil, requireIdle: Bool = false,
                inactivityTimeout: Int = 600, interruptGrace: Int = 10, conversationOnly: Bool = false, mode: AgentMode = .build, images: [String] = [], logDirectory: URL = DarvisProfile.supportDirectory,
                trace: UUID? = nil, modeInstruction: String? = nil, clock: SessionClock = .live,
                onEvent: @escaping @Sendable (CodexEvent) async -> Void) {
        self.trace = trace
        self.clock = clock
        self.executable = executable; self.project = project; self.prompt = prompt
        self.existingThread = existingThread; self.requireIdle = requireIdle; self.onEvent = onEvent
        self.conversationOnly = conversationOnly
        self.mode = mode
        self.modeInstruction = modeInstruction
        self.images = images
        self.inactivityTimeout = inactivityTimeout; self.interruptGrace = interruptGrace
        self.log = ProcessLog(directory: logDirectory, name: "codex")
    }

    private func narrate(_ text: String, complete: Bool) async {
        guard let sentence = AgentNarration.last(text, complete: complete), sentence != lastNarration else { return }
        lastNarration = sentence
        await onEvent(.narration(sentence))
    }

    public func start() async {
        guard !finished, !cancellationRequested else { return }
        guard !SecretText.refusesCodingSend(prompt, paths: images) else { await fail(SecretText.codingRefusal); return }
        if let trace {
            let launch = CodexLaunch(cwd: project.path, mode: mode, conversation: conversationOnly, thread: existingThread,
                                     requireIdle: requireIdle, images: images, prompt: prompt, instruction: .init(modeInstruction),
                                     instructionDigest: TraceRecorder.contentDigest(conversationOnly ? Self.conversationInstructions : developerInstructions))
            TraceRecorder.shared.record(.init(trace: trace, kind: .launch, source: "codex", project: project.path, name: mode.rawValue,
                                              text: launch.traceText))
        }
        do {
            try await connect(timeout: inactivityTimeout)
            if requireIdle, let existingThread { _ = try await inspectStoredSession(existingThread) }
            var parameters: [String: Any] = ["cwd": remoteCwd ?? project.path, "approvalPolicy": "on-request"]
            if conversationOnly { parameters["sandbox"] = "read-only" } else { parameters["permissions"] = CodexReadGuard.profile }
            if conversationOnly || mode.isReadOnly {
                let response = try await call("config/read", params: [:])
                guard let config = response["config"] as? [String: Any] else { throw DarvisError.invalidRequest }
                let servers = config["mcp_servers"] as? [String: Any] ?? [:]
                parameters["config"] = ["mcp_servers": servers.mapValues { _ in ["enabled": false] }]
                parameters["approvalPolicy"] = "never"
            }
            if conversationOnly {
                parameters["environments"] = [Any]()
                parameters["runtimeWorkspaceRoots"] = [Any]()
                parameters["selectedCapabilityRoots"] = [Any]()
                parameters["baseInstructions"] = Self.conversationInstructions
            }
            if !conversationOnly {
                parameters["developerInstructions"] = developerInstructions
            }
            let method: String
            if let existingThread { parameters["threadId"] = existingThread; method = "thread/resume" }
            else { method = "thread/start" }
            let threadResult = try await call(method, params: parameters)
            guard !cancellationRequested, let thread = threadResult["thread"] as? [String: Any], let id = thread["id"] as? String else {
                throw DarvisError.transport("Codex 작업 접수 확인 실패")
            }
            guard conversationOnly || CodexReadGuard.confirmed(threadResult) else {
                throw DarvisError.transport("Codex 읽기 제한 적용 실패")
            }
            threadID = id
            reportedModel = threadResult["model"] as? String
            if conversationOnly {
                guard (threadResult["runtimeWorkspaceRoots"] as? [Any])?.isEmpty == true else { throw DarvisError.invalidRequest }
                let status = try await call("mcpServerStatus/list", params: ["threadId": id])
                guard let servers = status["data"] as? [[String: Any]], status["nextCursor"] == nil || status["nextCursor"] is NSNull,
                      servers.allSatisfy({ ($0["tools"] as? [String: Any] ?? [:]).isEmpty && ($0["resources"] as? [Any] ?? []).isEmpty }) else { throw DarvisError.invalidRequest }
            }
            let imagePaths: [String]
            if let remote = remoteTarget, !images.isEmpty {
                let staged = await RemoteAgentTransport.stageFiles(images, host: remote.host)
                imagePaths = images.map { staged[$0] ?? $0 }
            } else {
                imagePaths = images
            }
            let turnParams: [String: Any] = ["threadId": id, "input": [["type": "text", "text": prompt]] + imagePaths.map { ["type": "localImage", "path": $0] }]
            turnRequested = true
            let turnResult = try await call("turn/start", params: turnParams)
            guard let turn = turnResult["turn"] as? [String: Any], let turnID = turn["id"] as? String else {
                throw DarvisError.transport("Codex 실행 시작 확인 실패")
            }
            self.turnID = turnID
            if cancellationRequested { await cancel(); return }
        } catch { await fail(withLastLog(error.localizedDescription)) }
    }

    private static let conversationInstructions = "You are Codex, answering through Darvis. Reply concisely in the user's language. Use web search for current facts. File access, shell commands and computer actions are unavailable. Do not claim to have performed them."
    private var developerInstructions: String {
        AgentNarration.instruction + "\n\n" + AgentOutcome.instruction + ((modeInstruction ?? mode.instruction(for: .codex)).map { "\n\n" + $0 } ?? "")
    }

    private func connect(timeout: Int) async throws {
            let remote = RemoteAgentConfig.target(for: executable, expected: .codex)
            self.remoteTarget = remote
            let spawned: ProcessGroup.Spawned
            if let remote {
                let resolvedCwd = await RemoteAgentTransport.resolveCwd(project.path, target: remote)
                self.remoteCwd = resolvedCwd
                let remoteArgs = conversationOnly ? CodexConversationServer.arguments
                    : ["app-server", "--stdio", "--enable", "default_mode_request_user_input"]
                      + CodexReadGuard.arguments(project: URL(fileURLWithPath: resolvedCwd))
                guard let launch = RemoteAgentTransport.launch(target: remote, mode: "coding", arguments: remoteArgs, cwd: resolvedCwd) else {
                    throw DarvisError.transport("Codex 원격 실행 준비 실패")
                }
                spawned = try ProcessGroup.spawn(executable: launch.executable, arguments: launch.arguments,
                                                 environment: launch.environment, directory: project, failure: "Codex 실행 시작 실패")
            } else {
                self.remoteCwd = nil
                spawned = try ProcessGroup.spawn(executable: AgentExecutables.direct(executable),
                                                 arguments: conversationOnly ? CodexConversationServer.arguments
                                                    : ["app-server", "--stdio", "--enable", "default_mode_request_user_input"] + CodexReadGuard.arguments(project: project),
                                                 environment: ProcessInfo.processInfo.environment, directory: project, failure: "Codex 실행 시작 실패")
            }
            pid = spawned.pid
            worker?.spawned(spawned.pid)
            input = FileHandle(fileDescriptor: spawned.stdin, closeOnDealloc: true)
            let readHandle = FileHandle(fileDescriptor: spawned.stdout, closeOnDealloc: true)
            let errorHandle = FileHandle(fileDescriptor: spawned.stderr, closeOnDealloc: true)
            let trace = self.trace
            reader = Task.detached { [weak self] in
                while true {
                    let chunk = await readHandle.availableDataOffPool()
                    if chunk.isEmpty { break }
                    await self?.receive(chunk)
                }
                if let trace {
                    let ours = await self?.isFinished ?? true
                    TraceRecorder.shared.record(.init(trace: trace, kind: .wireIn, source: "codex", name: ours ? "self" : "peer", text: "[eof]"))
                }
                await self?.streamEnded()
            }
            let log = self.log
            errorReader = Task.detached {
                await log.captureOffPool(from: errorHandle)
            }
            armDeadline(seconds: timeout)
            _ = try await call("initialize", params: ["clientInfo": ["name": "darvis", "title": "Darvis", "version": "0.1.0"],
                                                     "capabilities": ["experimentalApi": true]])
            try send(CodexRPC.initialized)
    }

    public func storedSessions(threadID: String? = nil) async throws -> [AgentSession] {
        guard pid == nil, !finished else { throw DarvisError.invalidRequest }
        inspecting = true
        do {
            try await connect(timeout: 15)
            let result: [AgentSession]
            if let threadID { result = [try await inspectStoredSession(threadID)] }
            else {
                var sessions: [AgentSession] = []
                var cursor: String?
                var seen = Set<String>()
                for _ in 0..<5 {
                    var parameters: [String: Any] = ["limit": 20, "sortKey": "updated_at", "sortDirection": "desc", "archived": false]
                    if let cursor { parameters["cursor"] = cursor }
                    let page = try await call("thread/list", params: parameters)
                    guard let rows = page["data"] as? [[String: Any]] else { throw DarvisError.invalidRequest }
                    sessions += rows.compactMap(Self.sessionMetadata)
                    guard let next = page["nextCursor"] as? String, !next.isEmpty else { break }
                    guard seen.insert(next).inserted else { throw DarvisError.invalidRequest }
                    cursor = next
                }
                result = sessions
            }
            await finish(.interrupted)
            guard await cleanup?.value != false else { throw DarvisError.transport("대화 목록 연결 종료 확인 실패") }
            return result
        } catch { await finish(.interrupted); throw DarvisError.transport(withLastLog(error.localizedDescription)) }
    }

    private static func sessionMetadata(_ row: [String: Any]) -> AgentSession? {
        guard let id = row["id"] as? String, UUID(uuidString: id) != nil,
              let cwd = row["cwd"] as? String, cwd.hasPrefix("/"), cwd.utf8.count <= 4096 else { return nil }
        let name = (row["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let title = String((name ?? row["preview"] as? String ?? "Codex 대화").prefix(160))
        let status = (row["status"] as? [String: Any])?["type"] as? String
        return AgentSession(kind: .codex, threadID: id, title: title, directory: cwd,
                            updatedAt: Date(timeIntervalSince1970: (row["updatedAt"] as? Double) ?? 0),
                            unavailableReason: status == "active" ? "답변이 끝난 뒤 다시 불러와 주세요." : nil)
    }

    private func inspectStoredSession(_ id: String) async throws -> AgentSession {
        guard UUID(uuidString: id) != nil else { throw DarvisError.invalidRequest }
        let reply = try await call("thread/read", params: ["threadId": id, "includeTurns": false])
        guard let row = reply["thread"] as? [String: Any], row["id"] as? String == id,
              var session = Self.sessionMetadata(row) else { throw DarvisError.invalidRequest }
        let turnsReply = try await call("thread/turns/list", params: ["threadId": id, "limit": 1, "sortDirection": "desc"])
        guard let turns = turnsReply["data"] as? [[String: Any]], let turn = turns.first,
              let status = turn["status"] as? String else { throw DarvisError.unsupported("대화 종료 상태 확인 실패") }
        if !["completed", "interrupted", "failed"].contains(status) {
            session.unavailableReason = "진행 중이거나 종료를 확인하지 못했어요. 답변이 끝난 뒤 다시 선택해 주세요."
        }
        if let reason = session.unavailableReason { throw DarvisError.unsupported(reason) }
        guard FileManager.default.fileExists(atPath: session.directory) else { throw DarvisError.unsupported("대화 작업 폴더 없음") } // pattern-ok:
        return session
    }

    public func readRecordedTurn(thread: String, turn: String) async throws -> CodexRecordedTurn {
        guard pid == nil, !finished, !thread.isEmpty, !turn.isEmpty else { throw DarvisError.invalidRequest }
        inspecting = true
        do {
            try await connect(timeout: 10)
            let metadata = try await call("thread/read", params: ["threadId": thread, "includeTurns": false])
            guard let saved = metadata["thread"] as? [String: Any], saved["id"] as? String == thread,
                  let cwd = saved["cwd"] as? String,
                  URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardizedFileURL == project.resolvingSymlinksInPath().standardizedFileURL else {
                throw DarvisError.invalidRequest
            }
            var cursor: String?
            var seen = Set<String>()
            var outcome = CodexRecordedTurn.unresolved("조회한 기록에서 이 실행을 찾지 못했어요. 자동 재실행하지 않았습니다.")
            for _ in 0..<5 {
                var params: [String: Any] = ["threadId": thread, "limit": 20, "sortDirection": "desc", "itemsView": "full"]
                if let cursor { params["cursor"] = cursor }
                let page = try await call("thread/turns/list", params: params)
                guard let turns = page["data"] as? [[String: Any]] else { throw DarvisError.invalidRequest }
                if let exact = turns.first(where: { $0["id"] as? String == turn }) {
                    outcome = try Self.recordedOutcome(exact)
                    break
                }
                if page["nextCursor"] == nil || page["nextCursor"] is NSNull { break }
                guard let next = page["nextCursor"] as? String, !next.isEmpty, seen.insert(next).inserted else { throw DarvisError.invalidRequest }
                cursor = next
            }
            guard !finished else { throw DarvisError.transport("기록 읽기 연결 끊김") }
            await finish(.interrupted)
            guard await cleanup?.value != false else { throw DarvisError.transport("기록 읽기 종료 확인 실패") }
            return outcome
        } catch {
            await finish(.interrupted)
            throw error
        }
    }

    private static func recordedOutcome(_ turn: [String: Any]) throws -> CodexRecordedTurn {
        guard turn["itemsView"] == nil || turn["itemsView"] as? String == "full",
              let items = turn["items"] as? [[String: Any]], let status = turn["status"] as? String else { throw DarvisError.invalidRequest }
        switch status {
        case "completed":
            let messages = items.filter { $0["type"] as? String == "agentMessage" && ($0["delivery"] == nil || $0["delivery"] is NSNull) }
            let final = messages.filter { $0["phase"] as? String == "final_answer" }
            let selected = final.isEmpty ? messages.filter { $0["phase"] == nil || $0["phase"] is NSNull } : final
            let texts = try selected.map { item -> String in
                guard let text = item["text"] as? String else { throw DarvisError.invalidRequest }
                return text
            }
            let text = texts.joined(separator: "\n\n")
            guard text.utf8.count <= 1_000_000 else { throw DarvisError.invalidRequest }
            return .completed(text)
        case "interrupted": return .interrupted
        case "failed":
            let message = (turn["error"] as? [String: Any])?["message"] as? String ?? "Codex에 실패로 기록돼 있어요."
            guard message.utf8.count <= 16_000 else { throw DarvisError.invalidRequest }
            return .failed(message)
        case "inProgress": return .unresolved("종료 기록이 아직 없어요. 실제 실행 중인지는 확인할 수 없어 자동 재실행하지 않았습니다.")
        default: throw DarvisError.invalidRequest
        }
    }

    package func setWorker(_ tag: WorkerTag?) { worker = tag }

    public func cancel() async {
        cancellationRequested = true
        guard !finished else { return }
        if let threadID, let turnID {
            guard !interruptSent else { return }
            interruptSent = true
            clock.after("cancel-fallback", seconds: 3.5) { [weak self] in await self?.cancelFallback() }
            if let trace { TraceRecorder.shared.record(.init(trace: trace, kind: .cancel, source: "codex", name: "session")) }
            do { _ = try await call("turn/interrupt", params: ["threadId": threadID, "turnId": turnID]) }
            catch { await fail("멈추기 응답 없음 · Codex 실행 상태 확인"); return }
        } else {
            await fail("작업 시작 중 취소됨 · 실행 여부 확인")
        }
    }

    public func steer(_ text: String, gate: AppLaunchGate) async throws {
        guard !conversationOnly, !finished, !cancellationRequested, pendingInteraction == nil, let threadID, let turnID else {
            throw DarvisError.unsupported("한마디 보내기 실패 · Codex 멈춤 또는 확인 기다리는 중")
        }
        guard !SecretText.refusesCodingSend(text) else { throw DarvisError.unsupported(SecretText.codingRefusal) }
        nextID += 1
        let id = nextID
        let params: [String: Any] = ["threadId": threadID, "expectedTurnId": turnID, "input": [["type": "text", "text": text]]]
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
            pending[id] = PendingCall(method: "turn/steer", continuation: continuation)
            var sendError: Error?
            let sent = gate.dispatch {
                do { try send(CodexRPC.request(id: id, method: "turn/steer", params: params)) }
                catch { sendError = error }
            }
            guard sent, sendError == nil else {
                pending.removeValue(forKey: id)?.continuation.resume(throwing: sendError ?? DarvisError.unsupported("멈추기로 취소됨"))
                return
            }
            clock.after("call \(id)", seconds: 20) { [weak self] in await self?.timeout(id) }
        }
    }

    public func answer(_ submission: CodexInputSubmission, gate: AppLaunchGate) async throws {
        guard !finished, !cancellationRequested else { throw DarvisError.staleGeneration }
        guard case .input(let wireID, let request) = pendingInteraction, request.id == submission.inputID else {
            throw DarvisError.approvalLapsed
        }
        try request.validate(answers: submission.answers)
        let answers = submission.answers.mapValues { ["answers": [$0]] }
        var sendError: Error?
        let sent = gate.dispatch {
            do { try send(["id": wireID.json, "result": ["answers": answers]]) }
            catch { sendError = error }
        }
        guard sent else { throw DarvisError.staleGeneration }
        pendingInteraction = nil
        if let sendError {
            await fail("답변 전달 확인 실패 · 자동으로 다시 안 보냄")
            throw sendError
        }
        armDeadline(seconds: inactivityTimeout)
    }

    public func decideApproval(_ submission: CodexApprovalSubmission, gate: AppLaunchGate) async throws {
        guard !finished, !cancellationRequested else { throw DarvisError.staleGeneration }
        guard case .approval(let pending) = pendingInteraction, pending.request.id == submission.approvalID else {
            throw DarvisError.approvalLapsed
        }
        try refuseExpired(pending.request)
        if submission.decision != .decline {
            var fresh = try CodexApprovalParser.parse(method: pending.method, params: pending.params,
                                                     project: project, fileItem: fileItems[pending.itemID])
            fresh.id = pending.request.id
            fresh.expiresAt = pending.request.expiresAt
            guard fresh == pending.request else { throw DarvisError.unsupported("확인 중인 실행 경로 바뀜 · 새 작업에서 확인") }
        }
        let decision = CodexApprovalParser.wireDecision(submission.decision, method: pending.method, params: pending.params)
        defer { dispatches += 1 }
        if let delay = TimingFaults.shared.delay("codex.dispatch", ordinal: dispatches) { try? await Task.sleep(for: delay) }
        if let hold = TimingFaults.shared.hold("codex.dispatch.ready") { await hold(submission.approvalID) }
        try refuseExpired(pending.request)
        var sendError: Error?
        let sent = gate.dispatch {
            if let trace {
                TraceRecorder.shared.record(.init(trace: trace, kind: .approvalDispatch, source: "codex", approval: submission.approvalID,
                                                  request: submission.requestID, text: submission.decision.rawValue))
            }
            do { try send(["id": pending.wireID.json, "result": ["decision": decision]]) }
            catch { sendError = error }
        }
        guard sent else { throw DarvisError.staleGeneration }
        pendingInteraction = nil
        fileItems.removeValue(forKey: pending.itemID)
        if let sendError {
            await fail("결정 전달 확인 실패 · 자동으로 다시 안 보냄")
            throw sendError
        }
        if submission.decision == .decline, decision == "cancel", mode == .build, !conversationOnly, !resumedAfterDecline {
            resumesAfterDecline = true
        }
        armDeadline(seconds: inactivityTimeout)
    }

    private func continueAfterDecline() async {
        guard let threadID else { await finish(.interrupted); return }
        resumesAfterDecline = false
        resumedAfterDecline = true
        turnID = nil
        interruptSent = false
        completedMessages = []
        output = ""
        narrationItem = nil
        fileItems.removeAll()
        await onEvent(.activity("거절한 단계 빼고 이어 가는 중"))
        Task { [weak self] in await self?.startDeclineTurn(threadID) }
    }

    private func startDeclineTurn(_ thread: String) async {
        guard !finished else { return }
        guard !cancellationRequested else { await finish(.interrupted); return }
        do {
            turnRequested = true
            let result = try await call("turn/start", params: ["threadId": thread, "input": [["type": "text", "text": AgentOutcome.declineNote]]])
            guard let turn = result["turn"] as? [String: Any], turn["id"] is String else {
                throw DarvisError.transport("Codex 실행 시작 확인 실패")
            }
            if cancellationRequested { await cancel() }
        } catch { await fail(withLastLog(error.localizedDescription)) }
    }

    private var isFinished: Bool { finished }

    private func timerFired(_ name: String) {
        if let trace { TraceRecorder.shared.record(.init(trace: trace, kind: .timerFired, source: "codex", name: name)) }
    }

    private func refuseExpired(_ request: CodexApprovalRequest) throws {
        guard request.expiresAt.addingTimeInterval(ApprovalDecide.claimGrace) <= clock.now() else { return }
        timerFired("approval-expiry")
        throw DarvisError.unsupported(ApprovalDecide.pastWaitRefusal)
    }

    private func cancelFallback() async {
        guard !finished else { return }
        timerFired("cancel-fallback")
        await fail("멈추기 보냄 · 실행 종료 확인 실패")
    }

    private func armDeadline(seconds: Int) {
        deadline?.cancel()
        deadlineToken += 1
        let token = deadlineToken
        deadline = clock.after("inactivity", seconds: Double(seconds)) { [weak self] in await self?.deadlineExpired(token) }
    }

    private func deadlineExpired(_ token: Int) async {
        guard !finished, token == deadlineToken else { return }
        timerFired("inactivity")
        if inspecting {
            await fail("Codex 대화 읽기 시간 지남 · 다시 불러오기")
            return
        }
        if pendingInteraction != nil {
            await fail("Codex 응답·답 시간 지남 · 작업 상태 확인"); return
        }
        inactivityExpired = true
        if let threadID, let turnID {
            nextID += 1
            do { try send(CodexRPC.interrupt(id: nextID, thread: threadID, turn: turnID)) }
            catch { }
            guard !finished else { return }
            deadlineToken += 1
            let token = deadlineToken
            deadline = clock.after("interrupt-grace", seconds: Double(interruptGrace)) { [weak self] in await self?.graceExpired(token) }
        } else { await finishInactivity() }
    }
    private func graceExpired(_ token: Int) async {
        guard !finished, token == deadlineToken else { return }
        timerFired("interrupt-grace")
        await finishInactivity()
    }
    private var inactivityMessage: String { "Codex가 \(max(1, inactivityTimeout / 60))분 동안 응답이 없어 중단했어요. 진행 상황을 확인해 주세요." }
    private func finishInactivity() async { await fail(withLastLog(inactivityMessage)) }

    private func call(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard !finished else { throw DarvisError.transport("Codex 끊김") }
        if inspecting {
            armDeadline(seconds: 20)
            log.append("history request: \(method)")
        }
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = PendingCall(method: method, continuation: continuation)
            do { try send(CodexRPC.request(id: id, method: method, params: params)) }
            catch { pending.removeValue(forKey: id)?.continuation.resume(throwing: error) }
            clock.after("call \(id)", seconds: 20) { [weak self] in await self?.timeout(id) }
        }
    }

    private func timeout(_ id: Int) {
        guard let call = pending.removeValue(forKey: id) else { return }
        timerFired("call \(id)")
        if inspecting { log.append("history timeout: \(call.method)") }
        call.continuation.resume(throwing: DarvisError.transport("Codex 접수 확인 시간 지남"))
    }

    private func send(_ value: [String: Any]) throws {
        guard let input else { throw DarvisError.transport("Codex 입력 연결 없음") }
        try CodexRPC.write(value, to: input, trace: trace, source: "codex")
    }

    private func receive(_ data: Data) async {
        guard !finished else { return }
        buffer.append(data)
        guard buffer.count <= 2_000_000 else { await fail(withLastLog("Codex 응답 크기 초과")); return }
        while let line = CodexRPC.nextLine(&buffer) {
            guard !line.isEmpty else { continue }
            defer { receivedLines += 1 }
            if let delay = TimingFaults.shared.delay("codex.receive", ordinal: receivedLines) {
                try? await Task.sleep(for: delay)
                guard !finished else { return }
            }
            if let trace { TraceRecorder.shared.record(.init(trace: trace, kind: .wireIn, source: "codex", text: String(decoding: line, as: UTF8.self))) }
            guard let value = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                log.append(String(decoding: line, as: UTF8.self)); continue
            }
            await handle(value)
        }
    }

    private func handle(_ value: [String: Any]) async {
        let messageThread = (value["params"] as? [String: Any])?["threadId"] as? String
        if !inspecting && (threadID == nil || messageThread == threadID || (value["method"] == nil && value["id"] != nil)) {
            if pendingInteraction == nil && !inactivityExpired { armDeadline(seconds: inactivityTimeout) }
        }
        if let id = CodexRPC.replyID(value), let call = pending.removeValue(forKey: id) {
            if inspecting { log.append("history response: \(call.method)") }
            if let error = value["error"] as? [String: Any] {
                call.continuation.resume(throwing: DarvisError.transport(error["message"] as? String ?? "Codex 실행 거절"))
            } else {
                let result = value["result"] as? [String: Any] ?? [:]
                if call.method == "turn/start", let turn = result["turn"] as? [String: Any],
                   let turnID = turn["id"] as? String, let threadID {
                    self.turnID = turnID
                    await onEvent(.started(thread: threadID, turn: turnID))
                }
                call.continuation.resume(returning: result)
            }
            return
        }
        guard let method = value["method"] as? String else { return }
        if inspecting {
            if let id = value["id"] {
                try? send(["id": id, "error": ["code": -32601, "message": "History inspection does not accept server requests."]])
                await fail("기록 읽는 중 실행 확인 도착 · 연결 닫힘")
            }
            return
        }
        let params = value["params"] as? [String: Any] ?? [:]
        if let requestID = value["id"] {
            if conversationOnly {
                try? send(["id": requestID, "error": ["code": -32601, "message": "Darvis agent conversations allow web search only."]])
                await fail("대화 중 지원 안 되는 실행 · 파일 작업은 프로젝트 고른 뒤 맡기기")
                return
            }
            if method == "item/commandExecution/requestApproval" || method == "item/fileChange/requestApproval" {
                if mode.isReadOnly {
                    try? send(["id": requestID, "result": ["decision": CodexApprovalParser.wireDecision(.decline, method: method, params: params)]])
                    await onEvent(.activity("계획/리뷰 모드라 거절했어요"))
                    return
                }
                do {
                    let bytes = try JSONSerialization.data(withJSONObject: value)
                    guard bytes.count <= 400_000, !cancellationRequested, pendingInteraction == nil,
                          let threadID, let turnID, params["threadId"] as? String == threadID, params["turnId"] as? String == turnID,
                          let itemID = params["itemId"] as? String, !itemID.isEmpty, itemID.utf8.count <= 1024 else { throw DarvisError.invalidRequest }
                    let wireID = try JSONDecoder().decode(InputWireID.self, from: JSONSerialization.data(withJSONObject: requestID, options: .fragmentsAllowed))
                    switch try CodexApprovalParser.outcome(method: method, params: params, project: project, fileItem: fileItems[itemID]) {
                    case .request(var approval):
                        approval.expiresAt = Date().addingTimeInterval(approvalWindow) // pattern-ok:
                        pendingInteraction = .approval(PendingApproval(wireID: wireID, itemID: itemID, request: approval, method: method, params: params))
                        armDeadline(seconds: ApprovalDecide.sessionWait(expiresAt: approval.expiresAt, now: Date()))
                        await onEvent(.needsApproval(approval))
                    case .declined(let reason):
                        guard CodexApprovalParser.canDecline(params) else { throw DarvisError.invalidRequest }
                        try send(["id": requestID, "result": ["decision": CodexApprovalParser.wireDecision(.decline, method: method, params: params)]])
                        let approval = CodexApprovalRequest(kind: method.contains("fileChange") ? .fileChange : .command,
                            command: method.contains("fileChange") ? nil : "지원하지 않는 요청", cwd: method.contains("fileChange") ? nil : project.path,
                            reason: reason)
                        await onEvent(.automaticApproval(approval, reason))
                        await onEvent(.activity("지원하지 않는 요청을 거절하고 계속해요"))
                    }
                } catch {
                    try? send(["id": requestID, "error": ["code": -32602, "message": "Unsupported, incomplete or stale approval request."]])
                    await fail(error.localizedDescription)
                }
                return
            }
            if method == "item/tool/requestUserInput" {
                do {
                    let bytes = try JSONSerialization.data(withJSONObject: value)
                    guard bytes.count <= 64_000, !cancellationRequested, pendingInteraction == nil, inputCount < 200 else { throw DarvisError.invalidRequest }
                    let wire = try JSONDecoder().decode(InputWireRequest.self, from: bytes)
                    guard let threadID, let turnID, wire.params.threadId == threadID, wire.params.turnId == turnID,
                          !wire.params.itemId.isEmpty else { throw DarvisError.invalidRequest }
                    guard wire.params.questions.allSatisfy({ $0.isSecret != true }) else {
                        throw DarvisError.unsupported("Codex가 비밀정보 입력을 요청했어요. Darvis에서는 수집하거나 전달하지 않습니다.") // copy:prompt
                    }
                    let input = CodexInputRequest(questions: wire.params.questions.map {
                        .init(id: $0.id, header: $0.header, question: $0.question, options: $0.options ?? [],
                              allowsFreeText: $0.isOther == true || ($0.options ?? []).isEmpty)
                    }, isBlocking: wire.params.isBlocking, expiresAt: .distantFuture)
                    try input.validate()
                    inputCount += 1
                    pendingInteraction = .input(wireID: wire.id, request: input)
                    deadline?.cancel(); deadline = nil
                    await onEvent(.needsInput(input))
                } catch {
                    if case DarvisError.unsupported = error {
                        try? send(["id": requestID, "error": ["code": -32602, "message": error.localizedDescription]])
                        return
                    }
                    try? send(["id": requestID, "error": ["code": -32602, "message": "Unsupported or stale user input request."]])
                    await fail(error.localizedDescription)
                }
                return
            }
            try? send(["id": requestID, "error": ["code": -32601, "message": "Darvis developer client does not grant tool approvals or interactive tool requests."]])
            let safeMethod = Self.activityText(method, limit: 80)
            await onEvent(.automaticApproval(.init(kind: .command, command: safeMethod, cwd: project.path), "지원하지 않는 요청(\(safeMethod))을 거절했어요"))
            return
        }
        if method == "account/rateLimits/updated" {
            if let reading = UsageParse.codex(params, now: Date()) {
                let fresh = Set(reading.windows.map(\.id))
                var merged = reading
                merged.windows += (latestLimits?.windows ?? []).filter { !fresh.contains($0.id) }
                latestLimits = merged
            }
            return
        }
        if let eventThread = params["threadId"] as? String, let threadID, eventThread != threadID { return }
        if let eventTurn = params["turnId"] as? String, let turnID, eventTurn != turnID { return }
        if method == "item/started", let item = params["item"] as? [String: Any] {
            if let step = ToolActivity.step(codexItem: item) { await onEvent(.step(step)) }
            switch item["type"] as? String {
            case "commandExecution":
                let raw = (item["command"] as? String) ?? (item["command"] as? [String])?.joined(separator: " ") ?? ""
                await onEvent(.activity("실행 중: " + Self.activityText(SecretText.scrubCommand(raw), limit: 80)))
            case "fileChange":
                await onEvent(.activity("파일 변경 준비 · \((item["changes"] as? [Any])?.count ?? 0)개"))
            case "webSearch": await onEvent(.activity("웹 검색 중"))
            case "mcpToolCall": await onEvent(.activity("도구 실행 중: " + Self.activityText(item["name"] as? String ?? "도구", limit: 80)))
            default: break
            }
        }
        if method == "turn/plan/updated", let plan = params["plan"] as? [[String: Any]] {
            if let step = (plan.first { $0["status"] as? String == "inProgress" } ?? plan.first)?["step"] as? String {
                await onEvent(.activity("계획: " + Self.activityText(step, limit: 80)))
            }
            if let items = AgentPlan.codexPlan(plan) { await onEvent(.plan(items)) }
        }
        if method == "item/started", let item = params["item"] as? [String: Any], item["type"] as? String == "fileChange" {
            do {
                guard params["threadId"] as? String == threadID, params["turnId"] as? String == turnID,
                      let id = item["id"] as? String, !id.isEmpty, id.utf8.count <= 1024,
                      try JSONSerialization.data(withJSONObject: item).count <= 1_000_000 else { throw DarvisError.invalidRequest }
                if case .approval(let pending) = pendingInteraction, pending.itemID == id {
                    guard let previous = fileItems[id], NSDictionary(dictionary: previous).isEqual(to: item) else {
                        throw DarvisError.unsupported("확인 중인 파일 변경 내용 바뀜 · 확인 닫힘")
                    }
                } else {
                    guard fileItems.count < 200 || fileItems[id] != nil else { throw DarvisError.invalidRequest }
                    fileItems[id] = item
                }
            } catch { await fail(error.localizedDescription) }
            return
        }
        if method == "item/completed", let item = params["item"] as? [String: Any], let id = item["id"] as? String,
           ToolActivity.step(codexItem: item) != nil {
            await onEvent(.stepFinished(id, failed: ToolActivity.codexItemFailed(item)))
        }
        if method == "item/completed", let item = params["item"] as? [String: Any], item["type"] as? String == "fileChange", let id = item["id"] as? String {
            if case .approval(let pending) = pendingInteraction, pending.itemID == id { await fail("확인 중인 파일 변경 끝남") }
            fileItems.removeValue(forKey: id)
            return
        }
        if method == "serverRequest/resolved", case .approval(let pending) = pendingInteraction,
           let data = try? JSONSerialization.data(withJSONObject: params),
           let resolved = try? JSONDecoder().decode(InputWireResolved.self, from: data),
           resolved.threadId == threadID, resolved.requestId == pending.wireID {
            pendingInteraction = nil
            fileItems.removeValue(forKey: pending.itemID)
            armDeadline(seconds: inactivityTimeout)
            await onEvent(.approvalResolved(pending.request.id))
            return
        }
        if method == "serverRequest/resolved", case .input(let wireID, let request) = pendingInteraction,
           let data = try? JSONSerialization.data(withJSONObject: params),
           let resolved = try? JSONDecoder().decode(InputWireResolved.self, from: data),
           resolved.threadId == threadID, resolved.requestId == wireID {
            pendingInteraction = nil
            armDeadline(seconds: inactivityTimeout)
            await onEvent(.inputResolved(request.id))
        } else if method == "item/agentMessage/delta", let delta = params["delta"] as? String {
            guard output.utf8.count + delta.utf8.count <= 1_000_000 else { await fail("답 크기 초과"); return }
            output += delta
            await onEvent(.text(delta))
            let itemID = params["itemId"] as? String ?? ""
            if narrationItem?.id != itemID { narrationItem = (itemID, "") }
            if narrationItem!.text.utf8.count < 64_000 { narrationItem!.text += delta }
            await narrate(narrationItem!.text, complete: false)
        } else if method == "item/completed", let item = params["item"] as? [String: Any],
                  item["type"] as? String == "agentMessage", let text = item["text"] as? String,
                  item["delivery"] == nil || item["delivery"] is NSNull {
            let itemID = item["id"] as? String ?? "legacy-\(completedMessages.count)"
            completedMessages.removeAll { $0.id == itemID }
            guard completedMessages.reduce(0, { $0 + $1.text.utf8.count }) + text.utf8.count <= 1_000_000 else { await fail("답 크기 초과"); return }
            completedMessages.append((itemID, item["phase"] as? String, text))
            narrationItem = nil
            await narrate(text, complete: true)
            if output.isEmpty { output = text; await onEvent(.text(output)) }
        } else if method == "turn/completed", let turn = params["turn"] as? [String: Any] {
            if let eventTurn = turn["id"] as? String, let turnID, eventTurn != turnID { return }
            let status = turn["status"] as? String ?? "unknown"
            if inactivityExpired { await finish(.failed(withLastLog(inactivityMessage))) }
            else if status == "interrupted", resumesAfterDecline, !cancellationRequested { await continueAfterDecline() }
            else if status == "interrupted" { await finish(.interrupted) }
            else if status == "completed" {
                let finals = completedMessages.filter { $0.phase == "final_answer" }
                let selected = finals.isEmpty ? completedMessages.filter { $0.phase == nil } : finals
                await finish(.completed(selected.isEmpty ? output : selected.map(\.text).joined(separator: "\n\n")))
            }
            else if let error = turn["error"] as? [String: Any],
                    error["codexErrorInfo"] as? String == "usageLimitExceeded" {
                usageLimitResetAt = UsageLimitStop.codexReset(latestLimits)
                await fail(UsageLimitStop.line(.codex, resetsAt: usageLimitResetAt))
            } else { await fail("Codex 작업 실패 · 상태: \(status)") }
        }
    }

    private func streamEnded() async {
        if !finished { await fail(withLastLog("Codex 끊김 · 결과 확인 실패")) }
    }

    private static func activityText(_ text: String, limit: Int) -> String {
        let first = String(text.split(separator: "\n").first ?? "")
        let scalars = first.unicodeScalars.filter { scalar in
            let value = scalar.value
            return !CharacterSet.controlCharacters.contains(scalar)
                && !(0x202A...0x202E).contains(value) && !(0x2066...0x2069).contains(value)
        }
        return scalars.prefix(limit).map(String.init).joined()
    }
    private func withLastLog(_ message: String) -> String {
        guard let last = log.lastLine() else { return message }
        return message + " (마지막 로그: \(last))"
    }

    private func fail(_ message: String) async {
        if inspecting { log.append(message) }
        await finish(.failed(message))
    }

    package func migrationProcessExited() async -> Bool {
        guard finished else { return false }
        if let cleanup { return await cleanup.value }
        return pid == nil
    }

    private func finish(_ event: CodexEvent) async {
        guard !finished else { _ = await cleanup?.value; return }
        finished = true
        pendingInteraction = nil
        fileItems.removeAll()
        deadline?.cancel()
        let waiting = Array(pending.values)
        pending.removeAll()
        try? input?.close()
        input = nil
        if let pid {
            self.pid = nil
            let worker = worker
            cleanup = Task.detached {
                let reaped = await ProcessGroup.stop(pid: pid, grace: 1)
                worker?.ended(pid, reaped: reaped)
                return reaped
            }
        }
        for call in waiting { call.continuation.resume(throwing: DarvisError.transport("Codex 끊김")) }
        if let cleanup {
            guard await cleanup.value else {
                await onEvent(.failed("Codex 실행기의 종료를 확인하지 못했어요. 실행 상태를 확인해 주세요."))
                return
            }
        }
        if !inspecting { await onEvent(event) }
    }
}

private enum InputWireID: Decodable, Equatable {
    case integer(Int), string(String)
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let integer = try? value.decode(Int.self) { self = .integer(integer) }
        else { self = .string(try value.decode(String.self)) }
    }
    var json: Any { switch self { case .integer(let value): return value; case .string(let value): return value } }
}

private struct InputWireRequest: Decodable {
    let id: InputWireID
    let params: InputWireParams
}
private struct InputWireParams: Decodable {
    let threadId: String
    let turnId: String
    let itemId: String
    let isBlocking: Bool
    let questions: [InputWireQuestion]
}
private struct InputWireQuestion: Decodable {
    let id: String
    let header: String
    let question: String
    let isOther: Bool?
    let isSecret: Bool?
    let options: [CodexInputOption]?
}
private struct InputWireResolved: Decodable {
    let threadId: String
    let requestId: InputWireID
}
