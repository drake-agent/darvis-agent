import Foundation
import DarvisCore

extension HostClient {
    package func recordBuildStart(_ record: TaskRecord, directory: URL) async throws {
        guard record.kind.isCodingAgent, (record.agentMode ?? .build) == .build, record.agentConversation != true,
              record.externalAgentSession == nil, record.reviewOf == nil, let project = record.projectPath else { return }
        let worktree = AgentWorkspace.normalized(directory.path) != AgentWorkspace.normalized(project)
        if !worktree, record.restorePoint == nil { try await takeRestorePoint(record, directory: directory) }
        guard record.buildStart == nil, var start = await AgentWorkspace.startState(directory, worktree: worktree) else { return }
        if worktree { start.branch = AgentWorkspace.branch(root: await rootTaskID(record)) }
        do { try await store.setBuildStart(record.id, generation: record.generation, start: start) }
        catch { persistenceFaults[record.id] = error.localizedDescription }
    }

    public func crossReviewAfter(_ id: UUID) async {
        guard let record = await store.get(id), record.kind.isCodingAgent else { return }
        if let link = record.teamOf { return await teamRunAfter(record, link: link) }
        if let build = record.reviewOf {
            if record.status.isTerminal { await settleCrossReview(build: build) }
        } else {
            if CrossReview.qualifies(record), record.crossReview == nil { await startCrossReview(record) }
            await judgeAttention(id)
        }
    }

    func judgeAttention(_ id: UUID) async {
        guard let record = await store.get(id), Attention.eligible(record), record.attention == nil,
              record.workReceipt?.whole != nil else { return }
        let rate = Attention.rate(for: record, in: await store.all())
        guard let verdict = Attention.judge(record, risk: Attention.riskRule(project: record.projectPath), rate: rate) else { return }
        do { if try await store.setAttention(id, verdict: verdict) { notifyChanged() } }
        catch { persistenceFaults[id] = error.localizedDescription }
    }

    public func answerSpot(_ id: UUID, answer: AttentionVerdict.Answer) async {
        do { if try await store.answerSpot(id, answer: answer) { notifyChanged() } }
        catch { persistenceFaults[id] = error.localizedDescription }
    }

    public func resumeCrossReviews() async {
        for record in await store.all() where CrossReview.qualifies(record) {
            switch record.crossReview?.state {
            case nil: await startCrossReview(record)
            case .pending?:
                if let review = await store.crossReviewTask(of: record.id) {
                    if review.status.isTerminal { await settleCrossReview(build: record.id) }
                    else if review.status == .queued, !submitted.contains(review.id) {
                        if let limit = usageSkipReason(for: review.kind.agent) {
                            let reason = CrossReview.Reason.usageLimit(limit)
                            do {
                                if try await store.skipQueuedCrossReview(build: record.id, review: review.id,
                                                                         generation: review.generation, reason: reason) {
                                    notifyChanged()
                                }
                            } catch { persistenceFaults[record.id] = error.localizedDescription }
                        } else {
                            submitted.insert(review.id); scheduleExecution(review)
                        }
                    }
                } else {
                    await submitCrossReview(record)
                }
            default: break
            }
        }
        for record in await store.all() where Attention.eligible(record) && record.attention == nil && record.workReceipt?.whole != nil {
            await judgeAttention(record.id)
        }
    }

    func usageSkipReason(for agent: CodingAgent) -> String? {
        UsageGauge.skipReason(planUsage(), agent: CrossReview.usageAgent(for: agent), now: usageNow())
    }

    func startCrossReview(_ build: TaskRecord) async {
        let agent = CrossReview.reviewer(of: build.kind)
        let prepared = await crossReviewPrepared(build)
        do {
            if case .failure(let reason) = prepared {
                if try await store.markCrossReview(build.id, expected: nil, state: .init(state: .notRun, reason: reason.text)) != nil { notifyChanged() }
                return
            }
            guard case .success(let input) = prepared else { return }
            let limit = usageSkipReason(for: agent)
            if let hash = input.diffHash,
               let cached = await store.cachedCrossReview(reviewer: agent, diffHash: hash, excluding: build.id),
               cached.state == .clean || limit != nil || !(teamRunOn && TeamRun.fixQualifies(build)) {
                let reused = CrossReviewState(state: cached.state, reviewTaskID: cached.reviewTaskID, partial: cached.partial,
                                              diffHash: hash, cachedFrom: cached.buildID)
                if try await store.markCrossReview(build.id, expected: nil, state: reused) != nil { notifyChanged() }
                return
            }
            if let limit {
                let skipped = CrossReviewState(state: .notRun, reason: CrossReview.Reason.usageLimit(limit))
                if try await store.markCrossReview(build.id, expected: nil, state: skipped) != nil { notifyChanged() }
                return
            }
            guard try await store.markCrossReview(build.id, expected: nil, state: .init(state: .pending)) != nil else { return }
            notifyChanged()
            await submitCrossReview(build, prompt: input.prompt, diffHash: input.diffHash)
        } catch { persistenceFaults[build.id] = error.localizedDescription; return }
    }

