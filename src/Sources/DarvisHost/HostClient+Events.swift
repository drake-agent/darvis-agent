import Foundation
import AppKit
import DarvisCore

extension HostClient {
    func endAgentSession(_ id: UUID) {
        let ended = running.removeValue(forKey: id)
        sessionFileGrants.removeValue(forKey: id)
        if let mark = stoppedRuns[id], let run = ended?.claude.map({ $0 as AnyObject }) ?? ended?.codex.map({ $0 as AnyObject })
            ?? ended?.acp.map({ $0 as AnyObject }), mark === run {
            stoppedRuns.removeValue(forKey: id)
        }
        _ = ended?.inputGate?.gate.cancel()
        _ = ended?.approvalGate?.gate.cancel()
        closeSteps(id)
        finishInstructionWatch(id)
    }
    func answerAgentApproval(_ approval: CodexApprovalRequest, record: TaskRecord,
                             session: () -> (id: ObjectIdentifier, decide: (CodexApprovalSubmission, AppLaunchGate) async throws -> Void)?) async throws {
        defer { TimingFaults.shared.note("host.approval.answered", approval.id) }
        let rulesOff = withoutStandingRules.contains(record.id)
        let runBefore = session()?.id
        var ruleMatches = false
        if !rulesOff, let rules, let project = record.projectPath {
            ruleMatches = await rules.matches(approval, project: project)
            if let hold = TimingFaults.shared.hold("host.rules.matched") { await hold(approval.id) }
        }
        guard let live = session(), live.id == runBefore, stoppedRuns[record.id].map(ObjectIdentifier.init) != live.id else { return }
        let answer = StandingApproval.answer(for: approval, ruleMatches: ruleMatches, standingRulesOff: rulesOff,
                                             taskGrant: sessionFileGrants[record.id] == live.id)
        if let recorded = answer.recorded {
            let gate = AppLaunchGate(trace: record.id)
            withRunning(record.id) { $0.approvalGate = (approval.id, gate) }
            defer { dropGate(\.approvalGate, for: record.id, ifStill: approval.id) }
            let submission = CodexApprovalSubmission(approval: approval, decision: .accept)
            try await live.decide(submission, gate)
            try await store.recordAutomaticApproval(record.id, generation: record.generation, approval: approval,
                dispatched: submission, note: recorded.note, basis: recorded.basis)
            notifyChanged(); return
        }
        let gate = AppLaunchGate(trace: record.id)
        withRunning(record.id) { $0.approvalGate = (approval.id, gate) }
        do { try await store.awaitApproval(record.id, generation: record.generation, approval: approval) }
        catch DarvisError.invalidTransition { try await denyUnshown(approval, record: record, gate: gate, decide: live.decide) }
    }

    func denyUnshown(_ approval: CodexApprovalRequest, record: TaskRecord, gate: AppLaunchGate,
                     decide: (CodexApprovalSubmission, AppLaunchGate) async throws -> Void) async throws {
        defer { dropGate(\.approvalGate, for: record.id, ifStill: approval.id) }
        TimingFaults.shared.note("host.approval.unshown", approval.id)
        let submission = CodexApprovalSubmission(approval: approval, decision: .decline)
        try await decide(submission, gate)
        try? await store.recordAutomaticApproval(record.id, generation: record.generation, approval: approval,
                                                 dispatched: submission, note: Self.unshownDenied, basis: nil)
        notifyChanged()
    }
    static let unshownDenied = "확인 카드를 띄우지 못해 거절했어요."

