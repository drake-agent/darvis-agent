import Foundation
import Darwin
import DarvisCore

public enum ACPEvent: Sendable {
    case started(String)
    case text(String)
    case activity(String), step(AgentStep), stepFinished(String, failed: Bool), plan([AgentPlanItem]), narration(String)
    case needsApproval(CodexApprovalRequest), approvalResolved(UUID)
    case noteSent(UUID)
    case models([String])
    case completed(String), failed(String), cancelled
}

public actor ACPSession {
    private let executable: URL
    private let arguments: [String]
    private let environment: [String: String]
    private let project: URL
    private let prompt: String
    private let worker: String
    private let model: String?
    private let authMethod: String?
    private let readOnly: Bool
    private let timeout: Duration
    private let approvalWindow: Duration
    private let cancelGrace: Duration
    private let onEvent: @Sendable (ACPEvent) async -> Void
    private let log: ProcessLog

    private var pid: pid_t?
    private var remoteCwd: String?
    private var input: FileHandle?
    private var reader: Task<Void, Never>?
    private var groupStop: Task<Bool, Never>?
    private var leaderReaped: Bool?
    private var ledgerTag: WorkerTag?
    private var streamEnded = false
    private var buffer = Data()
    private var totalBytes = 0
    private var deadline: Task<Void, Never>?
    private var deadlineGeneration = 0

    private enum Call { case initialize, newSession, authenticate, setModel, prompt }
    private var authMethods: [[String: Any]] = []
    private var authenticated = false
    static let authRequired = -32000
    private var nextID = 1
    private var calls: [Int: Call] = [:]
    private var sessionID: String?
    private var turnText = ""
    private var result: String?
    private var failure: String?
    private var cancelling = false
    private var finished = false
    private var heldNote: SteerNote?
    private var shownSteps: Set<String> = []

    private struct Permission {
        let wireID: Any
        let allow: String?
        let reject: String?
        let approval: CodexApprovalRequest
    }
    private var permission: Permission?
    private var approvalExpiry: ContinuousClock.Instant?
    private var approvalDeadline: Task<Void, Never>?

    public static let lineLimit = 2_000_000
    public static let totalLimit = 32_000_000

    public init(executable: URL, arguments: [String], environment: [String: String], project: URL, prompt: String, worker: String,
                model: String? = nil, authMethod: String? = nil, readOnly: Bool = false, timeout: Duration = .seconds(600), approvalWindow: Duration = .seconds(600), cancelGrace: Duration = .seconds(1),
                logDirectory: URL = DarvisProfile.supportDirectory, onEvent: @escaping @Sendable (ACPEvent) async -> Void) {
        self.executable = executable; self.arguments = arguments; self.environment = environment; self.project = project
        self.prompt = prompt; self.worker = worker; self.model = model; self.authMethod = authMethod; self.readOnly = readOnly; self.timeout = timeout; self.approvalWindow = approvalWindow
        self.cancelGrace = cancelGrace; self.onEvent = onEvent
        self.log = ProcessLog(directory: logDirectory, name: "acp")
    }

    public var accepted: Bool { sessionID != nil }

    public func start() async {
        guard !finished, !cancelling, pid == nil else { return }
        guard !prompt.isEmpty, prompt.utf8.count <= 64_000, !SecretText.refusesCodingSend(prompt) else {
            await finish(.failed(SecretText.refusesCodingSend(prompt) ? SecretText.codingRefusal : "보낼 작업 지시가 비어 있거나 너무 길어요.")) // copy:prompt
            return
        }
        do {
            let spawned: ProcessGroup.Spawned
            if let remote = RemoteAgentConfig.target(for: executable, expected: .antigravity) {
                let resolvedCwd = await RemoteAgentTransport.resolveCwd(project.path, target: remote)
                self.remoteCwd = resolvedCwd
                guard let launch = RemoteAgentTransport.launch(target: remote, mode: "acp", arguments: arguments, cwd: resolvedCwd) else {
                    await abort("\(worker) 원격 실행 준비에 실패했어요.")
                    return
                }
                spawned = try ProcessGroup.spawn(executable: launch.executable, arguments: launch.arguments,
                                                 environment: launch.environment, directory: project, failure: "\(worker) 실행 실패")
            } else {
                self.remoteCwd = nil
                spawned = try ProcessGroup.spawn(executable: executable, arguments: arguments, environment: environment,
                                                 directory: project, failure: "\(worker) 실행 실패")
            }
            pid = spawned.pid
            ledgerTag?.spawned(spawned.pid)
            input = FileHandle(fileDescriptor: spawned.stdin, closeOnDealloc: true)
            let output = FileHandle(fileDescriptor: spawned.stdout, closeOnDealloc: true)
            let stderr = FileHandle(fileDescriptor: spawned.stderr, closeOnDealloc: true)
            Task { [weak self] in
                let status = await ProcessGroup.exitStatus(spawned.pid)
                await self?.exited(status)
            }
            let log = self.log
            Task.detached { _ = await log.captureOffPool(from: stderr) }
            reader = Task.detached { [weak self] in
                defer { try? output.close() }
                while true {
                    let data = await output.availableDataOffPool()
                    if data.isEmpty { break }
                    await self?.receive(data)
                }
                await self?.ended()
            }
            armDeadline()
            try call(.initialize, "initialize", ["protocolVersion": 1,
                                                 "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                                                 "clientInfo": ["name": "Darvis", "version": "1"]])
        } catch {
            await abort("\(worker)을(를) 시작하지 못했어요. 실행 파일과 인자를 확인해 주세요.") // copy:prompt
        }
    }

    package func setWorker(_ tag: WorkerTag?) { ledgerTag = tag }

    public func cancel() async {
        guard !finished, !cancelling else { return }
        cancelling = true
        approvalDeadline?.cancel(); approvalDeadline = nil
        if let pending = permission {
            permission = nil
            try? respond(pending.wireID, result: ["outcome": ["outcome": "cancelled"]])
        }
        if let sessionID { try? notify("session/cancel", ["sessionId": sessionID]) }
        guard pid != nil else { await finish(.cancelled); return }
        let grace = cancelGrace
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            await self?.stopGroup()
            try? await Task.sleep(for: .seconds(4))
            await self?.checkStopped()
        }
    }

    public func hold(_ note: SteerNote) -> Bool {
        guard !finished, !cancelling, failure == nil, heldNote == nil else { return false }
        heldNote = note
        return true
    }

    public func decideApproval(_ submission: CodexApprovalSubmission, gate: AppLaunchGate) async throws {
        guard !finished, !cancelling, failure == nil else { throw DarvisError.staleGeneration }
        guard [.accept, .decline].contains(submission.decision) else { throw DarvisError.invalidRequest }
        guard let pending = permission, pending.approval.id == submission.approvalID, !approvalExpired() else { throw DarvisError.approvalLapsed }
        let option = submission.decision == .accept ? pending.allow : pending.reject
        var sendError: Error?, lapsed = false
        guard gate.dispatch({
            if approvalExpired() { lapsed = true; return }
            gate.recordDispatch(submission, source: "acp")
            do { try respond(pending.wireID, result: Self.outcome(option)) } catch { sendError = error }
        }) else { throw DarvisError.staleGeneration }
        if lapsed { throw DarvisError.approvalLapsed }
        permission = nil; approvalDeadline?.cancel(); approvalDeadline = nil
        armDeadline()
        if let sendError { await abort("\(worker)에 결정을 전달하지 못했어요. 자동 재전송하지 않습니다."); throw sendError } // copy:prompt
    }

    package func processExited() -> Bool { finished && (pid == nil || leaderReaped == true) }

    private func write(_ value: [String: Any]) throws {
        guard let input else { throw CancellationError() }
        var data = try JSONSerialization.data(withJSONObject: value)
        data.append(10)
        try input.write(contentsOf: data)
    }

    private func call(_ kind: Call, _ method: String, _ params: [String: Any]) throws {
        guard !finished, !cancelling else { throw CancellationError() }
        let id = nextID
        nextID += 1
        calls[id] = kind
        try write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    private func notify(_ method: String, _ params: [String: Any]) throws {
        try write(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func respond(_ id: Any, result: [String: Any]) throws {
        try write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func respond(_ id: Any, errorCode: Int, message: String) throws {
        try write(["jsonrpc": "2.0", "id": id, "error": ["code": errorCode, "message": message]])
    }

    private static func outcome(_ optionID: String?) -> [String: Any] {
        guard let optionID else { return ["outcome": ["outcome": "cancelled"]] }
        return ["outcome": ["outcome": "selected", "optionId": optionID]]
    }

    private func receive(_ data: Data) async {
        guard !finished, failure == nil, !cancelling else { return }
        totalBytes += data.count
        guard totalBytes <= Self.totalLimit else { await abort("\(worker) 응답이 너무 커서 중단했어요."); return } // copy:prompt
        buffer.append(data)
        guard buffer.count <= Self.lineLimit || buffer.contains(10) else { await abort("\(worker) 응답 한 줄이 너무 길어 중단했어요."); return } // copy:prompt
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
            guard !line.allSatisfy({ $0 == 32 || $0 == 13 || $0 == 9 }) else { continue }
            armDeadline()
            if let expiryEvent {
                await expiryEvent.value
                if finished || failure != nil || cancelling { return }
            }
            do { try await receiveLine(line) }
            catch { await abort("\(worker)의 응답 형식을 확인하지 못했어요."); return } // copy:prompt
            if finished || failure != nil || cancelling { return }
        }
    }

    private func receiveLine(_ line: Data) async throws {
        guard result == nil else { return }
        guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw DarvisError.invalidRequest }
        let method = message["method"] as? String
        let id = message["id"]
        if let method, let id, !(id is NSNull) {
            try await request(method, id: id, params: message["params"] as? [String: Any] ?? [:])
        } else if let method {
            if method == "session/update" { try await update(message["params"] as? [String: Any] ?? [:]) }
        } else if let id = (message["id"] as? NSNumber)?.intValue, let kind = calls.removeValue(forKey: id) {
            if let error = message["error"] {
                let fields = error as? [String: Any]
                if kind == .newSession, !authenticated, (fields?["code"] as? NSNumber)?.intValue == Self.authRequired {
                    guard let method = loginMethod() else { await abort(loginLine()); return }
                    authenticated = true
                    try call(.authenticate, "authenticate", ["methodId": method])
                    return
                }
                await abort(failureLine(kind, error: fields)); return
            }
            try await answered(kind, result: message["result"] as? [String: Any] ?? [:])
        } else {
            throw DarvisError.invalidRequest
        }
    }

    private func loginLine() -> String {
        let names = authMethods.compactMap { ($0["name"] as? String) ?? ($0["id"] as? String) }.prefix(4).map { SecretText.scrub(String($0.prefix(60))) }
        let offered = names.isEmpty ? "" : " (방법: " + names.joined(separator: ", ") + ")"
        return "\(worker) 로그인이 필요해요\(offered). 터미널에서 한 번 로그인하거나 설정 → ACP 일꾼에서 키를 넣어 주세요" // copy:prompt
    }

    private func failureLine(_ kind: Call, error: [String: Any]?) -> String {
        let code = (error?["code"] as? NSNumber).map { " (코드 \($0.intValue))" } ?? ""
        switch kind {
        case .initialize: return "\(worker)이(가) ACP 시작(initialize)을 거절했어요\(code). ACP v1을 쓰는 명령인지 확인해 주세요." // copy:prompt
        case .newSession where authenticated, .authenticate: return loginLine() + code
        case .newSession: return "\(worker)이(가) 작업 세션을 만들지 못했어요\(code). 에이전트의 로그인·모델 설정을 확인해 주세요." // copy:prompt
        case .setModel: return "\(worker)이(가) 모델을 바꾸지 못했어요\(code)." // copy:prompt
        case .prompt: return "\(worker)이(가) 작업을 끝내지 못했어요\(code)." // copy:prompt
        }
    }

    private func answered(_ kind: Call, result: [String: Any]) async throws {
        switch kind {
        case .initialize:
            guard result["info"] == nil, result["protocolVersion"] is NSNumber else {
                await abort("\(worker)이(가) ACP v1이 아닌 버전으로 답했어요. Darvis는 ACP v1만 써요."); return // copy:prompt
            }
            authMethods = (result["authMethods"] as? [[String: Any]] ?? []).filter { $0["id"] is String }
            try newSession()
        case .authenticate:
            try newSession()
        case .newSession:
            guard let id = result["sessionId"] as? String, !id.isEmpty, id.utf8.count <= 512 else { throw DarvisError.invalidRequest }
            sessionID = id
            await onEvent(.started(id))
            let offer = ACPModelOffer(result)
            if !offer.names.isEmpty { await onEvent(.models(offer.names)) }
            guard let requested = model else { try sendPrompt(prompt); return }
            let resolved = offer.names.contains(requested) ? requested
                : offer.names.first(where: { $0.hasPrefix(requested + "-") })
            guard let chosen = resolved else {
                let list = offer.names.isEmpty ? "모델을 고를 수 없는 에이전트예요" : "있는 모델: " + offer.names.prefix(8).joined(separator: ", ") // copy:prompt
                await abort("\(worker)에 모델 \(requested)이(가) 없어요. \(list)"); return // copy:prompt
            }
            guard offer.current != chosen else { try sendPrompt(prompt); return }
            guard let change = offer.change(to: chosen, session: id) else {
                let list = offer.names.isEmpty ? "모델을 고를 수 없는 에이전트예요" : "있는 모델: " + offer.names.prefix(8).joined(separator: ", ") // copy:prompt
                await abort("\(worker)에 모델 \(requested)이(가) 없어요. \(list)"); return // copy:prompt
            }
            try call(.setModel, change.method, change.params)
        case .setModel:
            try sendPrompt(prompt)
        case .prompt:
            try await turnEnded(result["stopReason"] as? String ?? "")
        }
    }

    private func newSession() throws {
        try call(.newSession, "session/new", ["cwd": remoteCwd ?? project.path, "mcpServers": [Any]()])
    }

    private func loginMethod() -> String? {
        if let authMethod { return authMethod }
        return authMethods.first { ($0["type"] as? String).map { $0 == "agent" } ?? true }?["id"] as? String
    }

    private func sendPrompt(_ text: String) throws {
        guard let sessionID else { throw DarvisError.invalidRequest }
        turnText = ""
        try call(.prompt, "session/prompt", ["sessionId": sessionID, "prompt": [["type": "text", "text": text]]])
    }

    private func turnEnded(_ reason: String) async throws {
        guard reason == "end_turn" else {
            let known = reason.range(of: "^[a-z_]{1,40}$", options: .regularExpression) != nil ? reason : "unknown"
            await abort("\(worker)이(가) 작업을 끝내지 못했어요 (사유: \(known)). 자동 재전송하지 않았습니다."); return // copy:prompt
        }
        let text = turnText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let note = heldNote {
            heldNote = nil
            await onEvent(.noteSent(note.id))
            guard !finished, !cancelling, failure == nil else { return }
            try sendPrompt(note.text)
            return
        }
        result = text.isEmpty ? "\(worker)이(가) 답 없이 작업을 끝냈어요." : SecretText.scrub(String(text.prefix(1_000_000))) // copy:prompt
        try? input?.close(); input = nil
        stopGroup()
    }

    private func request(_ method: String, id: Any, params: [String: Any]) async throws {
        guard method == "session/request_permission" else {
            try respond(id, errorCode: -32601, message: "Darvis does not provide \(method.prefix(80))")
            return
        }
        guard params["sessionId"] as? String == sessionID, let tool = params["toolCall"] as? [String: Any],
              let options = params["options"] as? [[String: Any]] else { throw DarvisError.invalidRequest }
        func option(_ kind: String) -> String? {
            options.first { $0["kind"] as? String == kind }.flatMap { $0["optionId"] as? String }
        }
        let allow = option("allow_once"), reject = option("reject_once") ?? option("reject_always")
        if readOnly {
            try respond(id, result: Self.outcome(reject))
            await onEvent(.activity(Self.readOnlyRejected))
            return
        }
        guard permission == nil, allow != nil else {
            try respond(id, result: Self.outcome(reject))
            await onEvent(.activity("허용 요청 거절됨 · 한 번만 허용 선택지 없음"))
            return
        }
        var approval = Self.approval(tool: tool, project: project, worker: worker)
        let expiry = ContinuousClock.now + approvalWindow
        let (seconds, attoseconds) = approvalWindow.components
        approval.expiresAt = Date().addingTimeInterval(Double(seconds) + Double(attoseconds) / 1e18) // pattern-ok:
        permission = Permission(wireID: id, allow: allow, reject: reject, approval: approval)
        approvalExpiry = expiry
        deadline?.cancel(); deadline = nil
        approvalDeadline = Task { [weak self, approval] in
            do { try await Task.sleep(until: expiry, clock: .continuous) } catch { return }
            await self?.expireApproval(approval.id)
        }
        await onEvent(.needsApproval(approval))
    }

    public static let readOnlyRejected = "쓰기·실행 거절됨 · 읽기 전용" // copy:prompt

    package static func approval(tool: [String: Any], project: URL, worker: String) -> CodexApprovalRequest {
        let kind = tool["kind"] as? String ?? "other"
        let title = String((tool["title"] as? String ?? kind).prefix(2_000))
        var seen = Set<String>()
        let paths = (tool["locations"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            .filter { !$0.isEmpty && $0.utf8.count <= 4_096 && seen.insert($0).inserted }.prefix(20)
        var request: CodexApprovalRequest
        if ["edit", "delete"].contains(kind), !paths.isEmpty {
            let operation = kind == "edit" ? "update" : "delete"
            let diffs = (tool["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "diff" }
            request = CodexApprovalRequest(kind: .fileChange, reason: "\(worker) · \(title)", files: paths.map { path in
                let diff = diffs.first { $0["path"] as? String == path }.map(Self.diffText) ?? "(미리보기 없음 · \(title))"
                return CodexFileChange(path: path, operation: operation, diff: diff)
            })
        } else {
            var command = title
            let raw = tool["rawInput"] as? [String: Any] ?? [:]
            if let line = raw["command"] as? String, !line.isEmpty { command = String(line.prefix(2_000)) }
            request = CodexApprovalRequest(kind: .command, command: command, cwd: commandFolder(raw, project: project).path,
                                           reason: "\(worker) · \(kind)")
        }
        request.irreversible = ACPWorker.permissionCard
        return request
    }

    static func commandFolder(_ raw: [String: Any], project: URL) -> URL {
        for key in ["cwd", "dir_path", "directory", "workdir", "working_directory"] {
            guard let value = raw[key] as? String, !value.isEmpty, value.utf8.count <= 4_096 else { continue }
            let url = value.hasPrefix("/") ? URL(fileURLWithPath: value) : project.appendingPathComponent(value)
            return url.standardizedFileURL
        }
        return project
    }

    static func diffText(_ block: [String: Any]) -> String {
        let old = (block["oldText"] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "-" + $0 }
        let new = (block["newText"] as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "+" + $0 }
        let text = (old + new).joined(separator: "\n")
        return text.utf8.count <= 20_000 ? (text.isEmpty ? "(빈 변경)" : text) : String(text.prefix(19_000)) + "\n" + CodexFileChange.truncationMark
    }

    public func fail(_ message: String) async { await abort(message) }

    private func approvalExpired() -> Bool {
        guard permission != nil, let approvalExpiry else { return true }
        return ContinuousClock.now >= approvalExpiry || Date() >= permission!.approval.expiresAt // pattern-ok:
    }

    private func expireApproval(_ id: UUID) async {
        guard let pending = permission, pending.approval.id == id, !finished, !cancelling else { return }
        permission = nil
        do { try respond(pending.wireID, result: Self.outcome(pending.reject)) } catch { await abort("실행 확인 시간이 지났어요."); return } // copy:prompt
        armDeadline()
        let event = Task { [onEvent] in await onEvent(.approvalResolved(id)) }
        expiryEvent = event
        await event.value
        if expiryEvent == event { expiryEvent = nil }
    }
    private var expiryEvent: Task<Void, Never>?

    private func update(_ params: [String: Any]) async throws {
        guard params["sessionId"] as? String == sessionID, let update = params["update"] as? [String: Any] else { return }
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            guard let content = update["content"] as? [String: Any], content["type"] as? String == "text",
                  let piece = content["text"] as? String else { return }
            turnText += piece
            if turnText.utf8.count > 1_000_000 { await abort("\(worker) 답변이 너무 길어 중단했어요."); return } // copy:prompt
            await onEvent(.text(SecretText.scrub(String(turnText.suffix(12_000)))))
            if let sentence = AgentNarration.last(turnText, complete: false) { await onEvent(.narration(SecretText.scrub(sentence))) }
        case "tool_call":
            guard let callID = update["toolCallId"] as? String, !callID.isEmpty else { return }
            let rawKind = update["kind"] as? String ?? "other"
            let title = SecretText.scrubCommand(String((update["title"] as? String ?? rawKind).prefix(200)))
            let kind = SecretText.scrub(String(rawKind.prefix(40)))
            await onEvent(.activity("\(kind) · \(title)"))
            if shownSteps.insert(callID).inserted {
                await onEvent(.step(AgentStep(kind: Self.stepKind(kind), tool: kind, detail: title, callID: callID, state: .running)))
            }
            if let status = update["status"] as? String, ["completed", "failed"].contains(status) {
                await onEvent(.stepFinished(callID, failed: status == "failed"))
            }
        case "tool_call_update":
            guard let callID = update["toolCallId"] as? String, shownSteps.contains(callID),
                  let status = update["status"] as? String, ["completed", "failed"].contains(status) else { return }
            await onEvent(.stepFinished(callID, failed: status == "failed"))
        case "plan":
            let entries = update["entries"] as? [[String: Any]] ?? []
            let items = entries.prefix(50).compactMap { entry -> AgentPlanItem? in
                guard let text = entry["content"] as? String, !text.isEmpty else { return nil }
                let status: AgentPlanItem.Status = switch entry["status"] as? String {
                case "completed": .completed
                case "in_progress": .inProgress
                default: .pending
                }
                return AgentPlanItem(text: SecretText.scrub(String(text.prefix(300))), status: status)
            }
            await onEvent(.plan(Array(items)))
        default: break
        }
    }

    static func stepKind(_ kind: String) -> AgentStep.Kind {
        switch kind {
        case "read": .read
        case "search": .search
        case "edit", "move": .edit
        case "delete": .write
        case "execute": .run
        case "fetch": .web
        default: .other
        }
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
        guard generation == deadlineGeneration, permission == nil, result == nil else { return }
        await abort("\(worker)의 응답 시간이 초과됐어요. 자동 재전송하지 않았습니다.") // copy:prompt
    }

    private func stopGroup() {
        guard let pid, groupStop == nil else { return }
        let ledgerTag = ledgerTag
        groupStop = Task { [weak self] in
            let reaped = await ProcessGroup.stop(pid: pid)
            ledgerTag?.ended(pid, reaped: reaped)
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
        if !reaped { await finish(.failed("\(worker)의 종료를 확인하지 못했어요.")) } // copy:prompt
        else if cancelling { await finish(.cancelled) }
        else if let result { await finish(.completed(result)) }
        else { await finish(.failed(failure ?? "\(worker)의 종료를 확인하지 못했어요.")) } // copy:prompt
    }

    private func abort(_ message: String) async {
        guard !finished else { return }
        failure = failure ?? message
        approvalDeadline?.cancel(); approvalDeadline = nil
        if pid != nil, leaderReaped == nil {
            stopGroup()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                await self?.checkStopped()
            }
        } else { await finish(.failed(failure!)) }
    }

    private func ended() async {
        streamEnded = true
        await completeIfReady()
    }

    private func exited(_ status: Int32?) async {
        _ = status
        stopGroup()
        await completeIfReady()
    }

    private func completeIfReady() async {
        guard !finished, streamEnded, let leaderReaped else { return }
        if !leaderReaped { await finish(.failed("\(worker)의 종료를 확인하지 못했어요.")) } // copy:prompt
        else if cancelling { await finish(.cancelled) }
        else if let failure { await finish(.failed(failure)) }
        else if let result { await finish(.completed(result)) }
        else { await finish(.failed("\(worker)이(가) 답변을 마치기 전에 끝났어요. 자동 재전송하지 않았습니다.")) } // copy:prompt
    }

    private func finish(_ event: ACPEvent) async {
        guard !finished else { return }
        finished = true
        deadline?.cancel(); deadline = nil
        approvalDeadline?.cancel(); approvalDeadline = nil; permission = nil
        try? input?.close(); input = nil
        await onEvent(event)
    }
}

struct ACPModelOffer {
    var names: [String] = []
    var current: String?
    private var configID: String?
    private var legacy = false

    init(_ result: [String: Any]) {
        if let option = (result["configOptions"] as? [[String: Any]])?.first(where: { $0["category"] as? String == "model" }),
           let id = option["id"] as? String {
            configID = id
            current = option["currentValue"] as? String
            let options = option["options"] as? [[String: Any]] ?? []
            names = options.flatMap { ($0["options"] as? [[String: Any]]) ?? [$0] }.compactMap { $0["value"] as? String }
        } else if let models = result["models"] as? [String: Any] {
            legacy = true
            current = models["currentModelId"] as? String
            names = (models["availableModels"] as? [[String: Any]] ?? []).compactMap { $0["modelId"] as? String }
        }
    }

    func change(to model: String, session: String) -> (method: String, params: [String: Any])? {
        if let configID { return ("session/set_config_option", ["sessionId": session, "configId": configID, "value": model]) }
        if legacy { return ("session/set_model", ["sessionId": session, "modelId": model]) }
        return nil
    }
}
