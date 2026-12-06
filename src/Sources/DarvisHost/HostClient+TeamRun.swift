import Foundation
import DarvisCore

extension HostClient {
    var teamRunOn: Bool { teamRunEnabled?() ?? false }

    func holdForAttack(_ record: TaskRecord) async -> Bool {
        guard let current = await store.get(record.id), current.status == .queued, current.generation == record.generation,
              TeamRun.attackQualifies(current) else { return false }
        switch current.teamRun?.attack {
        case nil:
            guard teamRunOn, Attention.riskRule(project: current.projectPath) != .none else { return false }
            let agent = CrossReview.reviewer(of: current.kind)
            let executable = agent == .claude ? claudeExecutable : codexExecutable
            let prompt = TeamRun.attackPrompt(build: current)
            var reason: String?
            if executable.map({ !FileManager.default.isExecutableFile(atPath: $0.path) }) ?? true { reason = TeamRun.Reason.agentMissing(agent) }
            else if let limit = usageSkipReason(for: agent) { reason = TeamRun.Reason.usageLimit(limit) }
            else if SecretText.refusesCodingSend(prompt) { reason = TeamRun.Reason.secret }
            do {
                if let reason {
                    if try await store.markTeamRun(current.id, step: .attack, expected: nil, to: .failed, reason: reason) != nil { notifyChanged() }
                    return false
                }
                guard try await store.markTeamRun(current.id, step: .attack, expected: nil, to: .pending) != nil else { return false }
                notifyChanged()
            } catch { persistenceFaults[current.id] = error.localizedDescription; return false }
            return await submitAttack(current, prompt: prompt)
        case .pending?:
            if let attack = await store.teamTask(of: current.id, step: .attack) {
                if attack.status.isTerminal { await settleAttack(build: current.id); return true }
                if attack.status == .queued, !submitted.contains(attack.id) {
                    if let limit = usageSkipReason(for: attack.kind.agent) {
                        let reason = TeamRun.Reason.usageLimit(limit)
                        do {
                            if try await store.skipQueuedTeamStep(build: current.id, step: .attack, helper: attack.id,
                                                                  generation: attack.generation, reason: reason) {
                                notifyChanged()
                            }
                        } catch { persistenceFaults[current.id] = error.localizedDescription }
                        return false
                    }
                    submitted.insert(attack.id); scheduleExecution(attack)
                }
                return true
            }
            if let limit = usageSkipReason(for: CrossReview.reviewer(of: current.kind)) {
                do { _ = try await store.markTeamRun(current.id, step: .attack, expected: .pending, to: .failed, reason: TeamRun.Reason.usageLimit(limit)) }
                catch { persistenceFaults[current.id] = error.localizedDescription }
                notifyChanged()
                return false
            }
            return await submitAttack(current, prompt: TeamRun.attackPrompt(build: current))
        default:
            return false
        }
    }

    private func submitAttack(_ build: TaskRecord, prompt: String) async -> Bool {
        let agent = CrossReview.reviewer(of: build.kind)
        do {
            try beginMigrationOperation(admission: true)
            defer { migrationOperations -= 1 }
            var request = TaskRequest(requestID: TeamRun.requestID(for: build.id, step: .attack), kind: agent.taskKind, prompt: prompt,
                                      target: agent.title, projectPath: build.projectPath)
            request.codexPrompt = .init(original: prompt, text: prompt)
            request.agentMode = AgentMode.review.rawValue
            request.reviewOf = build.id
            request.teamOf = TeamRunLink(build: build.id, step: .attack)
            request.resumable = true
            try validateProject(request.projectPath, kind: request.kind)
            try refuseCodingSecret(request)
            let record = try await store.submit(request)
            notifyChanged()
            if record.status.isTerminal { await settleAttack(build: build.id); return true }
            if record.status == .queued, !submitted.contains(record.id) { submitted.insert(record.id); scheduleExecution(record) }
            return true
        } catch {
            do { _ = try await store.markTeamRun(build.id, step: .attack, expected: .pending, to: .failed, reason: TeamRun.Reason.submitFailed) }
            catch { persistenceFaults[build.id] = error.localizedDescription }
            notifyChanged()
            return false
        }
    }

    func settleAttack(build: UUID) async {
        guard let attack = await store.teamTask(of: build, step: .attack), attack.status.isTerminal else { return }
        var cases: String?, reason: String?
        if attack.status == .completed {
            cases = TeamRun.cases(attack.result)
            if cases == nil { reason = TeamRun.Reason.noCases }
            else if let found = cases, SecretText.refusesCodingSend(found) { cases = nil; reason = TeamRun.Reason.secret }
        } else { reason = TeamRun.Reason.attackFailed }
        do {
            if try await store.markTeamRun(build, step: .attack, expected: .pending, to: cases == nil && reason != TeamRun.Reason.noCases ? .failed : .done,
                                           cases: cases, reason: reason) != nil { notifyChanged() }
        } catch { persistenceFaults[build] = error.localizedDescription }
        await releaseBuild(build)
    }

