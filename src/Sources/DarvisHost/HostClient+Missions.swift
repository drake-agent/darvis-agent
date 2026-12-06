import Foundation
import AppKit
import DarvisCore

extension HostClient {
    public func prepareWorkPlan(_ goal: String) async throws -> WorkPlan {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        return try await WorkPlanner(generator: workTextGenerator).prepare(goal, codingAgent: ModelPreferences.current.coding)
    }

    var workTextGenerator: WorkTextGenerator { .codex(executable: codexExecutable, logDirectory: logDirectory) }

    func workPlanUpdated(_ record: TaskRecord, state: WorkPlanState) async throws {
        _ = try await store.updateWorkPlan(record.id, generation: record.generation, state: state)
        notifyChanged()
    }

    func startMission(_ record: TaskRecord) async throws {
        guard let goal = MissionCommand.parse(record.prompt) else { throw DarvisError.invalidRequest }
        guard let executable = codexExecutable else {
            throw DarvisError.unsupported("Codex 앱 없음 · Codex 설치·로그인 확인")
        }
        let portName = chromePortName
        let choose: @Sendable () async -> MissionBrowserChoice = missionBrowser ?? { await MissionBrowserChoice.choose(portName: portName) }
        let choice = await choose()
        var state = MissionState(goal: goal, browser: choice.mode)
        if choice.mode != "chrome" { state.addStep(.init(text: MissionBrowserChoice.publicFallbackStep)) }
        _ = try await store.update(record.id, generation: record.generation, status: .running,
                                   progress: choice.mode == "chrome" ? "Chrome 임무 창에서 시작해요" : "공개 웹에서 시작해요", mission: state)
        notifyChanged()
        let agent = MissionAgent(executable: executable, state: state, browser: choice.browser, budgets: missionBudgets,
                                 logDirectory: logDirectory, trace: record.id) { [weak self] state, progress in
            guard let self else { throw CancellationError() }
            try await self.missionUpdated(record, state: state, progress: progress)
        }
        missionAgents[record.id] = agent
        let browser = choice.browser
        Task { [weak self] in
            let outcome = await agent.run()
            await self?.finishMission(record, outcome: outcome, browser: browser)
        }
    }

    private func missionUpdated(_ record: TaskRecord, state: MissionState, progress: String?) async throws {
        do {
            _ = try await store.updateMission(record.id, generation: record.generation, progress: progress) { $0 = state }
            notifyChanged()
        } catch DarvisError.staleGeneration { throw CancellationError() }
        catch DarvisError.invalidTransition { throw CancellationError() }
        catch {
            persistenceFaults[record.id] = error.localizedDescription
            notifyChanged()
            throw error
        }
    }

    private func finishMission(_ record: TaskRecord, outcome: MissionOutcome, browser: any MissionBrowser) async {
        var release = "임무를 멈췄어요"
        do {
            if case .aborted = outcome {} else if (await store.get(record.id))?.mission?.needsPerson != nil {
                _ = try await store.updateMission(record.id, generation: record.generation, progress: nil) { $0.needsPerson = nil }
            }
            switch outcome {
            case .completed(let answer, let state):
                let result = ConversationPrompting.spoken(answer)
                let path: String?
                do { path = try writeMissionCSV(state, id: record.id).path } catch { path = nil }
                _ = try await store.updateMission(record.id, generation: record.generation, progress: "임무를 마쳤어요") { mission in
                    mission.csvPath = path
                    if path == nil { mission.addStep(.init(text: "CSV 파일을 저장하지 못했어요")) }
                }
                _ = try await store.update(record.id, generation: record.generation, status: .completed, progress: "임무를 마쳤어요",
                                           result: result, message: .init(role: .assistant, text: result))
                release = "임무 끝"
            case .cancelled:
                _ = try await store.update(record.id, generation: record.generation, status: .cancelled, progress: "임무를 멈췄어요",
                                           result: Self.missionStoppedResult)
            case .failed(let message, _):
                _ = try await store.update(record.id, generation: record.generation, status: .failed, progress: "임무를 끝내지 못했어요",
                                           error: message)
            case .aborted: break
            }
        } catch DarvisError.staleGeneration {
        } catch DarvisError.invalidTransition {
        } catch { persistenceFaults[record.id] = error.localizedDescription }
        notifyChanged()
        await browser.release(release)
        endMission(record)
    }