    func submitCrossReview(_ build: TaskRecord, prompt known: String? = nil, diffHash knownHash: String? = nil) async {
        var failure: String?
        do {
            try beginMigrationOperation(admission: true)
            defer { migrationOperations -= 1 }
            let agent = CrossReview.reviewer(of: build.kind)
            let prompt: String
            let diffHash: String?
            if let known {
                prompt = known
                diffHash = knownHash
            } else {
                switch await crossReviewPrepared(build) {
                case .success(let prepared):
                    let limit = usageSkipReason(for: agent)
                    if let hash = prepared.diffHash,
                       let cached = await store.cachedCrossReview(reviewer: agent, diffHash: hash, excluding: build.id),
                       cached.state == .clean || limit != nil || !(teamRunOn && TeamRun.fixQualifies(build)) {
                        let reused = CrossReviewState(state: cached.state, reviewTaskID: cached.reviewTaskID, partial: cached.partial,
                                                      diffHash: hash, cachedFrom: cached.buildID)
                        _ = try await store.markCrossReview(build.id, expected: .pending, state: reused)
                        notifyChanged(); await judgeAttention(build.id); return
                    }
                    if let limit {
                        _ = try await store.markCrossReview(build.id, expected: .pending,
                                                            state: .init(state: .notRun, reason: CrossReview.Reason.usageLimit(limit)))
                        notifyChanged(); await judgeAttention(build.id); return
                    }
                    prompt = prepared.prompt
                    diffHash = prepared.diffHash
                case .failure(let reason):
                    _ = try await store.markCrossReview(build.id, expected: .pending, state: .init(state: .notRun, reason: reason.text))
                    notifyChanged(); await judgeAttention(build.id); return
                }
            }
            var request = TaskRequest(requestID: CrossReview.requestID(for: build.id), kind: agent.taskKind, prompt: prompt,
                                      target: agent.title, projectPath: build.projectPath)
            request.codexPrompt = .init(original: prompt, text: prompt)
            request.agentMode = AgentMode.review.rawValue
            request.reviewOf = build.id
            request.reviewDiffHash = diffHash
            request.resumable = true
            try validateProject(request.projectPath, kind: request.kind)
            try refuseCodingSecret(request)
            let record = try await store.submit(request)
            _ = try await store.markCrossReview(build.id, expected: .pending,
                                                state: .init(state: .pending, reviewTaskID: record.id))
            notifyChanged()
            guard record.status == .queued, !submitted.contains(record.id) else {
                if record.status.isTerminal { await settleCrossReview(build: build.id) }
                return
            }
            submitted.insert(record.id)
            scheduleExecution(record)
        } catch { failure = error.localizedDescription }
        guard failure != nil else { return }
        do {
            if try await store.markCrossReview(build.id, expected: .pending, state: .init(state: .notRun, reason: CrossReview.Reason.submitFailed)) != nil {
                notifyChanged()
            }
        } catch { persistenceFaults[build.id] = error.localizedDescription }
        await judgeAttention(build.id)
    }

    func settleCrossReview(build: UUID) async {
        guard let review = await store.crossReviewTask(of: build), review.status.isTerminal else { return }
        let state: CrossReviewState.State = review.status == .completed ? CrossReview.verdict(review.result) : .missing
        let partial = review.prompt.contains(CrossReview.cutMarker) ? true : nil
        let current = await store.get(build)
        let cacheHash = (state == .clean || state == .findings) ? review.reviewDiffHash : nil
        var fixing = false
        if state == .findings, let current, current.crossReview?.state == .pending { fixing = await claimTeamFix(current) }
        do {
            if try await store.markCrossReview(build, expected: .pending,
                                               state: .init(state: state, reviewTaskID: review.id, partial: partial, diffHash: cacheHash)) != nil {
                notifyChanged()
            }
        } catch { persistenceFaults[build] = error.localizedDescription }
        if fixing { return await startTeamFix(build: build) }
        await judgeAttention(build)
    }

    struct WorkReceiptCapture {
        let receipt: WorkReceipt; let steps: [AgentStep]
        var outputs: [TaskOutput] = []
        var pair: (WorkReceipt, [AgentStep]) { (receipt, steps) }
    }

    func captureWorkReceipt(_ record: TaskRecord) async -> WorkReceiptCapture? {
        guard WorkReceipt.qualifies(record), record.workReceipt == nil else { return nil }
        let receipt = await readWorkReceipt(record)
        return WorkReceiptCapture(receipt: receipt, steps: WorkReceipt.stored(loggedSteps[record.id] ?? []),
                                  outputs: await readTaskOutputs(record, receipt))
    }