    @discardableResult
    func withRunning<Result>(_ id: UUID, _ change: (inout RunningTask) -> Result) -> Result {
        var task = running[id] ?? RunningTask()
        let result = change(&task)
        running[id] = task.isEmpty ? nil : task
        return result
    }
    @discardableResult
    func dropGate(_ gate: WritableKeyPath<RunningTask, RunningTask.Gate?>, for id: UUID, ifStill gateID: UUID) -> AppLaunchGate? {
        guard running[id]?[keyPath: gate]?.id == gateID else { return nil }
        return withRunning(id) { $0[keyPath: gate].take() }?.gate
    }
    func handleChrome(_ event: ChromeInteractionEvent, record: TaskRecord) async {
        migrationCallbacks += 1
        defer { migrationCallbacks -= 1 }
        let terminal: Bool
        switch event { case .needsApproval, .waitingOnMac: terminal = false; default: terminal = true }
        defer { if terminal { endAgentSession(record.id) } }
        guard let current = await store.get(record.id), !current.status.isTerminal else { return }
        do {
            switch event {
            case .needsApproval(let approval):
                withRunning(record.id) { $0.approvalGate = (approval.id, AppLaunchGate(trace: record.id)) }
                try await store.awaitApproval(record.id, generation: record.generation, approval: approval)
            case .waitingOnMac(let host):
                _ = try await store.update(record.id, generation: record.generation, status: .running, progress: SecureForm.waitingProgress(host: host))
            case .completed(let text):
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .completed, result: text)
            case .cancelled:
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .cancelled,
                    result: "다음 동작을 중단했어요. 이미 전달된 클릭·입력은 되돌리지 않았습니다.")
            case .failed(let message):
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .failed, error: message)
            }
        } catch {
            persistenceFaults[record.id] = error.localizedDescription
            if case .needsApproval(let approval) = event { _ = dropGate(\.approvalGate, for: record.id, ifStill: approval.id)?.cancel() }
            await withRunning(record.id) { $0.chrome.take() }?.cancel()
        }
    }
    func handleClaude(_ event: ClaudeEvent, record: TaskRecord) async {
        migrationCallbacks += 1
        defer { migrationCallbacks -= 1 }
        let terminal: Bool
        switch event { case .completed, .failed, .cancelled: terminal = true; default: terminal = false }
        if terminal, migrationDraining, let session = running[record.id]?.claude, !(await session.migrationProcessExited()) {
            persistenceFaults[record.id] = Self.migrationExitUnconfirmed
        }
        defer {
            if terminal {
                endAgentSession(record.id)
                migrationCallbacks += 1
                Task {
                    await self.keepGoing(after: record.id, generation: record.generation)
                    await self.crossReviewAfter(record.id)
                    await self.migrationCallbackFinished()
                }
            }
        }
        guard let current = await store.get(record.id), !current.status.isTerminal else { return }
        let receipt = terminal ? await captureWorkReceipt(current) : nil
        do {
            switch event {
            case .started(let session):
                let model = await running[record.id]?.claude?.reportedModel
                _ = try await store.update(record.id, generation: record.generation, status: .running,
                                           progress: record.agentConversation == true ? "Claude가 답변을 시작했어요" : "Claude Code가 작업을 시작했어요", threadID: session,
                                           provider: Self.accepted(current.provider, model: model))
            case .text:
                guard current.pendingApproval == nil else { return }
                let writing = "Claude Code가 답변을 작성하고 있어요"
                if current.status == .running, current.progress == writing {
                    withRunning(record.id) { $0.unpersistedTextTime = Date() }
                } else {
                    _ = try await store.update(record.id, generation: record.generation, status: .running, progress: writing)
                }
                notifyChanged()
            case .activity(let text):
                withRunning(record.id) { $0.activity = text }
                if current.status == .running && current.progress != text {
                    _ = try await store.update(record.id, generation: record.generation, status: .running, progress: text)
                }
                notifyChanged()
            case .step(let step):
                appendStep(step, to: record.id, logs: WorkReceipt.qualifies(record))
                notifyChanged()
            case .stepFinished(let callID, let failed):
                finishStep(callID, failed: failed, in: record.id)
                notifyChanged()
            case .plan(let plan): setPlan(plan, for: record.id)
            case .narration(let sentence): setNarration(sentence, for: record.id)
            case .steerSettled(let note, let failure):
                try? await store.finishSteer(record.id, noteID: note, failure: failure)
                notifyChanged()
            case .needsApproval(let approval):
                try await answerAgentApproval(approval, record: record) {
                    guard let session = running[record.id]?.claude else { return nil }
                    return (ObjectIdentifier(session), { try await session.decideApproval($0, gate: $1) })
                }
            case .approvalResolved(let approvalID):
                _ = dropGate(\.approvalGate, for: record.id, ifStill: approvalID)?.cancel()
                if let hold = TimingFaults.shared.hold("host.approval.resolve") { await hold(approvalID) }
                try await store.resolveApproval(record.id, approvalID: approvalID)
            case .completed(let raw):
                let (text, outcome) = Self.readOutcome(raw, record: record)
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .completed, result: text, plan: livePlans[record.id],
                                                    narration: liveNarrations[record.id], outcome: outcome, receipt: receipt?.pair)
                await finishCodeTrace(record, text: text)
            case .cancelled:
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .cancelled, plan: livePlans[record.id], narration: liveNarrations[record.id], receipt: receipt?.pair)
            case .failed(let message):
                let unconfirmed = await running[record.id]?.claude?.startUnconfirmed == true
                let limitReset = await running[record.id]?.claude?.usageLimitResetAt
                _ = try await store.finishExecution(record.id, generation: record.generation, status: unconfirmed ? .unknown : .failed,
                                                    error: unconfirmed ? ProviderRun.unconfirmedStart + "\n" + message : message,
                                                    plan: livePlans[record.id], narration: liveNarrations[record.id], receipt: receipt?.pair,
                                                    usageLimitResetAt: limitReset)
            }
            if terminal { await saveWorkReceipt(record.id, receipt) }
        } catch DarvisError.staleGeneration { }
        catch DarvisError.approvalLapsed { }
        catch DarvisError.invalidTransition { }
        catch {
            persistenceFaults[record.id] = error.localizedDescription
            if let session = withRunning(record.id, { $0.claude.take() }) { await session.cancel() }
        }
    }
    static let migrationExitUnconfirmed = "실행기의 종료를 확인하지 못해 자료 이행을 중단했어요."
    static func accepted(_ run: ProviderRun?, model: String?) -> ProviderRun {
        ProviderRun(executablePath: run?.executablePath, model: model ?? run?.model, acceptedAt: Date())
    }

    func handle(_ event: CodexEvent, record: TaskRecord) async {
        migrationCallbacks += 1
        defer { migrationCallbacks -= 1 }
        let terminal: Bool
        switch event { case .completed, .interrupted, .failed: terminal = true; default: terminal = false }
        if terminal, migrationDraining, let session = running[record.id]?.codex, !(await session.migrationProcessExited()) {
            persistenceFaults[record.id] = Self.migrationExitUnconfirmed
        }
        defer {
            if terminal {
                endAgentSession(record.id)
                migrationCallbacks += 1
                Task {
                    await self.deliverSteerAfter()
                    await self.keepGoing(after: record.id, generation: record.generation)
                    await self.crossReviewAfter(record.id)
                    await self.migrationCallbackFinished()
                }
            }
        }
        guard let current = await store.get(record.id), !current.status.isTerminal else { return }
        let receipt = terminal ? await captureWorkReceipt(current) : nil
        do {
            switch event {
            case .started(let thread, let turn):
                let model = await running[record.id]?.codex?.reportedModel
                _ = try await store.update(record.id, generation: record.generation, status: .running, progress: record.agentConversation == true ? "Codex가 답변을 시작했어요" : "Codex가 작업을 시작했어요", threadID: thread, turnID: turn,
                                           provider: Self.accepted(current.provider, model: model))
            case .text(let piece):
                let full = (running[record.id]?.partialResult ?? "") + piece
                showCodexPreview(full, id: record.id)
            case .activity(let text):
                withRunning(record.id) { $0.activity = text }
                if current.status == .running && current.progress != text {
                    _ = try await store.update(record.id, generation: record.generation, status: .running, progress: text)
                }
                notifyChanged()
            case .step(let step):
                appendStep(step, to: record.id, logs: WorkReceipt.qualifies(record))
                notifyChanged()
            case .stepFinished(let callID, let failed):
                finishStep(callID, failed: failed, in: record.id)
                notifyChanged()
            case .plan(let plan): setPlan(plan, for: record.id)
            case .narration(let sentence): setNarration(sentence, for: record.id)
            case .automaticApproval(let approval, let note):
                try await store.recordAutomaticApproval(record.id, generation: record.generation, approval: approval,
                    decision: .decline, note: note, basis: .agent)
                notifyChanged()
            case .needsApproval(let approval):
                if let delay = TimingFaults.shared.delay("host.approval.await", task: record.id) { try? await Task.sleep(for: delay) }
                try await answerAgentApproval(approval, record: record) {
                    guard let session = running[record.id]?.codex else { return nil }
                    return (ObjectIdentifier(session), { try await session.decideApproval($0, gate: $1) })
                }
            case .approvalResolved(let approvalID):
                if let delay = TimingFaults.shared.delay("host.approval.resolve", task: record.id) { try? await Task.sleep(for: delay) }
                _ = dropGate(\.approvalGate, for: record.id, ifStill: approvalID)?.cancel()
                try await store.resolveApproval(record.id, approvalID: approvalID)
                TimingFaults.shared.note("host.approval.resolved", approvalID)
            case .needsInput(let input):
                withRunning(record.id) { $0.inputGate = (input.id, AppLaunchGate()) }
                try await store.awaitInput(record.id, generation: record.generation, input: input)
            case .inputResolved(let inputID):
                _ = dropGate(\.inputGate, for: record.id, ifStill: inputID)?.cancel()
                try await store.resolveInput(record.id, inputID: inputID)
            case .completed(let raw):
                let (text, outcome) = Self.readOutcome(raw, record: record)
                let completed = try await store.finishExecution(record.id, generation: record.generation, status: .completed, result: text, plan: livePlans[record.id],
                                                                narration: liveNarrations[record.id], outcome: outcome, receipt: receipt?.pair)
                await finishCodeTrace(record, text: text)
                if completed.codexPrompt != nil && completed.agentConversation != true { await startSummary(completed, text: text) }
            case .interrupted:
                _ = try await store.finishExecution(record.id, generation: record.generation, status: .cancelled, plan: livePlans[record.id], narration: liveNarrations[record.id], receipt: receipt?.pair)
            case .failed(let message):
                let unconfirmed = await running[record.id]?.codex?.startUnconfirmed == true
                let limitReset = await running[record.id]?.codex?.usageLimitResetAt
                _ = try await store.finishExecution(record.id, generation: record.generation,
                                                    status: (record.agentConversation == true || message == SecretText.codingRefusal) && !unconfirmed ? .failed : .unknown,
                                                    error: unconfirmed ? ProviderRun.unconfirmedStart + "\n" + message : message,
                                                    plan: livePlans[record.id], narration: liveNarrations[record.id], receipt: receipt?.pair,
                                                    usageLimitResetAt: limitReset)
            }
            if terminal { await saveWorkReceipt(record.id, receipt) }
        } catch DarvisError.staleGeneration {
        } catch DarvisError.invalidTransition {
        } catch {
            persistenceFaults[record.id] = error.localizedDescription
            if let session = withRunning(record.id, { $0.codex.take() }) { await session.cancel() }
        }
    }
}

struct RunningTask {
    typealias Gate = (id: UUID, gate: AppLaunchGate)
    var codex: CodexSession?
    var claude: ClaudeSession?
    var chrome: ChromeInteractionSession?
    var acp: ACPSession?
    var approvalGate: Gate?
    var inputGate: Gate?
    var partialResult: String?
    var activity: String?
    var unpersistedTextTime: Date?
    var isEmpty: Bool {
        codex == nil && claude == nil && chrome == nil && acp == nil && approvalGate == nil && inputGate == nil && partialResult == nil && activity == nil
            && unpersistedTextTime == nil
    }
}

extension HostClient {
    package static func readOutcome(_ text: String, record: TaskRecord) -> (text: String, outcome: AgentOutcome?) {
        guard record.agentConversation != true else { return (text, nil) }
        let read = AgentOutcome.read(text)
        return (read.text, read.outcome)
    }
}