    private func releaseBuild(_ id: UUID) async {
        guard let build = await store.get(id), build.status == .queued, build.teamRun?.attack != .pending,
              teamReleased.insert(id).inserted else { return }
        submitted.insert(id)
        scheduleExecution(build)
    }

    func teamPrompt(_ prompt: String, for record: TaskRecord) -> String {
        guard record.parentTaskID == nil, record.teamOf == nil else { return prompt }
        return TeamRun.buildPrompt(prompt, cases: record.teamRun?.cases, attacker: CrossReview.reviewer(of: record.kind))
    }

    func claimTeamFix(_ build: TaskRecord) async -> Bool {
        guard teamRunOn, TeamRun.fixQualifies(build) else { return false }
        do { return try await store.markTeamRun(build.id, step: .fix, expected: nil, to: .pending) != nil }
        catch { persistenceFaults[build.id] = error.localizedDescription; return false }
    }

    func startTeamFix(build id: UUID) async {
        guard let build = await store.get(id), build.teamRun?.fix == .pending else { return }
        if let fix = await store.teamTask(of: id, step: .fix) {
            if fix.status.isTerminal { await settleTeamFix(build: id) }
            else if fix.status == .queued, !submitted.contains(fix.id), let thread = build.threadID {
                if let limit = usageSkipReason(for: fix.kind.agent) {
                    let reason = TeamRun.Reason.usageLimit(limit)
                    do {
                        if try await store.skipQueuedTeamStep(build: id, step: .fix, helper: fix.id,
                                                              generation: fix.generation, reason: reason) {
                            notifyChanged()
                        }
                    } catch { persistenceFaults[id] = error.localizedDescription }
                    await judgeAttention(id)
                } else {
                    submitted.insert(fix.id); scheduleExecution(fix, existingThread: thread)
                }
            }
            return
        }
        guard let review = await store.crossReviewTask(of: id), let thread = build.threadID else {
            return await failTeamStep(id, .fix, reason: TeamRun.Reason.noSession)
        }
        if let limit = usageSkipReason(for: build.kind.agent) {
            return await failTeamStep(id, .fix, reason: TeamRun.Reason.usageLimit(limit))
        }
        let reviewer = CrossReview.reviewer(of: build.kind)
        let prompt = TeamRun.fixPrompt(findings: TeamRun.findings(review.result), reviewer: reviewer)
        guard !SecretText.refusesCodingSend(prompt) else { return await failTeamStep(id, .fix, reason: TeamRun.Reason.secret) }
        do {
            try beginMigrationOperation(admission: true)
            defer { migrationOperations -= 1 }
            try validateProject(build.projectPath, kind: build.kind)
            var request = TaskRequest(requestID: TeamRun.requestID(for: id, step: .fix), kind: build.kind, prompt: prompt,
                                      target: build.target, projectPath: build.projectPath, parentTaskID: id)
            request.botReference = build.botReference
            request.agentMode = build.agentMode?.rawValue
            request.teamOf = TeamRunLink(build: id, step: .fix)
            request.resumable = true
            try refuseCodingSecret(request)
            let record = try await store.submit(request)
            notifyChanged()
            if record.status.isTerminal { return await settleTeamFix(build: id) }
            guard record.status == .queued, !submitted.contains(record.id) else { return }
            submitted.insert(record.id)
            if withoutStandingRules.contains(id) { withoutStandingRules.insert(record.id) }
            scheduleExecution(record, existingThread: thread)
        } catch {
            await failTeamStep(id, .fix, reason: TeamRun.Reason.submitFailed)
        }
    }

    func settleTeamFix(build id: UUID) async {
        guard let build = await store.get(id), build.teamRun?.fix == .pending,
              let fix = await store.teamTask(of: id, step: .fix), fix.status.isTerminal else { return }
        guard fix.status == .completed else { return await failTeamStep(id, .fix, reason: TeamRun.Reason.fixFailed) }
        do { _ = try await store.markTeamRun(id, step: .fix, expected: .pending, to: .done) }
        catch { persistenceFaults[id] = error.localizedDescription; return }
        await startRecheck(build: id)
    }

    func startRecheck(build id: UUID) async {
        guard let build = await store.get(id), build.teamRun?.fix == .done, build.teamRun?.recheck == nil else { return }
        let input = await recheckInput(build)
        guard case .success(let prompt) = input else {
            if case .failure(let skip) = input { await failTeamStep(id, .recheck, expected: nil, reason: skip.text) }
            return
        }
        do { guard try await store.markTeamRun(id, step: .recheck, expected: nil, to: .pending) != nil else { return } }
        catch { persistenceFaults[id] = error.localizedDescription; return }
        notifyChanged()
        await submitRecheck(build: id, prompt: prompt)
    }

    private func recheckInput(_ build: TaskRecord) async -> Result<String, CrossReviewSkip> {
        guard let review = await store.crossReviewTask(of: build.id), review.threadID != nil else { return .failure(.init(text: TeamRun.Reason.noSession)) }
        if let limit = usageSkipReason(for: review.kind.agent) {
            return .failure(.init(text: TeamRun.Reason.usageLimit(limit)))
        }
        switch await crossReviewChange(build) {
        case .failure(let skip): return .failure(skip)
        case .success(let change):
            let prompt = TeamRun.recheckPrompt(findings: TeamRun.findings(review.result), diff: change.diff, skipped: change.skipped,
                                               builder: build.kind.agent)
            guard !SecretText.refusesCodingSend(prompt) else { return .failure(.init(text: CrossReview.Reason.secret)) }
            return .success(prompt)
        }
    }

