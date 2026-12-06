import Foundation
import AppKit
import DarvisCore

extension HostClient {
    func execute(_ record: TaskRecord, existingThread: String? = nil) async {
        defer {
            if record.kind == .workPlan, activeWorkPlanRequest == record.requestID { activeWorkPlanRequest = nil }
            launchGates.removeValue(forKey: record.id)
            reads.removeValue(forKey: record.id)
            conversations.removeValue(forKey: record.id)
            conversationStanding.removeValue(forKey: record.id)
            if record.kind == .mission, missionAgents[record.id] == nil { endMission(record) }
            if [.conversation, .workPlan, .readChromeTab].contains(record.kind) {
                if let pending = conversationApprovals[record.id] { settleConversationApproval(record.id, approvalID: pending.id, .failure(CancellationError())) }
                _ = withRunning(record.id) { $0.approvalGate.take() }?.gate.cancel()
            }
        }
        do {
            guard let current = await store.get(record.id), current.generation == record.generation, current.status == .queued else { return }
            if [.claude, .codex].contains(record.kind), await holdForAttack(record) { return }
            let progress: String
            switch record.kind {
            case .workPlan: progress = "작업 묶음을 시작하고 있어요"
            case .conversation: progress = "대화 답변을 작성하고 있어요"
            case .appControl: progress = "Mac의 앱에서 요청한 동작을 확인하고 있어요"
            case .calculate: progress = "Mac에서 계산하고 있어요"
            case .research: progress = "검색을 준비하고 있어요"
            case .mission: progress = "임무를 준비하고 있어요"
            case .readChromeTab: progress = "연결한 Chrome의 현재 탭을 읽고 있어요"
            case .readPage: progress = "공개 페이지의 글을 가져오고 있어요"
            case .codex, .claude: progress = "\(record.kind.agentTitle) 접수를 확인하고 있어요"
            case .acp: progress = ACPWorker.startingProgress
            case .launchApp, .browser: progress = "Mac에 열기를 요청하고 있어요"
            }
            let provider: ProviderRun? = switch record.kind {
            case .codex: codexExecutable.map { ProviderRun(executablePath: AgentExecutables.direct($0).path) }
            case .claude: claudeExecutable.map { ProviderRun(executablePath: $0.resolvingSymlinksInPath().path) }
            case .acp: acpProvider(record)
            default: nil
            }
            _ = try await store.update(record.id, generation: record.generation, status: .running, progress: progress, provider: provider,
                                       launchPending: [.claude, .codex].contains(record.kind) ? PendingLaunch(thread: existingThread) : nil)
            if record.kind == .conversation { notifyChanged() }
            if record.kind == .workPlan {
                guard let plan = record.workPlan?.plan else { throw DarvisError.invalidRequest }
                let artifacts = WorkArtifacts(directory: logDirectory.resolvingSymlinksInPath().appendingPathComponent("work-plans/\(record.id.uuidString)"))
                let executor = WorkStepExecutor(generator: workTextGenerator, research: research.using(workTextGenerator), artifacts: artifacts, chromePortName: chromePortName, confirm: { [weak self] approval in
                    guard let self else { throw CancellationError() }
                    return try await self.confirmConversation(approval, record: record)
                })
                let runner = WorkPlanRunner(verify: { result in
                    if let receipt = result.artifact { try artifacts.verify(receipt, step: result.id) }
                    for frame in result.screenEvidence?.frames ?? [] { try artifacts.verifyScreen(frame) }
                }, coding: workPlanCoding(record)) { step, dependencies in
                    try await executor.perform(step, dependencies: dependencies, goal: plan.goal)
                }
                let state = try await runner.run(plan, resuming: record.workPlan) { [weak self] state in
                    guard let self else { throw CancellationError() }
                    try await self.workPlanUpdated(record, state: state)
                }
                try Task.checkCancellation()
                _ = try await store.update(record.id, generation: record.generation, status: state.isComplete ? .completed : .failed,
                                           progress: state.progress, result: state.progress,
                                           error: state.isComplete ? nil : "끝내지 못한 작업이 있어요. 각 작업의 이유와 보존된 결과를 확인해 주세요.")
                notifyChanged()
            } else if record.kind == .conversation {
                let interactive = !withoutStandingRules.contains(record.id)
                if interactive { irreversible.newMessage() }
                let context = try await conversationContext(for: record)
                let chain = try await conversationRoot(for: record)
                let waiting = await store.all().contains { $0.id != record.id && [.awaitingApproval, .awaitingInput].contains($0.status) }
                let decisionPending = waiting || !conversationApprovals.isEmpty
                let turnEngine = turnEngines.removeValue(forKey: record.requestID)
                if turnEngine == nil,
                   conversation.answersDirectly(record.prompt, context: context, pointed: !(record.attachments ?? []).isEmpty, decisionPending: decisionPending) {
                    withRunning(record.id) { $0.activity = ToolActivity.directAnswer }
                    notifyChanged()
                }
                let conversation = self.conversation
                let confirm: ConversationTools.Confirm = { [weak self] approval in
                    guard let self else { throw CancellationError() }
                    return try await self.confirmConversation(approval, record: record)
                }
                let answer = ConversationAnswer()
                let spoken = spokenRequests.remove(record.requestID) != nil
                let submittedInstant = submittedAt.removeValue(forKey: record.requestID)
                let startEngine = startEngines.removeValue(forKey: record.requestID)
                let turnPick = turnPicks.removeValue(forKey: record.requestID)
                let activity: @Sendable (String) async -> Void = { [weak self] tool in await self?.conversationActivity(tool, record: record) }
                let work = ConversationWorkReporter(plan: { [weak self] title, steps in await self?.workPlan(title, steps: steps, record: record) },
                                                   started: { [weak self] step in await self?.workStarted(step, record: record) },
                                                   finished: { [weak self] id, line, success, image in
                                                       await self?.workFinished(id, line: line, success: success, image: image, record: record)
                                                   })
                let snapshot = await moment?.capture()
                let momentAllowed = moment?.enabled ?? { MomentContext.isEnabled() }
                let progress: @Sendable (String) async -> Void = { [weak self] text in await self?.conversationProgress(text, record: record) }
                let replyWithRoute: @Sendable () async throws -> String = {
                    try await ConversationTurn.$turnEngine.withValue(turnEngine) {
                        try await ConversationTurn.$pick.withValue(turnPick) {
                            try await ConversationTurn.$startEngine.withValue(startEngine) {
                                try await ConversationTurn.$botContext.withValue(record.botContext) {
                                    try await conversation.reply(to: record.prompt, context: context, chain: chain, progress: progress)
                                }
                            }
                        }
                    }
                }
                let replyWithTurn: @Sendable () async throws -> String = {
                    try await ConversationTurn.$id.withValue(record.id) {
                        try await ConversationTurn.$chain.withValue(chain) {
                            try await ConversationTurn.$interactive.withValue(interactive) {
                                try await ConversationTurn.$submittedAt.withValue(submittedInstant) {
                                    try await replyWithRoute()
                                }
                            }
                        }
                    }
                }
                let replyWithTools: @Sendable () async throws -> String = {
                    try await ConversationTools.$confirmation.withValue(confirm) {
                        try await ConversationTools.$work.withValue(work) {
                            try await ConversationTools.$activity.withValue(activity) {
                                try await ConversationTurn.$spoken.withValue(spoken) {
                                    try await ConversationTurn.$attachments.withValue(record.attachments ?? []) {
                                        try await ConversationTurn.$decisionPending.withValue(decisionPending) {
                                            try await replyWithTurn()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                var drainedNotes: [String] = []
                do {
                    let reply: String = try await ConversationTurn.$momentAllowed.withValue(momentAllowed) {
                        try await ConversationTurn.$moment.withValue(snapshot) {
                            try await ConversationAnswer.$current.withValue(answer) {
                                try await replyWithTools()
                            }
                        }
                    }
                    try Task.checkCancellation()
                    let accepted = wholeDraftAccepted.removeValue(forKey: record.id) ?? []
                    let resolved = IrreversibleGate.answerWithLines(reply, adding: accepted)
                    drainedNotes = resolved.lines
                    _ = try await store.update(record.id, generation: record.generation, status: .completed,
                                               progress: "답변했어요", result: resolved.text, message: .init(role: .assistant, text: resolved.text),
                                               answeredBy: answer.source)
                    drainedNotes = []
                    conversationStanding.removeValue(forKey: record.id)
                } catch {
                    conversationStanding.removeValue(forKey: record.id)
                    let accepted = wholeDraftAccepted.removeValue(forKey: record.id) ?? []
                    let turnID = record.id
                    let immediate = drainedNotes + IrreversibleGate.drainOrAttachLateSink(approvals: accepted) { [weak self] line in
                        Task { await self?.recordLateIrreversibleNote(turnID, line: line) }
                    }
                    for line in immediate {
                        await recordLateIrreversibleNote(turnID, line: line)
                    }
                    throw error
                }
                withRunning(record.id) { $0.partialResult = nil; $0.activity = nil }
                notifyChanged()
            } else if record.kind == .mission {
                try await startMission(record)
            } else if record.kind == .launchApp {
                guard let bundleID = Self.bundleID(for: record.target), let gate = launchGates[record.id] else { throw DarvisError.invalidRequest }
                let timing = CommandTiming.shared.begin(.appLaunch, requestID: record.requestID)
                defer { timing.finish(gate.isCancelled ? .cancelled : .failed) }
                let name = try await Self.openApp(bundleID: bundleID, gate: gate)
                timing.finish(.succeeded)
                _ = try await store.update(record.id, generation: record.generation, status: .completed,
                                           progress: "앱 실행을 확인했어요", result: "\(name) 앱을 열었어요.")
            } else if record.kind == .appControl {
                guard let action = record.appControl, let gate = launchGates[record.id] else { throw DarvisError.invalidRequest }
                let result = try await AppController.perform(action, gate: gate)
                _ = try await store.update(record.id, generation: record.generation, status: .completed,
                                           progress: "앱 동작을 확인했어요", result: result)
            } else if record.kind == .calculate {
                let timing = CommandTiming.shared.begin(.calculation, requestID: record.requestID)
                defer { timing.finish(.failed) }
                guard let calculation = try CalculationCommand.parse(record.prompt) else { throw DarvisError.invalidRequest }
                timing.finish(.succeeded)
                _ = try await store.update(record.id, generation: record.generation, status: .completed,
                                           progress: "계산 결과를 확인해 주세요", result: calculation.text)
            } else if record.kind == .browser {
                guard let action = record.browserAction, let gate = launchGates[record.id] else { throw DarvisError.invalidRequest }
                if action.operation == .interact {
                    guard let steps = try ChromeInteractionCommand.parse(record.prompt), !gate.isCancelled else { throw DarvisError.staleGeneration }
                    let session = ChromeInteractionSession(steps: steps, portName: chromePortName) { [weak self] event in
                        await self?.handleChrome(event, record: record)
                    }
                    withRunning(record.id) { $0.chrome = session }
                    await session.start()
                    return
                }
                let timing = CommandTiming.shared.begin(.browserOpen, requestID: record.requestID)
                defer { timing.finish(gate.isCancelled ? .cancelled : .failed) }
                try await Self.openBrowser(action, gate: gate)
                timing.finish(.succeeded)
                let subject = action.operation == .search ? "검색 페이지" : "페이지"
                _ = try await store.update(record.id, generation: record.generation, status: .completed,
                                           progress: "브라우저에 전달했어요",
                                           result: "\(action.browser.title)에 \(subject) 열기를 요청했어요. 페이지 내용은 Mac의 브라우저에서 확인해 주세요.")
            } else if record.kind == .readPage {
                guard let url = record.pageURL else { throw DarvisError.invalidRequest }
                let page = try await PublicPageReader.read(url, publicNetworkOnly: true, network: pageNetwork)
                try Task.checkCancellation()
                _ = try await store.update(record.id, generation: record.generation, status: .completed,
                                           progress: "로그인하지 않은 공개 페이지에서 가져왔어요", page: page)
            } else if record.kind == .readChromeTab {
                let approval = ChromeTabConsent.confirmation(reason: "읽은 제목·주소·본문은 작업 기록에 저장 · 클릭·입력 없음",
                                                             window: chromeTabConfirmationWindow)
                switch try await confirmConversation(approval, record: record) {
                case .accepted: break
                case .declined: throw DarvisError.unsupported("탭 읽기 거절됨 · 읽은 내용 없음")
                case .expired: throw DarvisError.unsupported("탭 읽기 확인 시간 지남 · 읽은 내용 없음")
                case .stopped: throw CancellationError()
                }
                try Task.checkCancellation()
                guard let current = await store.get(record.id), current.generation == record.generation, current.status == .running else {
                    throw CancellationError()
                }
                let page = try await ChromeTabReader.read(portName: chromePortName)
                try Task.checkCancellation()
                _ = try await store.update(record.id, generation: record.generation, status: .completed,
                                           progress: "연결한 Chrome 탭에서 가져왔어요", page: page)
            } else if record.kind == .research {
                let context = try await researchContext(for: record)
                guard let current = await store.get(record.id), current.generation == record.generation, !current.status.isTerminal else { return }
                guard researchFetches.isEmpty else { throw DarvisError.unsupported("다른 비교 진행 중 · 끝난 뒤 다시") }
                migrationFetches += 1
                researchFetches[record.id] = Task { [weak self, research] in
                    guard let host = self else { return }
                    do {
                        try Task.checkCancellation()
                        let result = try await research.run(record.prompt, context: context) { message in
                            try await host.researchProgress(message, record: record)
                        }
                        try Task.checkCancellation()
                        await host.finishResearch(result, record: record)
                    } catch { await host.failResearch(error.localizedDescription, record: record) }
                    await host.migrationFetchFinished()
                }
            } else if record.kind == .acp {
                try await startACP(record)
            } else if record.kind == .claude {
                guard let claudeExecutable else { throw DarvisError.invalidRequest }
                try refuseTerminalHeld(existingThread)
                let prompt = try await checkedAgentPrompt(for: record)
                let directory = try await codingDirectory(record)
                try refuseWhileRestoring(directory)
                try await recordBuildStart(record, directory: directory)
                await beginInstructionWatch(record, directory: directory)
                try refuseTerminalHeld(existingThread)
                let forkFrom = await adoptedForkSource(record, thread: existingThread)
                try await store.clearLaunchPending(record.id, generation: record.generation)
                let session = ClaudeSession(executable: claudeExecutable, project: directory, prompt: prompt,
                                            sessionID: existingThread ?? record.id.uuidString.lowercased(), resume: existingThread != nil,
                                            forkFrom: forkFrom,
                                            conversationOnly: record.agentConversation == true, mode: record.agentMode ?? .build,
                                            images: record.attachments ?? [], approvalWindow: claudeApprovalWindow,
                                            logDirectory: logDirectory, trace: record.id,
                                            modeInstruction: record.traceOf != nil ? CodeTrace.instruction : record.teamOf?.step == .attack ? TeamRun.attackInstruction : nil) { [weak self] event in
                    await self?.handleClaude(event, record: record)
                }
                await session.setSteerHold(claudeSteerHold)
                await session.setWorker(workerTag(record))
                withRunning(record.id) { $0.claude = session }
                guard let current = await store.get(record.id), current.generation == record.generation else {
                    await session.cancel(); finishInstructionWatch(record.id); return
                }
                await session.start()
            } else {
                guard let codexExecutable else { throw DarvisError.invalidRequest }
                try refuseTerminalHeld(existingThread)
                let prompt = try await checkedAgentPrompt(for: record)
                let directory = try await codingDirectory(record)
                try refuseWhileRestoring(directory)
                try await recordBuildStart(record, directory: directory)
                await beginInstructionWatch(record, directory: directory)
                try refuseTerminalHeld(existingThread)
                let afterFall = existingThread != nil ? await resumesFallenThread(record) : false
                try await store.clearLaunchPending(record.id, generation: record.generation)
                let modeInstruction = record.traceOf != nil ? CodeTrace.instruction : record.teamOf?.step == .attack ? TeamRun.attackInstruction : nil
                let launch = codexLaunchOverride ?? CodexLaunch(
                    cwd: directory.path, mode: record.agentMode ?? .build, conversation: record.agentConversation == true,
                    thread: existingThread, requireIdle: record.externalAgentSession != nil || afterFall,
                    images: (record.attachments ?? []).map(\.path), prompt: prompt, instruction: .init(modeInstruction), instructionDigest: "")
                let session = CodexSession(executable: codexExecutable, project: codexLaunchOverride.map { URL(fileURLWithPath: $0.cwd) } ?? directory, prompt: launch.prompt,
                                           existingThread: launch.thread, requireIdle: launch.requireIdle, inactivityTimeout: codexInactivityTimeout,
                                           interruptGrace: codexInterruptGrace, conversationOnly: launch.conversation,
                                           mode: launch.mode, images: launch.images, logDirectory: logDirectory, trace: record.id,
                                           modeInstruction: codexLaunchOverride == nil ? modeInstruction : launch.instruction.text,
                                           clock: sessionClock) { [weak self] event in
                    await self?.handle(event, record: record)
                }
                await session.setApprovalWindow(claudeApprovalWindow)
                await session.setWorker(workerTag(record))
                withRunning(record.id) { $0.codex = session }
                guard let current = await store.get(record.id), current.generation == record.generation else {
                    await session.cancel(); finishInstructionWatch(record.id); return
                }
                await session.start()
            }
        } catch {
            finishInstructionWatch(record.id)
            if record.kind == .conversation { withRunning(record.id) { $0.partialResult = nil; $0.activity = nil }; notifyChanged() }
            guard let current = await store.get(record.id), !current.status.isTerminal, current.generation == record.generation else { return }
            do {
                if var state = current.workPlan { state.interrupt(); _ = try await store.updateWorkPlan(record.id, generation: record.generation, state: state) }
                _ = try await store.update(record.id, generation: record.generation, status: .failed, progress: "실행하지 못했어요", error: error.localizedDescription)
                if [.conversation, .workPlan].contains(record.kind) { notifyChanged() }
            } catch { persistenceFaults[record.id] = error.localizedDescription }
            if let hold = TimingFaults.shared.hold("host.execute.failed") { await hold(record.id) }
            if record.kind.isCodingAgent { await recordWorkReceiptAfterEnd(record.id) }
            if record.teamOf != nil { await crossReviewAfter(record.id) }
        }
    }

    func checkedAgentPrompt(for record: TaskRecord) async throws -> String {
        let paths = (record.attachments ?? []).map(\.path)
        try Self.refuseCodingSecret(prompt: record.prompt, original: record.codexPrompt?.original,
                                    conversation: record.agentConversation == true, paths: paths)
        let prompt = try await agentPrompt(for: record)
        guard !SecretText.refusesCodingSend(prompt, paths: paths) else { throw DarvisError.unsupported(SecretText.codingRefusal) }
        return prompt
    }

    func refuseCodingSecret(_ request: TaskRequest) throws {
        guard [.codex, .claude, .acp].contains(request.kind) else { return }
        try Self.refuseCodingSecret(prompt: request.prompt, original: request.codexPrompt?.original,
                                    conversation: request.agentConversation == true, paths: (request.attachments ?? []).map(\.path))
    }

    static func withoutEditedSecret(_ request: TaskRequest) -> TaskRequest {
        guard [.codex, .claude, .acp].contains(request.kind), let original = request.codexPrompt?.original else { return request }
        let paths = (request.attachments ?? []).map(\.path)
        guard SecretText.refusesCodingSend(original, paths: paths) else { return request }
        var copy = request
        let scrubbed = SecretText.scrub(original.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        let usable = !SecretText.refusesCodingSend(scrubbed, paths: paths) && scrubbed.utf8.count <= 24_000
            && !scrubbed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        copy.codexPrompt?.original = usable ? scrubbed : request.prompt
        return copy
    }

    func recordLateIrreversibleNote(_ id: UUID, line: String) async {
        let chunks = Self.splitSystemNotes(line, limit: 4_000)
        guard !chunks.isEmpty else { return }
        var appended = false
        for chunk in chunks {
            if (try? await store.appendNote(id, text: chunk)) == true {
                appended = true
            }
        }
        if appended { notifyChanged() }
    }

    static func splitSystemNotes(_ text: String, limit: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        guard trimmed.utf8.count > limit else { return [trimmed] }
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0
        func flush() {
            guard !current.isEmpty else { return }
            chunks.append(current)
            current = ""
            currentBytes = 0
        }
        for rawLine in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let lineBytes = line.utf8.count
            if lineBytes > limit {
                flush()
                var part = ""
                var partBytes = 0
                for ch in line {
                    let size = String(ch).utf8.count
                    if partBytes + size > limit, !part.isEmpty {
                        chunks.append(part)
                        part = ""
                        partBytes = 0
                    }
                    part.append(ch)
                    partBytes += size
                }
                if !part.isEmpty { chunks.append(part) }
                continue
            }
            let added = current.isEmpty ? lineBytes : 1 + lineBytes
            if !current.isEmpty, currentBytes + added > limit {
                flush()
            }
            if current.isEmpty {
                current = line
                currentBytes = lineBytes
            } else {
                current += "\n" + line
                currentBytes += 1 + lineBytes
            }
        }
        flush()
        return chunks
    }

    static func refuseCodingSecret(prompt: String, original: String?, conversation: Bool, paths: [String]) throws {
        let words = conversation ? original ?? prompt : prompt
        guard !SecretText.refusesCodingSend(words, paths: paths), !SecretText.refusesCodingSend(prompt, paths: paths) else {
            throw DarvisError.unsupported(SecretText.codingRefusal)
        }
    }
}