    func endMission(_ record: TaskRecord) {
        missionAgents.removeValue(forKey: record.id)
        missionShots.removeValue(forKey: record.id)
        missionShotStarted.removeValue(forKey: record.id)
        if activeMissionRequest == record.requestID { activeMissionRequest = nil }
    }

    private func liveChromeMission(_ id: UUID) async throws -> MissionAgent {
        guard let record = await store.get(id), record.kind == .mission else { throw DarvisError.unsupported("임무 없음") }
        guard record.status == .running, let agent = missionAgents[id], !(await agent.isFinished) else {
            throw DarvisError.unsupported("끝난 임무 · 창 보기 없음")
        }
        guard record.mission?.browser == "chrome" else { throw DarvisError.unsupported(MissionWindowShot.noWindow) }
        return agent
    }

    public func missionShot(_ id: UUID) async throws -> MissionShot {
        let agent = try await liveChromeMission(id)
        guard !(await agent.waitingForPerson) else { throw DarvisError.unsupported(MissionWindowShot.sensitive) }
        guard await agent.hasOpenedPage else { throw DarvisError.unsupported(MissionWindowShot.loading) }
        let now = Date()
        if let last = missionShots[id], now.timeIntervalSince(last.takenAt) < MissionShot.minimumInterval { return last }
        if let started = missionShotStarted[id], now.timeIntervalSince(started) < MissionShot.minimumInterval {
            if let last = missionShots[id] { return last }
            throw DarvisError.unsupported(MissionWindowShot.busy)
        }
        missionShotStarted[id] = now
        let picture = try await agent.browser.shot()
        guard picture.jpeg.count <= MissionShot.maximumJPEGBytes else { throw DarvisError.unsupported(MissionWindowShot.tooLarge) }
        guard picture.jpeg.starts(with: [0xFF, 0xD8]) else { throw DarvisError.unsupported(MissionWindowShot.failed) }
        guard (try? MissionURLPolicy.check(picture.url)) != nil else { throw DarvisError.unsupported(MissionWindowShot.restricted) }
        guard !(await agent.waitingForPerson) else { throw DarvisError.unsupported(MissionWindowShot.sensitive) }
        guard missionAgents[id] === agent, !(await agent.isFinished),
              let record = await store.get(id), record.status == .running else { throw DarvisError.unsupported("끝난 임무 · 창 보기 없음") }
        let shot = MissionShot(taskID: id, jpeg: picture.jpeg, takenAt: Date())
        missionShots[id] = shot
        return shot
    }

    public func missionFront(_ id: UUID) async throws {
        let agent = try await liveChromeMission(id)
        guard await agent.waitingForPerson else { throw DarvisError.unsupported(MissionAgent.notWaiting) }
        try await agent.browser.front()
        try await chromeActivation.activateBrowser()
    }

    public func missionResume(_ id: UUID) async throws {
        let agent = try await liveChromeMission(id)
        try await agent.resumeFromPerson()
        notifyChanged()
    }

    private func writeMissionCSV(_ state: MissionState, id: UUID) throws -> URL {
        let directory = logDirectory.appendingPathComponent("missions", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("\(id.uuidString).csv")
        try ProtectedFile.replace(file, with: Self.missionCSV(state), protectionClass: ProtectedFile.untilFirstUnlock)
        return file
    }

    package static func missionCSV(_ state: MissionState) -> Data {
        func field(_ text: String) -> String {
            var value = text
            if let first = value.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) { value = "'" + value }
            if value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
                value = "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return value
        }
        let lines = [state.columns + ["source"]] + state.rows.map { $0.cells + [$0.sourceURL] }
        let text = lines.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        return Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
    }

