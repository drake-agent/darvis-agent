import Foundation
import OSLog
import DarvisCore

extension DarvisViewModel {

    @discardableResult
    package func bargeIn() -> UUID? {
        guard isSpeaking else { return nil }
        let id = UUID()
        if let output = speechOutput, output.supportsDuck {
            if let earlier = duckedBargeIn { duckedBargeIns.remove(earlier) }
            duckedBargeIn = id
            duckedBargeIns.insert(id)
            output.setDucked(true)
            armBargeInHold(id)
            return id
        }
        return cut(id) ? id : nil
    }

    package func cutBargeIn(_ id: UUID) {
        guard duckedBargeIns.remove(id) != nil else { return }
        if duckedBargeIn == id { duckedBargeIn = nil }
        speechOutput?.setDucked(false)
        _ = cut(id)
    }

    private func cut(_ id: UUID) -> Bool {
        let answers = Set(queuedLines.map(\.answer)).union([spokenNow?.answer, playingAnswer].compactMap { $0 })
        let cut = Set(tasks.filter { answers.contains($0.id) }.map(\.id))
        stopPlayback()
        guard !cut.isEmpty else { return false }
        heldAnswers[id] = cut
        armBargeInHold(id)
        return true
    }

    private func armBargeInHold(_ id: UUID) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.bargeInHold)
            self?.settleBargeIn(id, words: false)
        }
    }

    package func settleBargeIn(_ id: UUID, words: Bool) {
        if duckedBargeIns.contains(id) {
            switch BargeInDuck.decide(voiced: 0, ended: true, words: words) {
            case .cut: cutBargeIn(id)
            case .resume, .duck:
                duckedBargeIns.remove(id)
                if duckedBargeIn == id { duckedBargeIn = nil; speechOutput?.setDucked(false) }
                return
            }
        }
        guard let cut = heldAnswers.removeValue(forKey: id) else { return }
        if words {
            for task in tasks where cut.contains(task.id) {
                voiceRequestIDs.remove(task.requestID)
                withdrawAcknowledgement(task.requestID)
                spokenPrefix.removeValue(forKey: task.id); spokenSource.removeValue(forKey: task.id)
                openings.removeValue(forKey: task.id); answerStarted.remove(task.requestID)
            }
            return
        }
        for task in tasks where cut.contains(task.id) && !isHeld(task.id) { observeResult(task) }
    }

    func isHeld(_ answer: UUID) -> Bool { heldAnswers.values.contains { $0.contains(answer) } }

    package static let bargeInHold: Duration = .seconds(90)

    package var pendingConversationApproval: TaskRecord? {
        tasks.last { $0.kind == .conversation && $0.status == .awaitingApproval && $0.pendingApproval != nil }
    }

    package nonisolated static func decision(for choice: Int, approval: CodexApprovalRequest) -> CodexApprovalDecision? {
        switch choice {
        case 1: return .accept
        case 2: return CallApproval.offersStanding(approval) ? .acceptForSession : nil
        case 3: return .decline
        default: return nil
        }
    }

    package func noteApprovalsShown(now: Date = Date()) {
        let pending = Set(tasks.compactMap { $0.status == .awaitingApproval ? $0.pendingApproval?.id : nil })
        for id in pending where approvalShownAt[id] == nil { approvalShownAt[id] = now }
        approvalShownAt = approvalShownAt.filter { pending.contains($0.key) || now.timeIntervalSince($0.value) < 600 }
    }

    package func sendHandsFree(_ text: String, heard: HandsFreeUtterance? = nil, shown: ShownApproval?) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isDemo else { return }
        let named = shown.flatMap { pair in tasks.first { $0.id == pair.taskID && $0.status == .awaitingApproval && $0.pendingApproval != nil } }
        if let task = named ?? pendingConversationApproval, let approval = task.pendingApproval {
            let pending = task.kind == .conversation ? ShownApproval(pendingOf: task) : nil
            let bound = pending != nil && shown == pending && (heard == nil || heard?.recordedPair == pending)
            let spoken = bound ? heard.map { SpokenApprovalGate.Spoken(approvalID: approval.id, voiced: $0.voiced) } : nil
            let verdict = bound ? SpokenApprovalGate.evaluate(words, approval: approval, spoken: spoken) : .notForThisApproval
            let standing = CallApproval.offersStanding(approval)
            switch verdict {
            case .decide(let answer):
                guard let decision = Self.decision(for: answer.choice, approval: approval) else {
                    showCallNotice("그 선택지는 이번엔 없어요 · 1 이번만 · 3 아니요")
                    return
                }
                if let followUp = answer.followUp { launchCallJob(followUp, heardAt: heard?.endedAt) }
                decideApproval(task: task, decision: decision, spoken: heard != nil)
            case .notForThisApproval:
                if SpokenApprovalAnswer.looksLikeAnswer(words) {
                    showCallNotice("확인 창이 뜬 뒤에 다시 말해 주세요")
                } else {
                    launchCallJob(words, heardAt: heard?.endedAt)
                }
            case .tooShort:
                showCallNotice("잘 못 들음 · 다시 말하기 또는 키 1·3")
            case .needsActionWord:
                showCallNotice(SpokenApprovalGate.actionWordLine)
            case .needsTap:
                showCallNotice(SpokenApprovalGate.tapLine)
            case .bareYes:
                showCallNotice(SpokenApprovalGate.bareYesLine)
            case .unclear:
                showCallNotice(standing ? SpokenApprovalGate.unclearLine + " · 계속 허용은 '두 번째'" : SpokenApprovalGate.unclearLine)
            }
            return
        }
        guard isTalkQuiet, !talk.isPending else { return }
        launchCallJob(words, heardAt: heard?.endedAt)
    }

    package func callLineNeedsRouting(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !CallMode.isOpenRequest(words) else { return false }
        let claimed = RequestRoute.first(words, among: [.workPlan, .agent, .textOnly, .appControl, .launchableApp, .mission,
                                                         .browser, .webRead, .research, .chromeTab, .coding])
        return claimed != nil && claimed != .textOnly
    }

    @discardableResult
    package func sendRoutedCallLine(_ text: String, heardAt: Date? = nil, brief: String? = nil) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isDemo, isTalkQuiet, !talk.isPending else { return false }
        guard !isBusy else { showCallNotice("앞 요청을 보내는 중이에요 · 잠시 뒤 다시 말해 주세요"); return false }
        guard !showCodexPrompt, !showWorkPlan else { showCallNotice("확인 창이 열려 있어요 · 닫은 뒤 다시 말해 주세요"); return false }
        stopPlayback()
        let panelDraft = draft, panelPictures = pendingAttachments
        draft = words
        pendingAttachments = []
        let timingID = UUID()
        if let heardAt { speechRelease = (timingID, Self.instant(heardAt)) }
        sendsCallLine = true
        callLineBrief = brief
        send(timingID: timingID, usesVoice: callResultToRealtime == nil)
        sendsCallLine = false
        callLineBrief = nil
        if codingPrompt.request?.requestID == timingID { callLinePromptRequest = timingID }
        draft = panelDraft
        pendingAttachments = panelPictures
        return true
    }

    private static func instant(_ date: Date) -> ContinuousClock.Instant {
        .now - .seconds(max(0, Date().timeIntervalSince(date)))
    }

    @discardableResult
    package func launchCallJob(_ text: String, heardAt: Date? = nil) -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isDemo else { return nil }
        do { return launchCallJob(draft: try prepareCallJob(text), heardAt: heardAt) }
        catch { showCallNotice(error.localizedDescription); return nil }
    }

    package func prepareCallJob(_ text: String) throws -> CallJobDraft {
        try prepareCallJob(text, selection: captureCallJobSelection(), addressedText: text)
    }

    package func captureCallJobSelection() -> CallJobSelection {
        CallJobSelection(catalog: callJobs.botCatalog, botID: selectedCallBotID, codingFolder: projectPath.isEmpty ? nil : projectPath)
    }

    package func prepareCallJob(_ text: String, selection: CallJobSelection, addressedText: String) throws -> CallJobDraft {
        let draft = try selection.prepare(text, addressedText: addressedText)
        try draft.validate(in: callJobs.botCatalog)
        return draft
    }

    @discardableResult
    package func launchCallJob(draft: CallJobDraft, heardAt: Date? = nil) -> String? {
        guard !callJobs.migrationDraining else {
            showCallNotice("작업 기록을 준비하고 있어요. 잠시 뒤 다시 요청해 주세요.")
            return nil
        }
        let words = draft.text
        guard !words.isEmpty, !isDemo else { return nil }
        let job: CallJob
        do { job = try callJobs.add(draft: draft, source: .userVoice) }
        catch { showCallNotice(error.localizedDescription); return nil }
        callInputs.insert(CallJobInput(text: words, source: .userVoice))
        if let heardAt { callJobHeard[job.id] = Self.instant(heardAt) }
        persistCallJob(job.id, phase: job.state == .running ? "start" : "queued")
        if let error = callJobs.persistenceError {
            showCallNotice(error)
            return job.state.isActive ? job.id : nil
        }
        if job.state == .running { dispatchCallJob(job.id) }
        return job.id
    }

    package func admitCallNewJob(_ send: CallVisibleSend, countdown: Bool, heardAt: Date?, say: (String) -> Void) -> CallIntake {
        let intake: CallIntake
        if let draft = send.draft {
            intake = countdown ? holdCallIntake(draft: draft, heardAt: heardAt) : launchCallIntake(draft: draft, heardAt: heardAt)
        } else {
            intake = CallIntake(jobID: nil, state: nil, line: Self.intakeRefused)
        }
        say(intake.line)
        return intake
    }

    package func holdCallIntake(draft: CallJobDraft, heardAt: Date?) -> CallIntake {
        dropHeldCallIntake()
        guard heldCallIntakeID == nil, let job = addCallIntake(draft, held: true, heardAt: heardAt) else {
            return CallIntake(jobID: nil, state: nil, line: Self.intakeRefused)
        }
        if job.held == true { heldCallIntakeID = job.id }
        return CallIntake(jobID: job.id, state: job.state, line: intakeLine(job, held: true))
    }

    package func launchCallIntake(draft: CallJobDraft, heardAt: Date?) -> CallIntake {
        guard callJobs.persistenceError == nil, let id = launchCallJob(draft: draft, heardAt: heardAt),
              !(callJobs.job(id).map(Self.lostOnSave) ?? true) else {
            return CallIntake(jobID: nil, state: nil, line: Self.intakeRefused)
        }
        let unproven = callJobs.persistenceError != nil
        let heldOnDisk = callJobs.holdUnproven(id)
        guard let job = callJobs.job(id) else { return CallIntake(jobID: nil, state: nil, line: Self.intakeRefused) }
        if unproven, job.state.isActive, !heldOnDisk {
            return CallIntake(jobID: id, state: job.state, line: "\(job.id)번 · 저장을 확인하지 못했어요 · 앱을 다시 열면 시작될 수 있어요") // copy:voice
        }
        return CallIntake(jobID: id, state: job.state, line: intakeLine(job, held: false))
    }

    package func takeHeldCallIntake() -> String? {
        defer { heldCallIntakeID = nil }
        return heldCallIntakeID
    }

    @discardableResult
    package func startHeldCallIntake(_ id: String) -> Bool {
        guard callJobs.persistenceError == nil, callJobs.job(id)?.held == true else { return false }
        if heldCallIntakeID == id { heldCallIntakeID = nil }
        guard callJobs.releaseHold(id) else {
            if let error = callJobs.persistenceError { showCallNotice(error) }
            return false
        }
        persistCallJob(id, phase: "queued")
        releaseNextJob()
        return true
    }

    @discardableResult
    package func amendHeldCallIntake(_ text: String) -> Bool {
        guard let id = heldCallIntakeID, callJobs.amendHeld(id, text: text) else {
            if let error = callJobs.persistenceError { showCallNotice(error) }
            return false
        }
        return true
    }

    package var heldCallIntake: String? { heldCallIntakeID }

    package func dropHeldCallIntake() {
        guard let id = heldCallIntakeID else { return }
        if callJobs.job(id)?.held == true { cancelCallJob(id) }
        if let job = callJobs.job(id), job.held == true, job.state.isActive { return }
        heldCallIntakeID = nil
    }

    private func addCallIntake(_ draft: CallJobDraft, held: Bool, heardAt: Date?) -> CallJob? {
        guard !isDemo, !draft.text.isEmpty, callJobs.persistenceError == nil, !callJobs.migrationDraining,
              let job = try? callJobs.add(draft: draft, source: .userVoice, held: held), !Self.lostOnSave(job) else { return nil }
        callInputs.insert(CallJobInput(text: draft.text, source: .userVoice))
        if let heardAt { callJobHeard[job.id] = Self.instant(heardAt) }
        return job
    }

    private static func lostOnSave(_ job: CallJob) -> Bool { job.state == .failed && job.interrupted }

    private func intakeLine(_ job: CallJob, held: Bool) -> String {
        if job.state == .failed { return job.summary ?? Self.intakeRefused }
        if callJobs.persistenceError != nil { return "\(job.id)번 · 저장을 확인하지 못해 멈췄어요" } // copy:voice
        let head = callJobs.isDurable ? "\(job.id)번 받았어요" : "\(job.id)번" // copy:voice
        let starts = held ? callJobs.wouldStart(job.id) : job.state == .running
        if !starts { return head + " · 앞 일이 끝나면 시작해요" } // copy:voice
        return head + (held ? " · 2초 뒤 시작해요" : " · 시작해요") // copy:voice
    }

    package static let intakeRefused = "보내지 않았어요 · 다시 말해 주세요" // copy:voice

    package func stopShortcut() {
        stopListening(reason: "stop shortcut")
        stopSpeaking()
        stopCallJobs()
        if busy == .sending, let request = pendingRequest {
            stoppedRequests.insert(request.requestID)
            withdrawAcknowledgement(request.requestID)
            voiceRequestIDs.remove(request.requestID)
            voiceTiming.end(request.requestID, .cancelled)
        }
        for task in tasks where [.conversation, .mission].contains(task.kind) && !task.status.isTerminal { cancel(task: task) }
    }

    #if os(macOS)
    package func stopCallCodingRecords(since: Date) {
        let counted = CallCanvasTopBarState.make(in: tasks, since: since, skipping: Set(callChatRecords.map(\.id)))
        let ids = Set(counted.items.filter { $0.coding && $0.status != .cancelling }.map(\.id))
        for task in tasks where ids.contains(task.id) && !task.status.isTerminal { cancel(task: task) }
    }
    #endif

    package func stopCallJobs() {
        let open = callJobs.jobs.filter { !$0.state.isTerminal || $0.interrupted }
        for job in open.filter({ $0.state == .queued }) + open.filter({ $0.state != .queued }) { cancelCallJob(job.id) }
    }

    package func cancelCallJob(_ id: String) {
        guard let job = callJobs.job(id), !job.state.isTerminal || job.interrupted else { return }
        callInputs.insert(CallJobInput(text: "멈춰", source: .stop))
        guard callJobs.markCancelled(id) else {
            if let error = callJobs.persistenceError { showCallNotice(error) }
            return
        }
        persistCallJob(id, phase: "cancelled")
        callJobTasks[id]?.cancel()
        callJobTasks[id] = nil
        if codingPromptCallJob?.id == id, !isSendingCodexPrompt { cancelCodexDraft() }
        if let taskID = job.taskID, let record = tasks.first(where: { $0.id == taskID }) {
            cancel(task: record)
        }
        releaseNextJob()
    }

    package func resumeCallJobs() {
        if callJobs.isDurable {
            if callJobs.jobs.contains(where: \.interrupted) { showCallNotice(SwarmStore.interruptedNotice) }
            for job in callJobs.jobs where job.held == true && job.state.isActive {
                cancelCallJob(job.id)
                if callJobs.job(job.id)?.state.isActive == true { return }
            }
            releaseNextJob()
            return
        }
        guard callJobs.persistenceError == nil, let rows = callJobLog?.unfinished(), !rows.isEmpty else { return }
        callJobs.restore(rows)
        if let first = callJobs.jobs.first(where: { $0.state == .queued }) {
            showCallNotice(CallJobJournal.resumeLine(first.id))
        }
        releaseNextJob()
    }

    @discardableResult
    package func noteCallSteer(_ id: String, _ text: String) -> String? {
        guard !callJobs.migrationDraining else {
            showCallNotice("작업 기록을 준비하고 있어요. 추가 지시는 잠시 뒤 보내 주세요.")
            return "작업 기록을 준비하는 중이라 \(id)번에 전하지 못했어요. 잠시 뒤 다시 보내 줘." // copy:prompt
        }
        guard let job = callJobs.job(id) else { return "\(id)번 일은 지금 진행 중이 아니에요." } // copy:prompt
        if callJobs.isDurable, SecretText.scrub(text) != text {
            showCallNotice("비밀 정보가 포함되어 작업을 보내지 않았어요.")
            return "비밀 정보가 들어 있어 \(id)번에 전하지 않았어요. 비밀 정보 없이 다시 말해 줘." // copy:prompt
        }
        let plan = callJobs.steerPlan(for: id)
        if (Self.correctionWaits(job) && plan != .turnSteer) || codingPromptCallJob?.id == id {
            showCallNotice(Self.correctionWaitLine(job.id))
            return "\(id)번이 아직 하는 중이라 전하지 못했어요. 끝난 뒤 다시 고쳐 말하거나 먼저 멈춰 줘." // copy:prompt
        }
        let committed = callJobs.noteSteer(id, text)
        if let error = callJobs.persistenceError {
            showCallNotice(error)
            if committed { return "\(id)번 지시는 저장됐지만 저장소 점검이 필요해 전하지 못했어요." } // copy:prompt
            return "작업 기록을 저장하지 못해 \(id)번에 전하지 못했어요." // copy:prompt
        }
        Task { @MainActor [weak self, openingID = job.openingID] in
            await self?.applyCallSteer(id, openingID: openingID, plan: plan)
        }
        return nil
    }

    private func applyCallSteer(_ id: String, openingID: UUID, plan: CallSteerPlan?) async {
        defer {
            if let error = callJobs.persistenceError { showCallNotice(error) }
        }
        guard callJobs.isCurrentOpening(id, openingID), callJobs.persistenceError == nil else { return }
        switch plan {
        case .turnSteer:
            guard callJobs.prepareLiveSteer(id: id, openingID: openingID) else { return }
            let text = callJobs.job(id)?.steerText ?? ""
            let steered: Bool
            if let steerLiveTurn, let taskID = callJobs.job(id)?.taskID {
                steered = await steerLiveTurn(text, taskID)
            } else {
                steered = false
            }
            guard callJobs.isCurrentOpening(id, openingID) else { return }
            let parent = callJobs.job(id).flatMap { $0.taskID ?? callJobs.researchContext(for: $0) }
            if !steered, let parent {
                await restartCallResearch(id, parent: parent)
            } else if !steered, callJobs.job(id)?.taskID == nil {
                if let job = callJobs.job(id), let correction = job.steerText {
                    callJobs.noteSteer(id, Self.amendedRequest(job.text, correction))
                    guard callJobs.persistenceError == nil else { return }
                }
                guard let handoff = callJobs.reopen(id) else { return }
                if !(await submitFreshCall(handoff)) {
                    failUnstartedCallJob(handoff)
                }
            }
        case .followUp(let parent):
            await restartCallResearch(id, parent: parent)
        case .coding:
            guard let handoff = callJobs.reopen(id) else { return }
            if !(await submitCodingCall(handoff)) {
                failUnstartedCallJob(handoff)
            }
        case .held, nil:
            break
        }
    }

    private func restartCallResearch(_ id: String, parent: UUID) async {
        if let job = callJobs.job(id), Self.correctionWaits(job) {
            showCallNotice(Self.correctionWaitLine(job.id))
            return
        }
        if let job = callJobs.job(id), let requestID = job.requestID, job.taskID == nil, let client {
            let opening = job.openingID
            let records: [TaskRecord]
            do { records = try await client.listTasks() } catch {
                showCallNotice("이전 요청 상태를 확인하지 못했어요 · 잠시 뒤 다시 말해 주세요")
                return
            }
            guard let now = callJobs.job(id), now.openingID == opening, now.requestID == requestID, now.taskID == nil else {
                showCallNotice(Self.correctionWaitLine(id))
                return
            }
            if records.contains(where: { $0.requestID == requestID && !$0.status.isTerminal }) {
                showCallNotice(Self.correctionWaitLine(job.id))
                return
            }
        }
        guard let handoff = callJobs.reopen(id, parent: parent) else { return }
        if !(await submitFreshCall(handoff)) {
            failUnstartedCallJob(handoff)
        }
    }

    package nonisolated static func correctionWaits(_ job: CallJob) -> Bool {
        (job.lane == .research || job.lane == .coding) && job.state.isActive && job.taskID != nil
    }

    package nonisolated static func amendedRequest(_ request: String, _ correction: String) -> String {
        "\(request)\n고쳐 말함: \(correction)"
    }

    package nonisolated static func correctionWaitLine(_ id: String) -> String {
        "\(id)번이 아직 하는 중이에요 · 끝난 뒤 다시 고쳐 말하거나 먼저 멈춰 주세요"
    }

    private func failUnstartedCallJob(_ handoff: SwarmHandoff) {
        let id = handoff.jobID
        guard callJobs.isCurrentOpening(id, handoff.openingID) else { return }
        if callJobs.job(id)?.state.isTerminal != true {
            callJobs.fail(id, "연결되지 않았어요")
            persistCallJob(id, phase: "failed")
            deliverCallResult(id)
        }
        releaseNextJob()
    }

    private func dispatchCallJob(_ id: String) {
        callJobTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let handoff = self.callJobs.handoff(for: id) else {
                if let error = self.callJobs.persistenceError { self.showCallNotice(error) }
                return
            }
            self.persistCallJob(id, phase: "start")
            let started: Bool
            switch handoff.plan {
            case .freshResearch, .followUpResearch:
                started = await self.submitFreshCall(handoff)
            case .coding:
                started = await self.submitCodingCall(handoff)
            }
            if !started {
                self.failUnstartedCallJob(handoff)
            }
        }
    }

    package func releaseNextJob() {
        guard isConnected else { return }
        while let id = callJobs.releaseNext() {
            dispatchCallJob(id)
        }
    }

    func persistCallJob(_ id: String, phase: String) {
        guard let job = callJobs.job(id) else { return }
        if let error = callJobs.persistenceError { showCallNotice(error); return }
        guard !callJobs.isDurable, callJobs.persistenceError == nil else { return }
        callJobLog?.save(CallJobCheckpoint(
            id: job.id,
            phase: phase,
            lane: job.lane,
            kind: job.kind,
            text: job.text,
            usesScreen: job.usesScreen,
            state: job.state,
            parentTaskID: job.lane == .research ? callJobs.researchContext(for: job) : nil
        ))
    }

    private func submitCodingCall(_ handoff: SwarmHandoff) async -> Bool {
        let id = handoff.jobID
        guard callJobs.isCurrentOpening(id, handoff.openingID) else { return true }
        guard isConnected, let client, !isDemo, let job = callJobs.job(id), job.state == .running else { return false }
        let correction = job.steerText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = correction.isEmpty ? job.text : Self.amendedRequest(job.text, correction)
        if let reason = openCodingPrompt(text, client: client, callJob: (id, handoff.openingID), folder: job.codingFolder) {
            endUnsentCodingCall((id, handoff.openingID), reason)
        }
        return true
    }

    func endUnsentCodingCall(_ callJob: (id: String, opening: UUID), _ reason: String) {
        guard callJobs.isCurrentOpening(callJob.id, callJob.opening), callJobs.job(callJob.id)?.state.isTerminal == false else { return }
        callJobs.fail(callJob.id, reason)
        persistCallJob(callJob.id, phase: "failed")
        deliverCallResult(callJob.id)
        releaseNextJob()
    }

    @discardableResult
    package func requestSpecialist(from id: String, opening: UUID, to: SwarmSpecialist, text: String, requestID: UUID) -> String? {
        guard let job = callJobs.requestSpecialist(from: id, opening: opening, to: to, text: text, codingFolder: projectPath, requestID: requestID),
              callJobs.persistenceError == nil else { return nil }
        if job.state == .running { dispatchCallJob(job.id) }
        return job.id
    }

    private func submitFreshCall(_ handoff: SwarmHandoff) async -> Bool {
        let id = handoff.jobID
        guard callJobs.isCurrentOpening(id, handoff.openingID) else { return true }
        guard !isDemo, callJobs.job(id)?.state == .running else { return false }
        guard client != nil else { return false }
        if !isConnected {
            guard await waitForCallConnection(id, opening: handoff.openingID) else {
                return !callJobs.isCurrentOpening(id, handoff.openingID) || callJobs.job(id)?.state != .running
            }
        }
        guard isConnected, let client, let job = callJobs.job(id), job.state == .running else { return false }
        let requestID = UUID()
        guard callJobs.prepareRequest(id: id, openingID: handoff.openingID, requestID: requestID) else { return false }
        CanvasDiagramBoard.shared.noteSent(requestID)
        voiceTiming.begin(requestID, since: callJobHeard.removeValue(forKey: id) ?? .now)
        let generation = connectionGeneration
        let steered = job.steerText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prompt = Self.botPrompt(for: job, text: steered.isEmpty ? job.text : steered)
        let timing = CommandTiming.shared.begin(.submission, requestID: requestID)
        defer { timing.finish(.abandoned) }
        let request = Self.conversationRequest(for: job, text: steered.isEmpty ? job.text : steered, requestID: requestID,
                                               namespace: callJobs.namespace)
        var attempt = 0
        var lastError: Error?
        while true {
            attempt += 1
            do {
                let record: TaskRecord
                if case .followUpResearch(let parent) = handoff.plan {
                    record = try await client.followUp(parent, text: prompt, requestID: requestID, spoken: true)
                } else {
                    record = try await client.submit(request)
                }
                timing.finish(.succeeded)
                guard callJobs.isCurrentOpening(id, handoff.openingID) else {
                    _ = try? await client.cancel(record.id)
                    return true
                }
                guard generation == connectionGeneration, callJobs.isCurrentOpening(id, handoff.openingID) else { return true }
                if callJobs.job(id)?.state == .cancelled {
                    _ = try? await client.cancel(record.id)
                    refresh()
                    return true
                }
                callJobs.bind(id: id, taskID: record.id, requestID: record.requestID, openingID: handoff.openingID)
                upsertTask(record)
                refresh()
                return true
            } catch is CancellationError {
                timing.finish(.cancelled)
                voiceTiming.end(requestID, .cancelled)
                guard generation == connectionGeneration, callJobs.isCurrentOpening(id, handoff.openingID) else { return true }
                if callJobs.job(id)?.state.isTerminal != true {
                    callJobs.markCancelled(id)
                    persistCallJob(id, phase: "cancelled")
                }
                releaseNextJob()
                return true
            } catch {
                lastError = error
                if generation == connectionGeneration,
                   let record = try? await client.listTasks().first(where: { $0.requestID == requestID }) {
                    timing.finish(.failed)
                    voiceTiming.end(requestID, .failed)
                    guard generation == connectionGeneration else { return true }
                    guard callJobs.isCurrentOpening(id, handoff.openingID), callJobs.job(id)?.state != .cancelled else {
                        if !record.status.isTerminal { _ = try? await client.cancel(record.id) }
                        refresh()
                        return true
                    }
                    callJobs.bind(id: id, taskID: record.id, requestID: record.requestID, openingID: handoff.openingID)
                    upsertTask(record)
                    refresh()
                    return true
                }
                guard generation == connectionGeneration, callJobs.isCurrentOpening(id, handoff.openingID) else { return true }
                if callJobs.job(id)?.state == .cancelled {
                    timing.finish(.failed)
                    voiceTiming.end(requestID, .failed)
                    releaseNextJob()
                    return true
                }
            }
            switch CallSubmitRetry.next(afterAttempt: attempt, connected: isConnected) {
            case .retry(let delay):
                callSubmitLog?("retry", "\(id) \(attempt)")
                try? await Task.sleep(for: .milliseconds(Int(delay * 1000 * callSubmitDelayScale)))
                guard generation == connectionGeneration, callJobs.isCurrentOpening(id, handoff.openingID),
                      callJobs.job(id)?.state == .running else { voiceTiming.end(requestID, .cancelled); return true }
                continue
            case .park:
                callSubmitLog?("park", id)
                if await waitForCallConnection(id, opening: handoff.openingID), generation == connectionGeneration {
                    attempt = CallSubmitRetry.delays.count
                    continue
                }
                guard generation == connectionGeneration, callJobs.isCurrentOpening(id, handoff.openingID),
                      callJobs.job(id)?.state == .running else { voiceTiming.end(requestID, .cancelled); return true }
            case .fail:
                break
            }
            timing.finish(.failed)
            voiceTiming.end(requestID, .failed)
            callJobs.fail(id, lastError?.localizedDescription ?? Self.offlineNotice)
            persistCallJob(id, phase: "failed")
            deliverCallResult(id)
            releaseNextJob()
            return true
        }
    }

    private func waitForCallConnection(_ id: String, opening: UUID) async -> Bool {
        if isConnected, client != nil { return true }
        showCallNotice(Self.offlineNotice)
        let deadline = Deadline(seconds: callParkLimit)
        while !deadline.expired {
            try? await Task.sleep(for: .milliseconds(Int(500 * callSubmitDelayScale)))
            if Task.isCancelled { return false }
            guard callJobs.isCurrentOpening(id, opening), callJobs.job(id)?.state == .running else { return false }
            if isConnected, client != nil { return true }
        }
        return false
    }

    package static let offlineNotice = "끊김 · 연결되면 보냄"

    package static func botPrompt(for job: CallJob, text: String) -> String {
        guard let assignment = job.botAssignment, assignment.hasUserContext, FastIntent.match(text) == nil else { return text }
        return assignment.promptContext + "\n\n사용자 요청:\n" + text // copy:prompt
    }

    package static func conversationRequest(for job: CallJob, text: String, requestID: UUID, namespace: UUID?) -> TaskRequest {
        var request = TaskRequest(requestID: requestID, kind: .conversation, prompt: botPrompt(for: job, text: text), target: "Darvis")
        request.spoken = true
        if let namespace, let assignment = job.botAssignment {
            request.botReference = BotReference(namespace: namespace, botID: assignment.botID)
        }
        request.botContext = botContext(for: job, text: text)
        return request
    }

    package static func botContext(for job: CallJob, text: String) -> String? {
        guard let assignment = job.botAssignment, assignment.hasUserContext, FastIntent.match(text) != nil else { return nil }
        return assignment.promptContext
    }

    package func beginCall() {
        callLive = true
        didWrapUp = false
    }

    package func endCall() {
        callLive = false
        deferredNotices.removeAll { $0.call }
        callNotice = nil
        moveCallRequestsAfterCall()
        wrapUpUndelivered()
    }

    func noteCallRequest(_ requestID: UUID) {
        if callLive { callRequestIDs.insert(requestID) }
    }

    func forgetCallRequest(_ requestID: UUID) {
        callRequestIDs.remove(requestID)
        afterCallRequestIDs.remove(requestID)
    }

    private func moveCallRequestsAfterCall() {
        let recorded = callRequestIDs
        callRequestIDs = []
        for requestID in recorded {
            if let task = tasks.last(where: { $0.requestID == requestID }), task.status.isTerminal { continue }
            afterCallRequestIDs.insert(requestID)
            voiceRequestIDs.remove(requestID)
            withdrawAcknowledgement(requestID)
        }
    }

    func reportAfterCallWork() {
        guard !afterCallRequestIDs.isEmpty else { return }
        for task in tasks where task.status.isTerminal && afterCallRequestIDs.contains(task.requestID) {
            afterCallRequestIDs.remove(task.requestID)
            guard task.status == .completed || task.status == .failed else { continue }
            let line = AfterCallReport.line(title: task.title, completed: task.status == .completed)
            let row = TaskRecord(id: UUID(), requestID: UUID(), kind: .conversation, title: line, prompt: "", target: "Darvis",
                                 status: .completed, result: line)
            let follows = panelSelectedTaskID.map { selected in selected == task.id || !tasks.contains { $0.id == selected } } ?? true
            callChatRecords.append(row)
            tasks.append(row)
            if follows { viewTask(row.id) }
        }
    }

    @discardableResult
    package func wrapUpUndelivered() -> [String]? {
        if didWrapUp { return nil }
        didWrapUp = true
        let pending = CallJobWrap.pending(callJobs.jobs)
        let lines = CallJobWrap.lines(from: pending)
        guard !lines.isEmpty else { return [] }
        var saved: [CallJob] = []
        var unsaved = false
        for job in pending {
            guard callJobs.markDelivered(job.id) else { unsaved = true; break }
            saved.append(job)
            pinCallChat(job, text: job.result ?? job.summary ?? job.text)
        }
        if unsaved, callJobs.persistenceError == nil { didWrapUp = false }
        guard !saved.isEmpty else { return nil }
        let shown = unsaved ? CallJobWrap.lines(from: saved) : lines
        showCallNotice(shown.joined(separator: " · "))
        if CallSpeakRouter.wrap().contains(.push) {
            pushCallUpdate?(CallJobPush.phoneSafe(jobID: "", result: saved.first?.result), .done)
        }
        return shown
    }

    package static func phoneDecisionLine(jobID: String) -> String { SecretText.redact("\(jobID)번 확인이 필요해요").text }

    func deliverCallResult(_ id: String) {
        guard callJobs.persistenceError == nil, let job = callJobs.job(id), CallJobDelivery.shouldSend(job) else { return }
        let markedFirst = callResultToRealtime != nil && callJobs.migrationDraining
        if markedFirst, !noteCallSpoken(id, state: job.state) { return }
        let heardSaved = markedFirst && job.state != .needsApproval
        if let callResultToRealtime, callResultToRealtime(job, job.result ?? job.summary ?? job.text) {
            guard noteCallSpoken(id, state: job.state) else { return }
            if job.state != .needsApproval { pinCallChat(job, text: job.result ?? job.summary ?? job.text) }
            return
        }
        let kind = CallJobDelivery.kind(for: job.state) ?? .progress
        let voiceOn = voiceRepliesEnabled || phoneCallOpen
        let channel = CallSpeakRouter.route(
            kind: kind,
            live: callLive,
            listening: isListening,
            voiceOn: voiceOn
        )
        let source = job.result ?? job.summary ?? job.text
        let report = CallJobReport.make(id: job.id, text: source, artifact: job.detailArtifact)
        switch channel {
        case .push:
            callJobs.markPushed(id, state: job.state)
            guard callJobs.persistenceError == nil || heardSaved else { return }
            if job.state == .needsApproval { pushCallUpdate?(Self.phoneDecisionLine(jobID: job.id), .decision) }
            else { pushCallUpdate?(CallJobPush.phoneSafe(jobID: job.id, result: job.result), .done) }
        case .silent:
            _ = noteCallSpoken(id, state: job.state)
        case .voice:
            guard noteCallSpoken(id, state: job.state) else { return }
            pinCallChat(job, text: source)
            speakNotice(Self.callSpokenOpening(job: job, source: source, kind: kind), answer: job.taskID, call: true)
        case .notch:
            guard noteCallSpoken(id, state: job.state) else { return }
            pinCallChat(job, text: source)
            let line = report.notchLines.joined(separator: " · ")
            if !line.isEmpty { showCallNotice(line) }
            if CallSpeakRouter.speaksAfterRelease(kind: kind, live: callLive, listening: isListening, voiceOn: voiceOn) {
                speakNotice(Self.callSpokenOpening(job: job, source: source, kind: kind), answer: job.taskID, call: true)
            }
        }
    }

    package nonisolated static func callSpokenOpening(job: CallJob, source: String, kind: CallUpdateKind) -> String {
        let opening = SpokenOpening.opening(of: source)
        if !opening.isEmpty { return opening }
        switch kind {
        case .failure: return "\(job.id)번은 잘 안 됐어요." // copy:voice
        case .decision: return "\(job.id)번 확인이 필요해요." // copy:voice
        case .result, .progress: return "\(job.id)번 끝났어요." // copy:voice
        }
    }

    private func noteCallSpoken(_ id: String, state: CallJobState) -> Bool {
        if state == .needsApproval {
            callJobs.markDecisionNotified(id)
            return callJobs.persistenceError == nil
        }
        return callJobs.markDelivered(id)
    }

    private func pinCallChat(_ job: CallJob, text: String) {
        let record = TaskRecord(
            id: UUID(),
            requestID: UUID(),
            kind: .conversation,
            title: "\(job.id)번",
            prompt: job.text,
            target: "Darvis",
            status: .completed,
            result: text
        )
        callChatRecords.append(record)
        tasks.append(record)
    }

    package func showCallNotice(_ line: String) {
        showTimed(line, in: \.callNotice, clearedBy: \.callNoticeClear, after: .seconds(5))
    }
}

package struct CallIntake: Equatable, Sendable {
    package let jobID: String?
    package let state: CallJobState?
    package let line: String
}