    func readTaskOutputs(_ build: TaskRecord, _ receipt: WorkReceipt) async -> [TaskOutput] {
        guard let paths = receipt.paths, !paths.isEmpty, let folder = try? await terminalDirectory(build),
              let top = await AgentWorkspace.git(folder, ["rev-parse", "--show-toplevel"]) else { return [] }
        return TaskOutputs.files(paths, root: URL(fileURLWithPath: top, isDirectory: true))
    }

    func saveWorkReceipt(_ id: UUID, _ capture: WorkReceiptCapture?) async {
        loggedSteps.removeValue(forKey: id)
        guard let capture else { return }
        do { if try await store.setWorkReceipt(id, receipt: capture.receipt, steps: capture.steps) { notifyChanged() } }
        catch { persistenceFaults[id] = error.localizedDescription }
        if let record = await store.get(id) {
            let said = [record.result, record.narration].compactMap { $0 }.joined(separator: "\n")
            let outputs = TaskOutputs.merged(files: capture.outputs, prs: TaskOutputs.prs(in: said))
            if (try? await store.setOutputs(id, outputs)) == true { notifyChanged() }
        }
        await judgeAttention(id)
    }

    func recordWorkReceiptAfterEnd(_ id: UUID) async {
        guard let record = await store.get(id), record.status.isTerminal else { return }
        await saveWorkReceipt(id, await captureWorkReceipt(record))
    }

    package func readWorkReceipt(_ build: TaskRecord) async -> WorkReceipt {
        guard let start = build.buildStart else { return .missing(CrossReview.Reason.noStart) }
        guard let folder = try? await terminalDirectory(build), AgentWorkspace.normalized(folder.path) == start.directory,
              FileManager.default.fileExists(atPath: folder.path) else { return .missing(CrossReview.Reason.folderGone) }
        guard let changes = await AgentWorkspace.changes(folder, base: start.head, excluding: start.dirty, absentAtStart: start.absent ?? [],
                                                         withDiff: false) else {
            return .missing(CrossReview.Reason.diffFailed)
        }
        return WorkReceipt.read(paths: changes.paths, preRun: start.dirty, added: changes.added, removed: changes.removed,
                                whole: !changes.moved && changes.unread == 0)
    }

    package struct CrossReviewSkip: Error { package let text: String }

    package func crossReviewInput(_ build: TaskRecord) async -> Result<String, CrossReviewSkip> {
        await crossReviewPrepared(build).map(\.prompt)
    }

    private func crossReviewPrepared(_ build: TaskRecord) async -> Result<(prompt: String, diffHash: String?), CrossReviewSkip> {
        switch await crossReviewChange(build) {
        case .failure(let skip): return .failure(skip)
        case .success(let change):
            let prompt = CrossReview.prompt(build: build, diff: change.diff, skipped: change.skipped)
            guard !SecretText.refusesCodingSend(prompt) else { return .failure(.init(text: CrossReview.Reason.secret)) }
            let reviewer = CrossReview.reviewer(of: build.kind)
            let normalizedProject = build.projectPath.map { AgentWorkspace.normalized($0) }
            let hash: String? = change.contentDigest.map { digest in
                CrossReview.cacheKey(reviewer: reviewer, projectPath: normalizedProject,
                                     baseHead: build.buildStart?.head ?? "",
                                     taskPrompt: build.prompt, diff: digest, skipped: change.skipped)
            }
            return .success((prompt, hash))
        }
    }

    package func crossReviewChange(_ build: TaskRecord) async -> Result<(diff: String, skipped: [String], contentDigest: String?), CrossReviewSkip> {
        let agent = CrossReview.reviewer(of: build.kind)
        let executable = agent == .claude ? claudeExecutable : codexExecutable
        guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else {
            return .failure(.init(text: CrossReview.Reason.agentMissing(agent)))
        }
        guard let start = build.buildStart else { return .failure(.init(text: CrossReview.Reason.noStart)) }
        let folder: URL
        do { folder = try await terminalDirectory(build) } catch { return .failure(.init(text: CrossReview.Reason.folderGone)) }
        guard AgentWorkspace.normalized(folder.path) == start.directory, FileManager.default.fileExists(atPath: folder.path) else {
            return .failure(.init(text: CrossReview.Reason.folderGone))
        }
        guard let changes = await AgentWorkspace.changes(folder, base: start.head, excluding: start.dirty, absentAtStart: start.absent ?? []) else {
            return .failure(.init(text: CrossReview.Reason.diffFailed))
        }
        guard !changes.diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.init(text: CrossReview.Reason.diffEmpty)) }
        guard changes.gone.isEmpty, !CrossReview.carriesStartEdits(changes.diff, editLines: start.editLines) else {
            return .failure(.init(text: CrossReview.Reason.startFileMoved))
        }
        guard !changes.paths.contains(where: { CrossReview.credentialFile($0) }),
              !CrossReview.credentialText(changes.diff) else { return .failure(.init(text: CrossReview.Reason.secret)) }
        return .success((changes.diff, changes.skipped, changes.contentDigest))
    }
}