    func confirmConversation(_ approval: CodexApprovalRequest, record: TaskRecord) async throws -> ConversationConfirmation {
        guard approval.irreversible != nil else { return try await askConversation(approval, record: record) }
        let alexs = record.kind == .conversation && !withoutStandingRules.contains(record.id)
        let card: CodexApprovalRequest
        switch irreversible.prepare(approval, quote: alexs ? record.prompt : nil) {
        case .refuse(let earlier):
            irreversible.record(approval, conversation: record.id, outcome: .retryRefused, answer: .none)
            return earlier
        case .ask(let prepared): card = prepared
        }
        let decision: ConversationConfirmation
        do { decision = try await askConversation(card, record: record) }
        catch {
            guard error is CancellationError || Task.isCancelled else { throw error }
            irreversible.finish(card, conversation: record.id, outcome: .stopped, answer: .none)
            return .stopped
        }
        let spoken = conversationSpokenDecision.removeValue(forKey: record.id) == true
        let answer: IrreversibleGate.Answer = spoken ? .voice : .card
        switch decision {
        case .accepted:
            irreversible.finish(card, conversation: record.id, outcome: .allowed, answer: answer)
            if card.acceptsOnlyWholeDraft { wholeDraftAccepted[record.id, default: []].append(card.id) }
        case .declined: irreversible.finish(card, conversation: record.id, outcome: .declined, answer: answer)
        case .expired: irreversible.finish(card, conversation: record.id, outcome: .expired, answer: .none)
        case .stopped: irreversible.finish(card, conversation: record.id, outcome: .stopped, answer: .none)
        }
        return decision
    }

