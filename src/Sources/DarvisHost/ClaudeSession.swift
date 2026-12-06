import Foundation
import Darwin
import DarvisCore

public enum ClaudeEvent: Sendable {
    case started(String), text(String), completed(String), failed(String), cancelled
    case needsApproval(CodexApprovalRequest), approvalResolved(UUID), activity(String), step(AgentStep), stepFinished(String, failed: Bool)
    case plan([AgentPlanItem]), narration(String)
    case steerSettled(UUID, failure: String?)
}

public actor ClaudeSession {
    private let trace: UUID?
    private let executable: URL
    private let project: URL
    private let prompt: String
    private let images: [PointingAttachment]
    private let sessionID: String
    private let resume: Bool
    private let forkFrom: String?
    private let conversationOnly: Bool
    private let mode: AgentMode
    private let modeInstruction: String?
    private var toolList: [String] { ClaudePermission.launchTools(conversationOnly: conversationOnly, readOnly: mode.isReadOnly) }
    private var permittedTools: Set<String> { Set(toolList) }
    private let timeout: Duration
    private let approvalWindow: Duration
    private let onEvent: @Sendable (ClaudeEvent) async -> Void
    private let log: ProcessLog
    private var pid: pid_t?
    private var groupStop: Task<Bool, Never>?
    private var leaderReaped: Bool?
    private var worker: WorkerTag?
    private static let unconfirmedExit = "Claude Code의 종료 결과를 확인하지 못했어요."
    private var reader: Task<Void, Never>?
    private var errorReader: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var deadlineGeneration = 0
    private var buffer = Data()
    package static let lineLimit = 16_000_000
    private var initialized = false
    private var streamEnded = false
    private var exitCode: Int32?
    private var result: String?
    private var failure: String?
    private var cancelling = false
    private var finished = false
    private var input: FileHandle?
    private let initializeID = UUID().uuidString
    private var controlReady = false
    private var recentControls: [String] = []
    private static let controlWindow = 256
    private var permission: (wireID: String, tool: String, data: Data, approval: CodexApprovalRequest)?
    private var promptSent = false
    private var rejected = false
    public private(set) var reportedModel: String?
    public private(set) var usageLimitResetAt: Date?
    private var limitRefusal: (resetsAt: Date?, seen: Bool) = (nil, false)
    private var assistantError: String?
    public var startUnconfirmed: Bool { promptSent && !initialized && !rejected }
    private var approvalDeadline: Task<Void, Never>?
    private var approvalExpiry: ContinuousClock.Instant?
    private var lapsedApproval: UUID?
    private var expiryEvent: Task<Void, Never>?
    private var pendingSteers: [String: UUID] = [:]
    private var heldResult: String?
    private var heldRelease: Task<Void, Never>?
    private var settled = false
    package var steerHold: Duration = .seconds(120)

    public init(executable: URL, project: URL, prompt: String, sessionID: String, resume: Bool, forkFrom: String? = nil,
                conversationOnly: Bool = false, mode: AgentMode = .build, images: [PointingAttachment] = [], timeout: Duration = .seconds(600),
                approvalWindow: Duration = .seconds(600), logDirectory: URL = DarvisProfile.supportDirectory,
                trace: UUID? = nil, modeInstruction: String? = nil, onEvent: @escaping @Sendable (ClaudeEvent) async -> Void) {
        self.trace = trace
        self.executable = executable; self.project = project; self.prompt = prompt
        self.sessionID = sessionID; self.resume = resume; self.forkFrom = forkFrom; self.timeout = timeout; self.approvalWindow = approvalWindow; self.onEvent = onEvent
        self.conversationOnly = conversationOnly
        self.mode = mode
        self.modeInstruction = modeInstruction
        self.images = images
        self.log = ProcessLog(directory: logDirectory, name: "claude")
    }

    public func start() async {
        guard !finished, !cancelling, pid == nil else { return }
        do {
            guard UUID(uuidString: sessionID) != nil, forkFrom.map({ UUID(uuidString: $0) != nil && $0 != sessionID }) ?? true, !prompt.isEmpty, prompt.utf8.count <= 24_000 else { throw DarvisError.invalidRequest }
            guard !SecretText.refusesCodingSend(prompt, paths: images.map(\.path)) else { await finish(.failed(SecretText.codingRefusal)); return }
            var arguments = ["--print", "--verbose", "--output-format", "stream-json", "--safe-mode", "--restricted",
                               "--tools", toolList.joined(separator: ","),
                               "--permission-mode", "manual", "--permission-prompts", "host",
                               "--input-format", "stream-json", "--permission-prompt-tool", "stdio", "--replay-user-messages",
                               "--settings", "{\"permissions\":{\"ask\":[\"Bash\",\"Edit\",\"Write\"]}}",
                               "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--no-chrome", "--disable-slash-commands",
                               ] + (forkFrom.map { ["--resume", $0, "--fork-session", "--session-id", sessionID] }
                                    ?? [resume ? "--resume" : "--session-id", sessionID])
            if !conversationOnly {
                arguments += ["--append-system-prompt", AgentNarration.instruction + "\n\n" + AgentOutcome.instruction + ((modeInstruction ?? mode.instruction(for: .claude)).map { "\n\n" + $0 } ?? "")]
            }
            if conversationOnly {
                arguments += ["--setting-sources", "", "--system-prompt", "You are Claude, answering through Darvis. Reply concisely in the user's language. Use web search for current facts. File access, shell commands and computer actions are unavailable. Do not claim to have performed them."]
            }
            let spawned: ProcessGroup.Spawned
            if let remote = RemoteAgentConfig.target(for: executable, expected: .claude),
               let launch = RemoteAgentTransport.launch(target: remote, mode: "coding", arguments: arguments, cwd: project.path) {
                spawned = try ProcessGroup.spawn(executable: launch.executable, arguments: launch.arguments,
                                                 environment: launch.environment, directory: project, failure: "Claude Code 실행 실패")
            } else {
                var environment = SealedEnvironment.build(for: .claude)
                if toolList.contains("Bash") {
                    let ownLogin = environment["CLAUDE_CODE_OAUTH_TOKEN"] == nil ? false
                        : await ClaudeLoginProbe.shared.ownLogin(executable: executable, environment: environment)
                    environment = SealedEnvironment.claudeShell(ownLogin: ownLogin)
                    guard !finished, !cancelling, pid == nil else { return }
                }
                spawned = try ProcessGroup.spawn(executable: executable, arguments: arguments, environment: environment,
                                                 directory: project, failure: "Claude Code 실행 실패")
            }
            pid = spawned.pid
            worker?.spawned(spawned.pid)
            self.input = FileHandle(fileDescriptor: spawned.stdin, closeOnDealloc: true)
            let output = FileHandle(fileDescriptor: spawned.stdout, closeOnDealloc: true)
            let stderr = FileHandle(fileDescriptor: spawned.stderr, closeOnDealloc: true)
            Task { [weak self] in
                let status = await ProcessGroup.exitStatus(spawned.pid)
                await self?.exited(status)
            }
            let log = self.log
            errorReader = Task.detached {
                await log.captureOffPool(from: stderr)
            }
            reader = Task.detached { [weak self] in
                let handle = output
                defer { try? handle.close() }
                while true {
                    let data = await handle.availableDataOffPool()
                    if data.isEmpty { break }
                    await self?.receive(data)
                }
                await self?.ended()
            }
            armDeadline()
            try send(["type": "control_request", "request_id": initializeID,
                      "request": ["subtype": "initialize", "hooks": NSNull()]])
        } catch {
            await abort("Claude Code를 시작하지 못했어요. 실행 파일과 로그인 상태를 확인해 주세요.")
        }
    }

    public func cancel() async {
        guard !finished else { return }
        cancelling = true
        if pid == nil { await finish(.cancelled) }
        else { stopProcess() }
    }

    public func decideApproval(_ submission: CodexApprovalSubmission, gate: AppLaunchGate) async throws {
        guard !finished, !cancelling, failure == nil else { throw DarvisError.staleGeneration }
        guard let pending = permission, pending.approval.id == submission.approvalID, !approvalExpired() else { throw DarvisError.approvalLapsed }
        guard let original = try JSONSerialization.jsonObject(with: pending.data) as? [String: Any] else { throw DarvisError.staleGeneration }
        if submission.decision != .decline {
            guard var fresh = try ClaudePermission.approval(tool: pending.tool, input: original, project: project) else { throw DarvisError.invalidRequest }
            fresh.id = pending.approval.id; fresh.expiresAt = pending.approval.expiresAt
            guard fresh == pending.approval else { throw DarvisError.staleGeneration }
        }
        if let delay = TimingFaults.shared.delay("claude.dispatch") { try? await Task.sleep(for: delay) }
        guard !finished, !cancelling, failure == nil else { throw DarvisError.staleGeneration }
        guard let current = permission, current.wireID == pending.wireID,
              current.approval.id == pending.approval.id else { throw DarvisError.approvalLapsed }
        var sendError: Error?, lapsed = false
        guard gate.dispatch({
            if approvalExpired() { lapsed = true; return }
            if submission.decision != .decline {
                do { lapsed = try !writeCardAllow(pending.wireID, input: original, submission: submission) }
                catch { sendError = error }
                return
            }
            if let trace {
                TraceRecorder.shared.record(.init(trace: trace, kind: .approvalDispatch, source: "claude", approval: submission.approvalID,
                                                  request: submission.requestID, text: submission.decision.rawValue))
            }
            if approvalExpired() { lapsed = true; return }
            do { try respond(pending.wireID, input: nil) }
            catch { sendError = error }
        }) else { throw DarvisError.staleGeneration }
        if lapsed { throw DarvisError.approvalLapsed }
        permission = nil; approvalDeadline?.cancel(); approvalDeadline = nil
        armDeadline()
        if let sendError { await abort("Claude Code에 결정을 전달하지 못했어요. 자동 재전송하지 않습니다."); throw sendError }
    }

    public func steer(_ text: String, noteID: UUID, gate: AppLaunchGate) throws {
        guard !conversationOnly, initialized, !finished, !cancelling, !settled, result == nil, heldResult == nil, permission == nil, input != nil else {
            throw DarvisError.unsupported("한마디 보내기 실패 · Claude 멈춤 또는 확인 기다리는 중")
        }
        guard !SecretText.refusesCodingSend(text) else { throw DarvisError.unsupported(SecretText.codingRefusal) }
        let id = UUID().uuidString.lowercased()
        var sendError: Error?
        let sent = gate.dispatch {
            do {
                try send(["type": "user", "session_id": sessionID, "parent_tool_use_id": NSNull(), "uuid": id, "priority": "next",
                          "message": ["role": "user", "content": text]])
            } catch { sendError = error }
        }
        guard sent, sendError == nil else { throw DarvisError.unsupported("한마디 보내기 실패 · 멈추기로 취소됨") }
        pendingSteers[id] = noteID
    }

    package func setSteerHold(_ hold: Duration) { steerHold = hold }
    package func setWorker(_ tag: WorkerTag?) { worker = tag }

    private func releaseHeld(timer: Bool = false) {
        guard let held = heldResult, result == nil, !finished, !timer || !pendingSteers.isEmpty else { return }
        heldResult = nil; settled = true
        try? input?.close(); input = nil
        result = held
    }

    private func send(_ value: [String: Any]) throws {
        guard let input, !finished, !cancelling else { throw CancellationError() }
        var data = try JSONSerialization.data(withJSONObject: value)
        if let trace {
            TraceRecorder.shared.record(.init(trace: trace, kind: .wireOut, source: "claude", name: value["type"] as? String,
                                              text: String(decoding: data, as: UTF8.self)))
        }
        data.append(10)
        try input.write(contentsOf: data)
    }

    private func writeCardAllow(_ id: String, input original: [String: Any], submission: CodexApprovalSubmission) throws -> Bool {
        guard let input, !finished, !cancelling else { throw CancellationError() }
        let body = try JSONSerialization.data(withJSONObject: Self.controlResponse(id, input: original))
        var line = body
        line.append(10)
        if let delay = TimingFaults.shared.delay("claude.write") { Self.block(delay) }
        guard !approvalExpired() else { return false }
        try input.write(contentsOf: line)
        if let trace {
            TraceRecorder.shared.record(.init(trace: trace, kind: .approvalDispatch, source: "claude", approval: submission.approvalID,
                                              request: submission.requestID, text: submission.decision.rawValue))
            TraceRecorder.shared.record(.init(trace: trace, kind: .wireOut, source: "claude", name: "control_response",
                                              text: String(decoding: body, as: UTF8.self)))
        }
        return true
    }

    private static func block(_ delay: Duration) {
        let (seconds, attoseconds) = delay.components
        Thread.sleep(forTimeInterval: Double(seconds) + Double(attoseconds) / 1e18)
    }

    private func respond(_ id: String, input: [String: Any]?) throws {
        try send(Self.controlResponse(id, input: input))
    }

    private static func controlResponse(_ id: String, input: [String: Any]?) -> [String: Any] {
        let decision: [String: Any] = input.map { ["behavior": "allow", "updatedInput": $0] }
            ?? ["behavior": "deny", "message": "Darvis에서 허용하지 않은 동작입니다. 우회하거나 재시도하지 마세요."]
        return ["type": "control_response", "response": ["subtype": "success", "request_id": id, "response": decision]]
    }

    private func approvalExpired() -> Bool {
        guard let pending = permission, let approvalExpiry else { return true }
        if lapsedApproval == pending.approval.id { return true }
        guard ContinuousClock.now >= approvalExpiry || Date() >= pending.approval.expiresAt else { return false }
        lapsedApproval = pending.approval.id
        return true
    }

    private func expireApproval(_ id: UUID) async {
        guard let pending = permission, pending.approval.id == id else { return }
        lapsedApproval = id
        do { try respond(pending.wireID, input: nil) } catch { await abort("실행 확인 시간이 지났어요.") }
        permission = nil
        armDeadline()
        let event = Task { [onEvent] in await onEvent(.approvalResolved(id)) }
        expiryEvent = event
        await event.value
        if expiryEvent == event { expiryEvent = nil }
    }

    private func armDeadline() {
        deadline?.cancel(); deadline = nil
        deadlineGeneration += 1
        guard !finished, permission == nil else { return }
        let generation = deadlineGeneration
        deadline = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            await self?.deadlineExpired(generation)
        }
    }

    private func deadlineExpired(_ generation: Int) async {
        guard generation == deadlineGeneration, permission == nil else { return }
        await abort("Claude Code의 응답 시간이 초과됐어요. 자동 재전송하지 않았습니다.")
    }

    private func stopProcess() {
        guard pid != nil else { return }
        stopGroup()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            await self?.checkStopped()
        }
    }

    private func stopGroup() {
        guard let pid, groupStop == nil else { return }
        let worker = worker
        groupStop = Task { [weak self] in
            let reaped = await ProcessGroup.stop(pid: pid)
            worker?.ended(pid, reaped: reaped)
            await self?.groupStopped(reaped)
            return reaped
        }
    }

    private func groupStopped(_ reaped: Bool) async {
        leaderReaped = reaped
        await completeIfReady()
    }

    private func checkStopped() async {
        guard !finished, let reaped = await groupStop?.value, !finished else { return }
        if !reaped { await finish(.failed(Self.unconfirmedExit)) }
        else if cancelling { await finish(.cancelled) }
        else { await finish(.failed(failure ?? Self.unconfirmedExit)) }
    }

    private func abort(_ message: String) async {
        guard !finished else { return }
        failure = failure ?? message
        if pid != nil, leaderReaped == nil { stopProcess() }
        else { await finish(.failed(leaderReaped == false ? Self.unconfirmedExit : failure!)) }
    }

    private func receive(_ data: Data) async {
        guard !finished, failure == nil, !cancelling else { return }
        var searchFrom = buffer.count
        buffer.append(data)
        while true {
            guard let newline = buffer[(buffer.startIndex + searchFrom)...].firstIndex(of: 10) else {
                if buffer.count > Self.lineLimit { rejected = true; await abort("Claude Code 응답 한 줄이 너무 커서 중단했어요.") }
                return
            }
            guard newline - buffer.startIndex <= Self.lineLimit else { rejected = true; await abort("Claude Code 응답 한 줄이 너무 커서 중단했어요."); return }
            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
            searchFrom = 0
            guard !line.isEmpty else { continue }
            if let trace { TraceRecorder.shared.record(.init(trace: trace, kind: .wireIn, source: "claude", text: String(decoding: line, as: UTF8.self))) }
            let notice = Self.isUINotice(line)
            if !notice { armDeadline() }
            if let expiryEvent {
                await expiryEvent.value
                if finished || failure != nil || cancelling { return }
            }
            do { try await receiveLine(line) }
            catch { rejected = true; await abort("Claude Code의 응답 형식이나 작업 번호를 확인하지 못했어요."); return }
            if finished || failure != nil || cancelling { return }
            if !notice { armDeadline() }
        }
    }

    private static func isUINotice(_ line: Data) -> Bool {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
        return event["type"] as? String == "system" && event["subtype"] as? String == "ui_invalidate"
    }

    private func receiveLine(_ data: Data) async throws {
        guard let event = try JSONSerialization.jsonObject(with: data) as? [String: Any], let type = event["type"] as? String else { throw DarvisError.invalidRequest }
        if type == "system", let subtype = event["subtype"] as? String, subtype == "session_title_changed" || subtype == "ui_invalidate" {
            guard event["session_id"] as? String == sessionID else { throw DarvisError.invalidRequest }
            return
        }
        if settled { return }
        if type == "user", event["isReplay"] as? Bool == true,
           !(((event["message"] as? [String: Any])?["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } ?? false) {
            if let id = event["session_id"] as? String, id != sessionID { throw DarvisError.invalidRequest }
            guard let uuid = event["uuid"] as? String, let note = pendingSteers.removeValue(forKey: uuid) else { return }
            if heldResult != nil, pendingSteers.isEmpty {
                heldRelease?.cancel(); heldRelease = nil
            }
            await onEvent(.steerSettled(note, failure: nil))
            return
        }
        if type == "control_response" {
            if controlReady, let response = event["response"] as? [String: Any], let id = response["request_id"] as? String,
               recentControls.contains(id) { return }
            guard !controlReady, let response = event["response"] as? [String: Any], response["request_id"] as? String == initializeID,
                  response["subtype"] as? String == "success" else { throw DarvisError.invalidRequest }
            controlReady = true
            let content: Any = images.isEmpty ? prompt : try ClaudeConversation.content(prompt, images: images)
            promptSent = true
            try send(["type": "user", "session_id": sessionID, "parent_tool_use_id": NSNull(),
                      "message": ["role": "user", "content": content]])
            return
        }
        if type == "control_cancel_request" {
            guard let id = event["request_id"] as? String else { throw DarvisError.invalidRequest }
            if let pending = permission, pending.wireID == id {
                permission = nil; approvalDeadline?.cancel()
                await onEvent(.approvalResolved(pending.approval.id))
            }
            return
        }
        if type == "control_request" {
            guard initialized, result == nil, let id = event["request_id"] as? String, !id.isEmpty, id.utf8.count <= 256,
                  !recentControls.contains(id), id != permission?.wireID,
                  let request = event["request"] as? [String: Any] else { throw DarvisError.invalidRequest }
            recentControls.append(id)
            if recentControls.count > Self.controlWindow { recentControls.removeFirst() }
            guard permission == nil, request["subtype"] as? String == "can_use_tool",
                  let tool = request["tool_name"] as? String, let original = request["input"] as? [String: Any] else {
                try respond(id, input: nil); return
            }
            let approval: CodexApprovalRequest?
            if conversationOnly {
                try respond(id, input: permittedTools.contains(tool) ? original : nil)
                return
            }
            if mode.isReadOnly, !permittedTools.contains(tool) { try respond(id, input: nil); return }
            do { approval = try ClaudePermission.approval(tool: tool, input: original, project: project) }
            catch { try respond(id, input: nil); return }
            guard var approval else { try respond(id, input: original); return }
            let expiry = ContinuousClock.now + approvalWindow
            let (seconds, attoseconds) = approvalWindow.components
            approval.expiresAt = Date().addingTimeInterval(Double(seconds) + Double(attoseconds) / 1e18)
            permission = (id, tool, try JSONSerialization.data(withJSONObject: original), approval)
            approvalExpiry = expiry
            approvalDeadline = Task { [weak self, approval] in
                do { try await Task.sleep(until: expiry, clock: .continuous) } catch { return }
                if let delay = TimingFaults.shared.delay("claude.expire") { try? await Task.sleep(for: delay) }
                await self?.expireApproval(approval.id)
            }
            await onEvent(.needsApproval(approval))
            return
        }
        if type == "system", event["subtype"] as? String == "init" {
            guard controlReady, !initialized, event["session_id"] as? String == sessionID,
                  let cwd = event["cwd"] as? String,
                  URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardizedFileURL == project.resolvingSymlinksInPath().standardizedFileURL,
                  let tools = event["tools"] as? [String], Set(tools).isSubset(of: permittedTools),
                  event["permissionMode"] as? String == "default",
                  let servers = event["mcp_servers"] as? [Any], servers.isEmpty else { throw DarvisError.invalidRequest }
            initialized = true
            reportedModel = event["model"] as? String
            await onEvent(.started(sessionID))
            return
        }
        if type == "rate_limit_event" {
            if let id = event["session_id"] as? String, id != sessionID { throw DarvisError.invalidRequest }
            noteRateLimit(event["rate_limit_info"])
            return
        }
        guard initialized else { throw DarvisError.invalidRequest }
        if let id = event["session_id"] as? String, id != sessionID { throw DarvisError.invalidRequest }
        if type == "assistant" {
            guard event["session_id"] as? String == sessionID else { throw DarvisError.invalidRequest }
            if let code = event["error"] as? String {
                assistantError = code
                if event["api_error"] as? String == "usage_limit_reached" {
                    limitRefusal.seen = true
                    noteRateLimit((event["api_error_params"] as? [String: Any])?["rate_limit_info"])
                }
            }
            if event["error"] as? String == "authentication_failed" {
                await abort(Self.loginNeeded)
                return
            }
            guard result == nil else { throw DarvisError.invalidRequest }
            if let message = event["message"] as? [String: Any], let content = message["content"] as? [[String: Any]] {
                for block in content where block["type"] as? String == "tool_use" {
                    guard let name = block["name"] as? String, permittedTools.contains(name) else { throw DarvisError.invalidRequest }
                    let input = block["input"] as? [String: Any] ?? [:]
                    if name == "TodoWrite" {
                        if let plan = AgentPlan.claudeTodos(input) { await onEvent(.plan(plan)) }
                        continue
                    }
                    await onEvent(.activity(ToolActivity.line(tool: name, input: input)))
                    var step = ToolActivity.step(tool: name, input: input)
                    step.callID = block["id"] as? String
                    step.state = .running
                    await onEvent(.step(step))
                }
                let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                if !text.isEmpty {
                    await onEvent(.text(String(text.prefix(12_000))))
                    if let sentence = AgentNarration.last(text) { await onEvent(.narration(sentence)) }
                }
            }
        } else if type == "user" {
            let content = (event["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for block in content where block["type"] as? String == "tool_result" {
                if let id = block["tool_use_id"] as? String { await onEvent(.stepFinished(id, failed: block["is_error"] as? Bool == true)) }
            }
        } else if type == "result" {
            guard event["session_id"] as? String == sessionID, result == nil, permission == nil, let isError = event["is_error"] as? Bool else { throw DarvisError.invalidRequest }
            let wasHeld = heldResult != nil
            heldRelease?.cancel(); heldRelease = nil; heldResult = nil
            let succeeded = !isError && event["subtype"] as? String == "success" && (event["permission_denials"] as? [Any])?.isEmpty != false
            if succeeded, !wasHeld, !pendingSteers.isEmpty, let text = event["result"] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 1_000_000 {
                heldResult = text
                let hold = steerHold
                heldRelease = Task { [weak self] in
                    do { try await Task.sleep(for: hold) } catch { return }
                    await self?.releaseHeld(timer: true)
                    await self?.completeIfReady()
                }
                return
            }
            try? input?.close(); input = nil
            if isError || event["subtype"] as? String != "success" {
                let errors = (event["errors"] as? [Any])?.compactMap { $0 as? String }.joined(separator: "\n")
                failure = failureLine((event["result"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? errors)
                return
            }
            if let denials = event["permission_denials"] as? [Any], !denials.isEmpty {
                failure = "허용되지 않은 동작이 있어 Claude Code 작업을 완료하지 못했어요."
                return
            }
            guard let text = event["result"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 1_000_000 else { throw DarvisError.invalidRequest }
            result = text
        }
    }

    private func noteRateLimit(_ value: Any?) {
        guard let info = value as? [String: Any], let status = info["status"] as? String else { return }
        if status == "rejected" { limitRefusal = (UsageLimitStop.epoch(info["resetsAt"]) ?? limitRefusal.resetsAt, true) }
        else if status == "allowed" || status == "allowed_warning" { limitRefusal = (nil, false) }
    }

    private func failureLine(_ text: String?) -> String {
        let said = text.map { SecretText.scrub($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        if limitRefusal.seen || Self.saysLimit(said) {
            usageLimitResetAt = limitRefusal.resetsAt
            return UsageLimitStop.line(.claude, resetsAt: limitRefusal.resetsAt)
        }
        if assistantError == "authentication_failed" || Self.saysLogin(said) { return Self.loginNeeded }
        if assistantError == "rate_limit" || Self.saysThrottle(said) { return "Claude 서버 요청 제한 · 잠시 뒤 다시" }
        let first = said.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard !first.isEmpty else { return "Claude Code 작업 실패 · 로그인·사용량·프로젝트 접근 확인" }
        return "Claude Code 작업 실패 · " + (first.count > 160 ? String(first.prefix(160)) + "…" : first)
    }

    private static let loginNeeded = "이 Mac의 Claude Code에 로그인이 필요해요. Mac에서 Claude Code에 로그인한 뒤 새 요청으로 보내 주세요."

    static func saysLimit(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard !lower.contains("not your usage limit"), !saysThrottle(text) else { return false }
        return lower.contains("usage limit reached") || lower.contains("hit your limit") || lower.contains("hit your usage limit")
            || lower.contains("limit will reset")
    }

    static func saysThrottle(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("temporarily limiting") || lower.contains("not your usage limit")
    }

    static func saysLogin(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("failed to authenticate") || lower.contains("claude auth login") || lower.contains("please run /login")
    }

    private func ended() async {
        guard !finished else { return }
        if !buffer.isEmpty, failure == nil, !cancelling {
            do { try await receiveLine(buffer); buffer.removeAll() }
            catch { rejected = true; failure = "Claude Code의 마지막 응답을 읽지 못했어요." }
        }
        releaseHeld()
        streamEnded = true
        await completeIfReady()
    }

    private func exited(_ status: Int32?) async {
        exitCode = status
        stopGroup()
        await completeIfReady()
    }

    private func completeIfReady() async {
        guard !finished, streamEnded, let leaderReaped else { return }
        if !leaderReaped { await finish(.failed(Self.unconfirmedExit)) }
        else if cancelling { await finish(.cancelled) }
        else if let failure { await finish(.failed(failure)) }
        else if exitCode == 0, initialized, let result { await finish(.completed(result)) }
        else { await finish(.failed("Claude Code가 답변 완료를 확인하지 못하고 종료됐어요. 자동 재전송하지 않았습니다.")) }
    }

    package func migrationProcessExited() -> Bool { finished && (pid == nil || leaderReaped == true) }

    private func finish(_ event: ClaudeEvent) async {
        guard !finished else { return }
        finished = true; deadline?.cancel(); deadline = nil
        heldRelease?.cancel(); heldRelease = nil
        approvalDeadline?.cancel(); approvalDeadline = nil; permission = nil
        try? input?.close(); input = nil
        let unechoed = pendingSteers.values; pendingSteers = [:]
        for note in unechoed { await onEvent(.steerSettled(note, failure: SteerNote.unconfirmed)) }
        await onEvent(event)
    }
}