    private func submitRecheck(build id: UUID, prompt known: String? = nil) async {
        guard let build = await store.get(id), let review = await store.crossReviewTask(of: id), let thread = review.threadID else {
            return await failTeamStep(id, .recheck, reason: TeamRun.Reason.noSession)
        }
        if let existing = await store.teamTask(of: id, step: .recheck) {
            if existing.status.isTerminal { await settleRecheck(build: id) }
            else if existing.status == .queued, !submitted.contains(existing.id) {
                if let limit = usageSkipReason(for: existing.kind.agent) {
                    let reason = TeamRun.Reason.usageLimit(limit)
                    do {
                        if try await store.skipQueuedTeamStep(build: id, step: .recheck, helper: existing.id,
                                                              generation: existing.generation, reason: reason) {
                            notifyChanged()
                        }
                    } catch { persistenceFaults[id] = error.localizedDescription }
                    await judgeAttention(id)
                } else {
                    submitted.insert(existing.id); scheduleExecution(existing, existingThread: thread)
                }
            }
            return
        }
        var prompt = known
        if prompt == nil {
            switch await recheckInput(build) {
            case .success(let text): prompt = text
            case .failure(let skip): return await failTeamStep(id, .recheck, reason: skip.text)
            }
        }
        guard let prompt else { return }
        do {
            try beginMigrationOperation(admission: true)
            defer { migrationOperations -= 1 }
            var request = TaskRequest(requestID: TeamRun.requestID(for: id, step: .recheck), kind: review.kind, prompt: prompt,
                                      target: review.target, projectPath: review.projectPath, parentTaskID: review.id)
            request.codexPrompt = .init(original: prompt, text: prompt)
            request.agentMode = AgentMode.review.rawValue
            request.reviewOf = id
            request.teamOf = TeamRunLink(build: id, step: .recheck)
            request.resumable = true
            try validateProject(request.projectPath, kind: request.kind)
            try refuseCodingSecret(request)
            let record = try await store.submit(request)
            notifyChanged()
            if record.status.isTerminal { return await settleRecheck(build: id) }
            guard record.status == .queued, !submitted.contains(record.id) else { return }
            submitted.insert(record.id)
            scheduleExecution(record, existingThread: thread)
        } catch {
            await failTeamStep(id, .recheck, reason: TeamRun.Reason.submitFailed)
        }
    }

    func settleRecheck(build id: UUID) async {
        guard let build = await store.get(id), build.teamRun?.recheck == .pending,
              let recheck = await store.teamTask(of: id, step: .recheck), recheck.status.isTerminal else { return }
        let state: CrossReviewState.State = recheck.status == .completed ? CrossReview.verdict(recheck.result) : .missing
        let partial = recheck.prompt.contains(CrossReview.cutMarker) ? true : nil
        do {
            _ = try await store.markCrossReview(id, expected: build.crossReview?.state,
                                                state: .init(state: state, reviewTaskID: recheck.id, partial: partial))
            _ = try await store.markTeamRun(id, step: .recheck, expected: .pending, to: recheck.status == .completed ? .done : .failed)
            notifyChanged()
        } catch { persistenceFaults[id] = error.localizedDescription }
        await judgeAttention(id)
    }

    private func failTeamStep(_ id: UUID, _ step: TeamRunLink.Step, expected: TeamRunState.Phase? = .pending, reason: String) async {
        do { if try await store.markTeamRun(id, step: step, expected: expected, to: .failed, reason: reason) != nil { notifyChanged() } }
        catch { persistenceFaults[id] = error.localizedDescription }
        await judgeAttention(id)
    }

    func teamRunAfter(_ record: TaskRecord, link: TeamRunLink) async {
        guard record.status.isTerminal else { return }
        switch link.step {
        case .attack: await settleAttack(build: link.build)
        case .fix: await settleTeamFix(build: link.build)
        case .recheck: await settleRecheck(build: link.build)
        }
    }

    public func resumeTeamRuns() async {
        for build in await store.all() where build.teamRun != nil {
            if build.status == .queued, build.teamRun?.attack != nil {
                if build.teamRun?.attack == .pending {
                    if !(await holdForAttack(build)) { await releaseBuild(build.id) }
                } else {
                    await releaseBuild(build.id)
                }
            }
            if build.teamRun?.fix == .pending {
                await startTeamFix(build: build.id)
            }
            if build.teamRun?.fix == .done, build.teamRun?.recheck == nil { await startRecheck(build: build.id) }
            if build.teamRun?.recheck == .pending {
                if let recheck = await store.teamTask(of: build.id, step: .recheck), recheck.status.isTerminal { await settleRecheck(build: build.id) }
                else { await submitRecheck(build: build.id) }
            }
        }
    }
}