    func askConversation(_ approval: CodexApprovalRequest, record: TaskRecord) async throws -> ConversationConfirmation {
        try Task.checkCancellation()
        if let key = CallApproval.standingKey(approval), conversationStanding[record.id]?.contains(key) == true {
            workDecision(approval, decision: .acceptForSession, record: record.id)
            notifyChanged()
            return .accepted
        }
        guard conversations[record.id] != nil || (record.kind == .readChromeTab && reads[record.id] != nil),
              conversationApprovals[record.id] == nil, running[record.id]?.approvalGate == nil else {
            throw DarvisError.unsupported("다른 실행 확인을 기다리고 있어요. 먼저 결정한 뒤 다시 요청해 주세요.") // copy:prompt
        }
        let expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, approval.expiresAt.timeIntervalSinceNow))) } catch { return }
            await self?.expireConversationApproval(record.id, approvalID: approval.id)
        }
        defer { expiry.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                conversationApprovals[record.id] = (approval.id, continuation)
                withRunning(record.id) { $0.approvalGate = (approval.id, AppLaunchGate(trace: record.id)) }
                Task { await publishConversationApproval(approval, record: record) }
            }
        } onCancel: {
            Task { await self.settleConversationApproval(record.id, approvalID: approval.id, .failure(CancellationError())) }
        }
    }
    private func publishConversationApproval(_ approval: CodexApprovalRequest, record: TaskRecord) async {
        guard conversationApprovals[record.id]?.id == approval.id else { return }
        do { try await store.awaitApproval(record.id, generation: record.generation, approval: approval); notifyChanged() }
        catch {
            switch error {
            case DarvisError.staleGeneration, DarvisError.invalidTransition: break
            default: persistenceFaults[record.id] = error.localizedDescription
            }
            settleConversationApproval(record.id, approvalID: approval.id, .failure(error))
        }
    }
    private func expireConversationApproval(_ id: UUID, approvalID: UUID) async {
        guard conversationApprovals[id]?.id == approvalID, let gate = running[id]?.approvalGate, gate.id == approvalID, gate.gate.dispatch({}) else { return }
        if let recorded = await recordedConfirmation(id, approvalID: approvalID) {
            handOffConversationDecision(id, approvalID: approvalID, recorded, gate: gate.gate)
            return
        }
        do { try await store.resolveApproval(id, approvalID: approvalID); notifyChanged() }
        catch { persistenceFaults[id] = error.localizedDescription }
        if let recorded = await recordedConfirmation(id, approvalID: approvalID) {
            handOffConversationDecision(id, approvalID: approvalID, recorded, gate: gate.gate)
            return
        }
        settleConversationApproval(id, approvalID: approvalID, .success(.expired))
    }
    private func recordedConfirmation(_ id: UUID, approvalID: UUID) async -> CodexApprovalSubmission? {
        await store.get(id)?.approvalHistory?.last(where: { $0.submission.approvalID == approvalID && $0.automatic != true })?.submission
    }
    private func handOffConversationDecision(_ id: UUID, approvalID: UUID, _ submission: CodexApprovalSubmission, gate: AppLaunchGate) {
        guard !gate.isCancelled else {
            settleConversationApproval(id, approvalID: approvalID, .failure(CancellationError())); return
        }
        guard conversationApprovals[id]?.id == approvalID else { return }
        handedOffDecisions.insert(HandedOffDecision(task: id, approval: approvalID))
        gate.recordDispatch(submission, source: "conversation")
        settleConversationApproval(id, approvalID: approvalID, .success(submission.decision == .decline ? .declined : .accepted))
    }
    func noteConversationDecision(_ current: TaskRecord, submission: CodexApprovalSubmission) {
        if submission.decision == .acceptForSession, conversations[current.id] != nil,
           let approval = current.pendingApproval, let key = CallApproval.standingKey(approval) {
            conversationStanding[current.id, default: []].insert(key)
        }
        if let approval = current.pendingApproval { workDecision(approval, decision: submission.decision, record: current.id) }
    }
    func deliverConversationDecision(_ id: UUID, submission: CodexApprovalSubmission) -> Bool {
        let confirmation: ConversationConfirmation = submission.decision == .decline ? .declined : .accepted
        guard let pending = conversationApprovals[id], pending.id == submission.approvalID else { return true }
        guard let gate = running[id]?.approvalGate, gate.id == submission.approvalID else { return false }
        switch gate.gate.claim(recording: submission, source: "conversation") {
        case .cancelled: return false
        case .won, .alreadyDispatched:
            conversationSpokenDecision[id] = submission.spoken == true
            settleConversationApproval(id, approvalID: pending.id, .success(confirmation))
            return true
        }
    }
    package func setAfterApprovalClaimed(_ hook: (@Sendable () async -> Void)?) { afterApprovalClaimed = hook }
    package func expireConversationApprovalForTesting(_ id: UUID, approvalID: UUID) async {
        await expireConversationApproval(id, approvalID: approvalID)
    }
    package func conversationTaskLiveForTesting(_ id: UUID) -> Bool { running[id] != nil || conversations[id] != nil || reads[id] != nil }
    package func conversationStandingForTesting(_ id: UUID) -> Set<String> { conversationStanding[id] ?? [] }
    package func noteConversationDecisionForTesting(_ record: TaskRecord, submission: CodexApprovalSubmission) {
        noteConversationDecision(record, submission: submission)
    }
    package func approvalGateCountForTesting() -> Int { running.values.filter { $0.approvalGate != nil }.count }
    package func handleChromeForTesting(_ event: ChromeInteractionEvent, record: TaskRecord) async {
        await handleChrome(event, record: record)
    }
    func settleConversationApproval(_ id: UUID, approvalID: UUID, _ outcome: Result<ConversationConfirmation, Error>) {
        guard let pending = conversationApprovals[id], pending.id == approvalID else { return }
        conversationApprovals.removeValue(forKey: id)
        _ = dropGate(\.approvalGate, for: id, ifStill: approvalID)?.cancel()
        pending.continuation.resume(with: outcome)
    }
}
