import Foundation
import OSLog
import DarvisCore

extension DarvisViewModel {
    package func send(timingID: UUID, usesVoice: Bool = false, fromRoom: Bool = false, keepsComposer: Bool = false,
                      outboxItem: PhoneOutboxItem? = nil) {
        let attachments = pendingAttachments
        pendingAttachments = []
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isBusy, !showCodexPrompt, !showWorkPlan else {
            if usesVoice { trace("send skipped: empty \(draft.isEmpty) busy \(isBusy) prompt \(showCodexPrompt) plan \(showWorkPlan)") }
            return
        }
        guard !isDemo else { errorMessage = "미리보기 중 실행 안 됨 · 미리보기 종료 필요"; return }
        let idea = IdeaCapture.parse(draft) != nil
        if let onCall, followUpTaskID == nil, CallMode.isOpenRequest(draft) {
            draft = ""; pendingAttachments = []; errorMessage = nil
            onCall()
            return
        }
        if followUpTaskID == nil, !idea, attachments.isEmpty, let pluginRequest, pluginRequest(draft) {
            draft = ""; errorMessage = nil
            return
        }
        guard let client, isConnected else {
            if usesVoice { trace("send skipped: not connected") }
            if !fromRoom, attachments.isEmpty, queueWhileDisconnected(draft) { return }
            errorMessage = "보내기 실패 · Mac 끊김"; return
        }
        guard !isListening else { errorMessage = "녹음 중 · 녹음 끝낸 뒤 보내기"; return }
        if usesVoice { trace("send: voice request, \(attachments.count) picture(s)") }
        if followUpTaskID == nil, !idea, WorkPlanCommand.parse(draft) != nil { openWorkPlan(); return }
        if followUpTaskID == nil, !idea, attachments.isEmpty, !bypassesWorkPlanSuggestion, WorkPlanSuggestion.shouldSuggest(draft) {
            if usesVoice { trace("send: suggested a work plan") }
            suggestWorkPlan(draft, usesVoice: usesVoice); return
        }
        let text = draft
        let generation = connectionGeneration
        let selectedRecord = tasks.first { $0.id == followUpTaskID }
        var followUpID = followUpTaskID
        var followUpRecord = tasks.first { $0.id == followUpID }
        if idea, followUpRecord?.kind != .conversation { followUpID = nil; followUpRecord = nil }
        var newProjectAgent: TaskKind?
        let parsedCommand: AgentCommand?
        do { parsedCommand = idea ? nil : try AgentCommand.parse(text) }
        catch { pendingAttachments = attachments; errorMessage = error.localizedDescription; return }
        let callWorker = sendsCallLine && RequestRoute.namesCodingWorker(text)
        let namedEngine = parsedCommand.flatMap { $0.isConversation && !callWorker ? ConversationEngine.named($0.kind) : nil }
        let agentCommand = namedEngine == nil ? parsedCommand : nil
        if let command = agentCommand,
           command.startsNewSession || followUpRecord?.kind != command.kind || followUpRecord?.agentConversation == true {
            followUpID = nil; followUpRecord = nil
        }
        if namedEngine != nil, followUpRecord?.kind != .conversation || followUpRecord?.botReference != nil {
            followUpID = nil; followUpRecord = nil
        }
        let botNamespace = fromRoom || idea || agentCommand != nil || namedEngine != nil ? nil : callJobs.namespace
        var mention: BotMention?
        var mentionError: Error?
        if botNamespace != nil { do { mention = try callJobs.botCatalog.chatMention(in: text) } catch { mentionError = error } }
        let namesBot = mention != nil || mentionError != nil
        let pointed = !attachments.isEmpty && agentCommand == nil
        if !sendsSessionAsk, agentCommand == nil, namedEngine == nil, !pointed, !idea, !namesBot, let previous = composerContextTask, previous.agentConversation == true, CodingCommand.requiresProject(text) {
            newProjectAgent = previous.kind
            followUpID = nil; followUpRecord = nil
        }
        if let selectedID = followUpID, let reason = followUpUnavailableReason(selectedID) {
            errorMessage = reason
            return
        }
        let interpretation = CommandTiming.shared.begin(.interpretation, requestID: timingID)
        defer { interpretation.finish(.failed) }
        let launchTarget: String?
        let appControl: AppControlCommand?
        let calculation: CalculationResult?
        let claudeInstruction: String?
        let missionGoal: String?
        let textOnly = sendsSessionAsk || idea || namesBot || CodingCommand.isTextOnlyRequest(text) || pointed || namedEngine != nil
        let browserAction: BrowserAction?
        let pageURL: URL?
        let researchQuery: String?
        let coding = !pointed && !idea && !namesBot && namedEngine == nil && routesAsCoding(text, sessionAsk: sendsSessionAsk)
        let codingWorker = coding && agentCommand == nil && RequestRoute.namesCodingWorker(text)
        let skipsCommands = textOnly || codingWorker
        let readChromeTab = !skipsCommands && followUpID == nil && ChromeTabCommand.matches(text)
        if !skipsCommands, followUpID == nil, agentCommand == nil,
           case .failed(_, let error) = RequestRoute.decide(text, among: [.launchableApp, .agentApp, .appControl, .calculation,
                                                                          .mission, .research, .chromeTab, .webRead, .browser]) {
            pendingAttachments = attachments
            errorMessage = error.localizedDescription
            return
        }
        claudeInstruction = agentCommand?.kind == .claude ? agentCommand?.instruction : nil
        appControl = !skipsCommands && followUpID == nil && agentCommand == nil ? try? AppControlCommand.parse(text) : nil
        launchTarget = !skipsCommands && followUpID == nil && agentCommand == nil ? try? LaunchableApp.parse(text)?.rawValue : nil
        calculation = !skipsCommands && followUpID == nil && launchTarget == nil && claudeInstruction == nil && appControl == nil ? try? CalculationCommand.parse(text) : nil
        missionGoal = !skipsCommands && followUpID == nil && agentCommand == nil && claudeInstruction == nil && appControl == nil && launchTarget == nil && calculation == nil
            ? MissionCommand.parse(text) : nil
        browserAction = !skipsCommands && followUpID == nil && claudeInstruction == nil && launchTarget == nil && appControl == nil && missionGoal == nil
            ? (try? BrowserCommand.parse(text)) ?? nil : nil
        pageURL = !skipsCommands && followUpID == nil && claudeInstruction == nil && appControl == nil && missionGoal == nil ? try? WebReadCommand.parse(text) : nil
        researchQuery = !skipsCommands && followUpID == nil && claudeInstruction == nil && appControl == nil && missionGoal == nil ? try? ResearchCommand.parse(text) : nil
        if followUpID == nil, agentCommand == nil, namedEngine == nil, newProjectAgent == nil, !coding, !namesBot, launchTarget == nil, appControl == nil,
           calculation == nil, missionGoal == nil, browserAction == nil, pageURL == nil, researchQuery == nil, !readChromeTab,
           !Self.namesScreen(text), !pointed, FastIntent.match(text) == nil,
           let recent = tasks.first(where: { $0.id == recentConversationID }), recent.agentConversation == true,
           recent.externalAgentSession != nil {
            if let reason = followUpUnavailableReason(recent.id) { errorMessage = reason; return }
            followUpID = recent.id; followUpRecord = recent
        }
        errorMessage = nil
        let kind: TaskKind
        let target: String
        if let followUpRecord { kind = followUpRecord.kind; target = followUpRecord.target }
        else if let agentCommand { kind = agentCommand.kind; target = kind.agentTitle }
        else if let newProjectAgent { kind = newProjectAgent; target = kind.agentTitle }
        else if claudeInstruction != nil { kind = .claude; target = "Claude Code" }
        else if let appControl { kind = .appControl; target = appControl.app?.rawValue ?? "Mac 앱" }
        else if let launchTarget { kind = .launchApp; target = launchTarget }
        else if calculation != nil { kind = .calculate; target = "Darvis 계산" }
        else if missionGoal != nil { kind = .mission; target = "Chrome" }
        else if researchQuery != nil { kind = .research; target = "공개 웹" }
        else if readChromeTab { kind = .readChromeTab; target = "Chrome" }
        else if pageURL != nil { kind = .readPage; target = "공개 웹" }
        else if let browserAction { kind = .browser; target = browserAction.browser.title }
        else if coding, voiceDefaults.map({ ModelPreferences(defaults: $0).coding }) == .claude { kind = .claude; target = "Claude Code" }
        else if coding { kind = .codex; target = "Codex" }
        else { kind = .conversation; target = "Darvis" }
        let agentConversation = kind.isCodingAgent && followUpRecord?.agentConversation == true
        if kind.isCodingAgent && !agentConversation && followUpID == nil && projectPath.isEmpty {
            errorMessage = "아직 안 보냄 · \(kind.agentTitle) 작업 폴더 필요 · 설정 → 연결"
            return
        }
        if kind == .conversation {
            let contextID = selectedRecord?.kind == .conversation ? selectedRecord?.id : recentConversationID
            let named = mention.flatMap { mention in botNamespace.map { BotReference(namespace: $0, botID: mention.profile.id) } }
            if namesBot, let previous = tasks.first(where: { $0.id == contextID }), previous.kind != .conversation || named == nil || previous.botReference != named {
                followUpID = nil; followUpRecord = nil
            } else if let previous = tasks.first(where: { $0.id == contextID }), namedEngine == nil || previous.botReference == nil,
                      previous.kind == .conversation || (!idea && namedEngine == nil && previous.externalAgentSession != nil) {
                if !previous.status.isTerminal {
                    errorMessage = "대화 답 끝난 뒤 이어서 보내기 · 새로 시작은 ‘새 대화’"
                    return
                }
                if previous.canFollowUp, previous.kind == .conversation || (!Self.namesScreen(text) && !pointed) {
                    followUpID = previous.id; followUpRecord = previous
                }
            }
        }
        var words = text
        var botReference: BotReference?
        var botContext: String?
        if kind == .conversation, let namespace = botNamespace {
            do {
                if let mentionError { throw mentionError }
                let catalog = callJobs.botCatalog
                if followUpRecord != nil {
                    words = mention?.words ?? text
                } else if let botID = mention?.profile.id ?? selectedCallBotID.flatMap({ $0 == catalog.defaultBotID ? nil : $0 }) {
                    let assignment = try catalog.select(text: "", botID: botID, destination: nil, workspace: nil)
                    words = mention?.words ?? text
                    botReference = BotReference(namespace: namespace, botID: botID)
                    botContext = assignment.hasUserContext ? assignment.promptContext : nil
                }
            } catch { pendingAttachments = attachments; errorMessage = error.localizedDescription; return }
        }
        busy = .sending
        if !usesVoice { PhoneHaptics.play(.send) }
        var request = TaskRequest(requestID: timingID, kind: kind,
                                  prompt: (namedEngine != nil ? parsedCommand?.instruction : agentCommand?.instruction) ?? words, target: target,
                                  projectPath: kind.isCodingAgent && !agentConversation ? (followUpRecord?.projectPath ?? projectPath) : nil,
                                  parentTaskID: followUpID, browserAction: researchQuery == nil ? browserAction : nil, pageURL: researchQuery == nil ? pageURL : nil)
        request.appControl = appControl
        request.botReference = botReference
        request.botContext = botContext
        if !attachments.isEmpty { request.attachments = attachments }
        if kind == .conversation, usesVoice { request.spoken = true }
        if kind == .conversation, let namedEngine { request.turnEngine = namedEngine.rawValue }
        if kind == .conversation, followUpID == nil, offersConversationEngines {
            request.conversationEngine = conversationEngines.pendingForRequest?.rawValue
        }
        #if os(iOS)
        if kind == .conversation, offersConversationEngines, !agentConversation {
            let picked = conversationEngineRoot.flatMap { root in conversationEngines.picked(root) ? conversationEngines.stored(root) : nil }
                ?? (followUpID == nil ? conversationEngines.pendingForRequest : nil)
            request.conversationPick = ConversationModelPick.turnPick(engine: picked)
        }
        #endif
        if agentConversation {
            request.agentConversation = true
            request.codexPrompt = .init(original: text, text: request.prompt)
        }
        interpretation.finish(.succeeded)
        let codingBrief = sendsCallLine && kind.isCodingAgent && !agentConversation ? callLineBrief : nil
        if let codingBrief { request.prompt = codingBrief + "\n\n" + request.prompt }
        if kind.isCodingAgent && !agentConversation {
            let mode = agentCommand?.mode ?? followUpRecord?.agentMode ?? .build
            request.agentMode = AgentMode.stored(mode.rawValue)?.rawValue
            codexPromptMode = mode
        }
        if kind == .codex && !agentConversation {
            if let error = prepareCodex(request, client: client, generation: generation, speaksReply: usesVoice && voiceRepliesEnabled) {
                errorMessage = error
            }
            return
        }
        if kind == .claude && !agentConversation {
            let error = presentClaudePrompt(request, original: text, instruction: codingBrief.map { $0 + "\n\n" + (claudeInstruction ?? text) } ?? (claudeInstruction ?? text),
                                            speaksReply: usesVoice && voiceRepliesEnabled)
            release(.sending)
            if let error { errorMessage = error }
            return
        }
        if kind != .conversation && kind != .mission && text.range(of: "입력만|제출하지|보내지|열지|실행하지", options: .regularExpression) != nil {
            release(.sending)
            errorMessage = "실행 안 됨 · 앱·브라우저 동작은 실행할 일만 보내기"
            return
        }
        if let pending = pendingRequest, pending.kind == request.kind, pending.prompt == request.prompt, pending.target == request.target,
           pending.projectPath == request.projectPath, pending.parentTaskID == request.parentTaskID, pending.agentConversation == request.agentConversation,
           pending.browserAction == request.browserAction, pending.pageURL == request.pageURL, pending.appControl == request.appControl,
           pending.attachments == request.attachments, pending.turnEngine == request.turnEngine,
           pending.botReference == request.botReference, pending.botContext == request.botContext,
           (CanvasDiagramBoard.shared.sender(of: pending.requestID) != nil) == sendsCallLine {
            request.requestID = pending.requestID
        }
        if let outboxItem { request.requestID = outboxItem.id }
        pendingRequest = request
        noteCallRequest(request.requestID)
        if sendsCallLine { CanvasDiagramBoard.shared.noteSent(request.requestID) }
        let released = speechRelease?.requestID == request.requestID ? speechRelease?.at : nil
        speechRelease = nil
        if usesVoice && voiceRepliesEnabled {
            voiceRequestIDs.insert(request.requestID)
            voiceTiming.begin(request.requestID, since: released ?? .now)
            if kind == .conversation || agentConversation {
                scheduleAcknowledgement(request.requestID, category: Acknowledgement.category(for: text, kind: kind, pointed: !attachments.isEmpty),
                                        english: ReplyLanguage.isEnglish(text), agent: kind.agentTitle)
            }
        }
        let submittedRequest = request
        let submittedFollowUpID = followUpID
        let submittedWords = words
        beginResultTiming(request.requestID)
        let submissionTiming = CommandTiming.shared.begin(.submission, requestID: request.requestID)
        let sessionAskDone = self.sessionAskDone; self.sessionAskDone = nil
        sendTask = Task { [weak self] in
            defer { submissionTiming.finish(.abandoned) }
            var taken = false
            defer { sessionAskDone?(taken) }
            do {
                let record: TaskRecord
                if submittedRequest.agentConversation == true {
                    record = submittedRequest.kind == .codex ? try await client.submitCodex(submittedRequest) : try await client.submit(submittedRequest)
                } else if let followUpID = submittedFollowUpID, let engine = submittedRequest.turnEngine.flatMap(ConversationEngine.init(rawValue:)) {
                    record = try await client.followUp(followUpID, text: submittedRequest.prompt, requestID: submittedRequest.requestID,
                                                       spoken: submittedRequest.spoken == true, attachments: submittedRequest.attachments ?? [],
                                                       turnEngine: engine)
                } else if let followUpID = submittedFollowUpID, let pictures = submittedRequest.attachments, !pictures.isEmpty {
                    record = try await client.followUp(followUpID, text: submittedWords, requestID: submittedRequest.requestID,
                                                       spoken: submittedRequest.spoken == true, attachments: pictures)
                } else if let followUpID = submittedFollowUpID, let pick = submittedRequest.conversationPick {
                    record = try await client.followUp(followUpID, text: submittedWords, requestID: submittedRequest.requestID, pick: pick)
                } else if let followUpID = submittedFollowUpID {
                    record = submittedRequest.spoken == true
                        ? try await client.followUp(followUpID, text: submittedWords, requestID: submittedRequest.requestID, spoken: true)
                        : try await client.followUp(followUpID, text: submittedWords, requestID: submittedRequest.requestID)
                } else {
                    record = try await client.submit(submittedRequest)
                }
                submissionTiming.finish(.succeeded)
                if let outboxItem { self?.outbox?.remove(outboxItem.id); self?.outboxInFlight = nil; self?.outboxRevision += 1 }
                guard let self, generation == self.connectionGeneration else { return }
                self.upsertTask(record)
                if self.stoppedRequests.remove(submittedRequest.requestID) != nil {
                    if !record.status.isTerminal, !self.isCancelling(record.id) { self.cancel(task: record) }
                    if !fromRoom, !keepsComposer, self.draft == text { self.draft = "" }
                    self.pendingRequest = nil
                    self.release(.sending)
                    return
                }
                self.observeResult(record)
                if !fromRoom, !keepsComposer, self.draft == text { self.draft = "" }
                if submittedFollowUpID == nil, record.kind == .conversation, record.parentTaskID == nil, self.offersConversationEngines {
                    self.conversationEngines.adoptPending(sent: submittedRequest.conversationEngine.flatMap(ConversationEngine.init(rawValue:)),
                                                          root: record.id, keepsSent: submittedRequest.conversationPick != nil)
                    self.conversationEngineRevision += 1
                }
                self.followUpTaskID = nil
                if record.kind == .conversation || record.agentConversation == true { self.recentConversationID = record.id }
                self.lastSubmittedTaskID = record.id
                self.lastSubmittedRequestID = submittedRequest.requestID
                self.pendingRequest = nil
                self.release(.sending)
                taken = true
                if !fromRoom { self.onLineTaken?(text, record) }
                self.refresh()
                self.drainOutbox()
            } catch {
                submissionTiming.finish(error is CancellationError ? .cancelled : .failed)
                guard let self, generation == self.connectionGeneration else { return }
                self.stoppedRequests.remove(submittedRequest.requestID)
                self.resultTimings.removeValue(forKey: submittedRequest.requestID)?.finish(error is CancellationError ? .cancelled : .failed)
                if usesVoice { self.trace("submit failed: \(error.localizedDescription)") }
                self.withdrawAcknowledgement(submittedRequest.requestID)
                self.voiceRequestIDs.remove(submittedRequest.requestID)
                self.forgetCallRequest(submittedRequest.requestID)
                self.voiceTiming.end(submittedRequest.requestID, error is CancellationError ? .cancelled : .failed)
                self.release(.sending)
                self.errorMessage = error.localizedDescription
                if submittedRequest.botReference != nil, self.pendingAttachments.isEmpty { self.pendingAttachments = attachments }
                if let outboxItem, let outbox = self.outbox {
                    self.outboxInFlight = nil
                    if case DarvisError.transport = error {
                        if !fromRoom, !keepsComposer, self.draft == text { self.draft = "" }
                        self.errorMessage = Self.outboxNotice(outbox.items.count)
                    } else {
                        outbox.remove(outboxItem.id)
                    }
                    self.outboxRevision += 1
                }
            }
        }
    }

    private func beginResultTiming(_ requestID: UUID) {
        resultTimings.removeValue(forKey: requestID)?.finish(.abandoned)
        if resultTimings.count >= 64, let evicted = resultTimings.keys.first {
            resultTimings.removeValue(forKey: evicted)?.finish(.abandoned)
        }
        resultTimings[requestID] = CommandTiming.shared.begin(.resultObservation, requestID: requestID)
    }

    public func retryAgentConversation(_ id: UUID) {
        guard isConnected, canChangeFollowUpTarget, draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let task = tasks.first(where: { $0.id == id }), task.agentConversation == true, task.status == .failed,
              selectFollowUpTask(nil) else { return }
        draft = "\(task.kind.agentTitle): 새 대화 열어서 \(task.prompt)"
        send()
    }

    func observeResult(_ record: TaskRecord) {
        finishResultTiming(record)
        noteVoiceText(record)
        if callJobs.job(for: record) != nil { return }
        if isHeld(record.id) { return }
        guard !isDemo, voiceRepliesEnabled, voiceRequestIDs.contains(record.requestID),
              !isListening, !talk.isPending, !isRecordingThought else { return }
        if record.kind == .conversation {
            observeConversationSpeech(record)
            return
        }
        guard record.status.isTerminal else { return }
        if record.status != .completed && record.status != .failed {
            voiceRequestIDs.remove(record.requestID)
            return
        }
        withdrawAcknowledgement(record.requestID)
        guard !isListening, !talk.isPending, !isSpeaking else { return }
        voiceRequestIDs.remove(record.requestID)
        answerStarted.remove(record.requestID)
        if let text = SpokenReply.text(for: record) {
            speakReply(limitsSpeech(record) ? SpokenOpening.limit(text) : text, answer: record.id)
        }
    }

    func replayPendingResults() {
        guard !isSpeaking, !isListening, !talk.isPending else { return }
        for task in tasks where task.status.isTerminal && voiceRequestIDs.contains(task.requestID) {
            observeResult(task)
            if isSpeaking { return }
        }
    }

    private func finishResultTiming(_ record: TaskRecord) {
        guard record.status.isTerminal, let timing = resultTimings.removeValue(forKey: record.requestID) else { return }
        switch record.status {
        case .completed: timing.finish(.succeeded)
        case .failed: timing.finish(.failed)
        case .cancelled: timing.finish(.cancelled)
        default: timing.finish(.abandoned)
        }
    }

    func abandonResultTimings() {
        resultTimings.values.forEach { $0.finish(.abandoned) }
        resultTimings.removeAll()
    }

    private func presentClaudePrompt(_ request: TaskRequest, original text: String, instruction: String, speaksReply: Bool) -> String? {
        let prepared = CodexPromptDraft(original: text, text: instruction,
            note: "Claude 코딩 작업은 선택한 폴더에서 진행해요. 파일 수정·명령 실행은 내용을 확인하고 이번 한 번 허용할 때 진행합니다. 보낼 지시를 확인해 주세요.")
        do { try prepared.validate() } catch { return error.localizedDescription }
        codingPrompt = .ready(.init(request: request, prepared: prepared, preparationID: nil, speaksReply: speaksReply))
        codexPromptText = instruction
        showCodexPrompt = true
        return nil
    }

    private func prepareCodex(_ request: TaskRequest, client: any DarvisClient, generation: Int, speaksReply: Bool) -> String? {
        busy = .codingPrompt
        do { try CodexPromptDraft(original: request.prompt, text: request.prompt).validate() }
        catch { release(.codingPrompt); return error.localizedDescription }
        codingPrompt = .preparing(request, speaksReply: speaksReply)
        codexPromptText = ""; showCodexPrompt = true
        sendTask = Task { [weak self] in
            do {
                let deadline = Deadline(seconds: 270)
                while !deadline.expired {
                    try Task.checkCancellation()
                    if let prepared = try await client.prepareCodexPrompt(request.prompt, projectPath: request.projectPath ?? "",
                        parentTaskID: request.parentTaskID, requestID: request.requestID) {
                        try prepared.validate()
                        guard prepared.original == request.prompt else { throw DarvisError.invalidRequest }
                        guard let self, generation == self.connectionGeneration,
                              case .preparing(let current, let speaksReply) = self.codingPrompt,
                              current.requestID == request.requestID else { return }
                        self.codingPrompt = .ready(.init(request: request, prepared: prepared,
                                                        preparationID: request.requestID, speaksReply: speaksReply))
                        self.codexPromptText = prepared.text; self.release(.codingPrompt)
                        return
                    }
                    try await Task.sleep(for: .milliseconds(500))
                }
                throw DarvisError.transport("로컬 모델의 프롬프트 준비 시간이 초과됐어요.")
            } catch {
                try? await client.cancelCodexPrompt(request.requestID)
                guard !Task.isCancelled, let self, generation == self.connectionGeneration,
                      case .preparing(let current, let speaksReply) = self.codingPrompt,
                      current.requestID == request.requestID else { return }
                let fallback = CodexPromptDraft(original: request.prompt, text: request.prompt, note: "프롬프트 다듬기 실패 · 원문 표시 · 고쳐서 보내기")
                self.codingPrompt = .ready(.init(request: request, prepared: fallback,
                                                preparationID: request.requestID, speaksReply: speaksReply))
                self.codexPromptText = request.prompt
                self.release(.codingPrompt)
            }
        }
        return nil
    }

    func openCodingPrompt(_ text: String, client: any DarvisClient, callJob: (id: String, opening: UUID), folder: String? = nil) -> String? {
        guard !isBusy, !showCodexPrompt, !showWorkPlan, case .idle = codingPrompt else {
            return "코딩 확인 창을 열 수 없었어요 · 앞 요청이 끝난 뒤 다시 맡겨 주세요" // copy:voice
        }
        let command: AgentCommand?
        do { command = try AgentCommand.parse(text) } catch { return error.localizedDescription }
        let kind: TaskKind = command?.kind
            ?? (voiceDefaults.map({ ModelPreferences(defaults: $0).coding }) == .claude ? .claude : .codex)
        let folder = folder.flatMap { $0.isEmpty ? nil : $0 } ?? projectPath
        guard !folder.isEmpty else { return "아직 안 보냄 · \(kind.agentTitle) 작업 폴더 필요 · 설정 → 연결" }
        let instruction = command?.instruction ?? text
        var request = TaskRequest(requestID: UUID(), kind: kind, prompt: instruction, target: kind.agentTitle, projectPath: folder)
        let mode = command?.mode ?? .build
        request.agentMode = AgentMode.stored(mode.rawValue)?.rawValue
        codexPromptMode = mode
        codingPromptCallJob = callJob
        let error = kind == .claude
            ? presentClaudePrompt(request, original: text, instruction: instruction, speaksReply: false)
            : prepareCodex(request, client: client, generation: connectionGeneration, speaksReply: false)
        if error != nil { codingPromptCallJob = nil; codexPromptMode = .build }
        return error
    }

    public var codexDraftProject: String { codingPrompt.request?.projectPath ?? "" }

    public var promptAgentKind: TaskKind { codingPrompt.request?.kind ?? .codex }

    public var promptAgentTitle: String { promptAgentKind.agentTitle }

    public var codexDraftRestartsForMode: Bool {
        guard let id = codingPrompt.request?.parentTaskID else { return false }
        return !AgentMode.continues(codexPromptMode, parent: tasks.first { $0.id == id }?.agentMode)
    }

    public var promptJobTitle: String { codingPrompt.request?.kind == .claude ? "Claude 코딩 작업" : "코딩 작업" }

    public var codexDraftParentTitle: String? {
        guard let id = codingPrompt.request?.parentTaskID else { return nil }
        return tasks.first { $0.id == id }?.title ?? "선택한 작업"
    }

    func clearCodexDraft() {
        if let id = codingPrompt.preparationID, let client { Task { try? await client.cancelCodexPrompt(id) } }
        if let callJob = codingPromptCallJob {
            codingPromptCallJob = nil
            endUnsentCodingCall(callJob, "코딩 확인 창이 닫혀 보내지 않았어요") // copy:voice
        }
        codingPrompt = .idle
        codexPromptText = ""; codexPromptMode = .build; showCodexPrompt = false
        openingCodexTaskID = nil; openedCodexTaskID = nil
    }

    public func cancelCodexDraft() {
        guard !isSendingCodexPrompt else { return }
        sendTask?.cancel(); clearCodexDraft(); release(.codingPrompt)
    }

    public func sendPreparedCodex() {
        guard reachesMac, !isBusy, !isListening, let client, case .ready(let draft) = codingPrompt else { return }
        var request = draft.request, prepared = draft.prepared
        prepared.text = codexPromptText
        do { try prepared.validate() } catch { errorMessage = error.localizedDescription; return }
        request.prompt = prepared.text; request.codexPrompt = prepared
        if codexDraftRestartsForMode { request.parentTaskID = nil }
        request.agentMode = AgentMode.stored(codexPromptMode.rawValue)?.rawValue
        let encoded: Data
        do { encoded = try JSONEncoder().encode(request) } catch { errorMessage = error.localizedDescription; return }
        guard encoded.count <= 60_000 else {
            errorMessage = "말과 프롬프트 길이 초과 · 내용 줄이기 필요"; return
        }
        if let pending = pendingRequest, pending.kind == request.kind, pending.target == request.target,
           pending.prompt == request.prompt, pending.codexPrompt == request.codexPrompt,
           pending.projectPath == request.projectPath, pending.parentTaskID == request.parentTaskID, pending.agentMode == request.agentMode {
            request.requestID = pending.requestID
        } else { request.requestID = UUID() }
        pendingRequest = request
        noteCallRequest(request.requestID)
        var callJob = codingPromptCallJob
        if let link = callJob, !callJobs.prepareRequest(id: link.id, openingID: link.opening, requestID: request.requestID) {
            callJob = nil; codingPromptCallJob = nil
        }
        let submission = request, generation = connectionGeneration
        if draft.speaksReply && voiceRepliesEnabled { voiceRequestIDs.insert(request.requestID) }
        codingPrompt = .sending(draft)
        busy = .codingPrompt; errorMessage = nil
        PhoneHaptics.play(.send)
        sendTask = Task { [weak self] in
            do {
                let record = submission.kind == .claude ? try await client.submit(submission) : try await client.submitCodex(submission)
                guard let self, generation == self.connectionGeneration else { return }
                if let callJob, self.codingPromptCallJob?.id == callJob.id {
                    self.codingPromptCallJob = nil
                    self.callJobs.bind(id: callJob.id, taskID: record.id, requestID: record.requestID, openingID: callJob.opening)
                    self.persistCallJob(callJob.id, phase: "start")
                }
                self.upsertTask(record)
                self.observeResult(record)
                if self.draft == prepared.original, self.callLinePromptRequest != draft.request.requestID { self.draft = "" }
                self.followUpTaskID = submission.parentTaskID == nil ? nil : record.id; self.pendingRequest = nil
                self.lastSubmittedTaskID = record.id
                self.clearCodexDraft(); self.release(.codingPrompt)
                self.refresh()
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.forgetCallRequest(submission.requestID)
                if let callJob, self.codingPromptCallJob?.id == callJob.id {
                    self.codingPromptCallJob = nil
                    self.endUnsentCodingCall(callJob, "코딩 작업을 보내지 못했어요 · \(error.localizedDescription)") // copy:voice
                }
                if case .sending(let current) = self.codingPrompt { self.codingPrompt = .ready(current) }
                self.release(.codingPrompt); self.errorMessage = error.localizedDescription
            }
        }
    }

    public func openCodexThread(task: TaskRecord) {
        guard reachesMac, let client, task.kind == .codex, task.threadID != nil, openingCodexTaskID == nil else { return }
        let generation = connectionGeneration
        openingCodexTaskID = task.id; errorMessage = nil
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.openingCodexTaskID = nil } }
            do {
                _ = try await client.openCodexThread(task.id)
                guard let self, generation == self.connectionGeneration else { return }
                self.openedCodexTaskID = task.id
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func terminalUnavailableReason(_ task: TaskRecord) -> String? {
        TerminalResume.refusal(task, busy: TerminalResume.busy(task, in: tasks), held: false)
    }

    public func openInTerminal(task: TaskRecord) {
        guard reachesMac, let client, openingTerminalTaskID == nil, terminalUnavailableReason(task) == nil else { return }
        let generation = connectionGeneration
        openingTerminalTaskID = task.id; openedTerminalTaskID = nil; errorMessage = nil
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.openingTerminalTaskID = nil } }
            do {
                _ = try await client.openInTerminal(task.id)
                guard let self, generation == self.connectionGeneration else { return }
                self.openedTerminalTaskID = task.id
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func undoRun(task: TaskRecord) {
        guard reachesMac, let client, undoingTaskID == nil, RestorePoint.offersUndo(task) else { return }
        let generation = connectionGeneration
        undoingTaskID = task.id; undoRefusals[task.id] = nil; errorMessage = nil
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.undoingTaskID = nil } }
            do {
                let record = try await client.undoRun(task.id)
                guard let self, generation == self.connectionGeneration else { return }
                self.replaceTask(record)
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.undoRefusals[task.id] = error.localizedDescription
            }
            self?.refresh()
        }
    }

    public func isCancelling(_ taskID: UUID) -> Bool { cancellingTaskIDs.contains(taskID) }

    public func isStopping(_ task: TaskRecord) -> Bool {
        AgentStop.isStopping(requested: stopRequestedTaskIDs.contains(task.id) || cancellingTaskIDs.contains(task.id), status: task.status)
    }

    package func markStopRequested(_ taskID: UUID) { stopRequestedTaskIDs.insert(taskID) }

    package func markStopFailed(_ taskID: UUID) { stopRequestedTaskIDs.remove(taskID) }

    public func cancel(task: TaskRecord) {
        guard !isDemo, let client, !cancellingTaskIDs.contains(task.id) else { return }
        cancellingTaskIDs.insert(task.id)
        stopRequestedTaskIDs.insert(task.id)
        PhoneHaptics.play(.stop)
        if answerSpeechTarget?.taskID == task.id { stopListening() }
        let generation = connectionGeneration
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.cancellingTaskIDs.remove(task.id) } }
            do {
                let record = try await client.cancel(task.id)
                guard let self, generation == self.connectionGeneration else { return }
                self.replaceTask(record)
                self.observeResult(record)
                self.refresh()
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.stopRequestedTaskIDs.remove(task.id)
                self.errorMessage = "중단 확인 실패 · \(error.localizedDescription)"
            }
        }
    }

    public func steer(task: TaskRecord, text: String, afterDone: Bool = false, done: @escaping (Bool) -> Void) {
        guard reachesMac, afterDone ? supportsSteerAfterDone : supportsSteer, steeringTaskID == nil, let client,
              let current = tasks.first(where: { $0.id == task.id }), afterDone ? current.canSteerAfter : current.canSteer,
              let cleaned = try? SteerNote.cleaned(text) else { done(false); return }
        steeringTaskID = task.id
        errorMessage = nil
        let generation = connectionGeneration
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.steeringTaskID = nil } }
            do {
                let record = afterDone
                    ? try await client.steerAfterDone(task.id, text: cleaned, requestID: UUID())
                    : try await client.steer(task.id, text: cleaned, requestID: UUID())
                guard let self, generation == self.connectionGeneration else { return }
                PhoneHaptics.play(.sent)
                self.replaceTask(record)
                done(true)
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                PhoneHaptics.play(.sendFailed)
                self.errorMessage = "한마디 보내기 실패 · \(error.localizedDescription)"
                self.refresh()
                done(false)
            }
        }
    }

    public func answer(task: TaskRecord, answers: [String: String]) {
        if let current = tasks.first(where: { $0.id == task.id }), current.pendingInput?.id != task.pendingInput?.id { return }
        guard !isBusy, !isDemo, isTalkQuiet, isConnected, let client, let input = task.pendingInput else { return }
        do { try input.validate(answers: answers) }
        catch { errorMessage = error.localizedDescription; return }
        var submission = CodexInputSubmission(inputID: input.id, answers: answers)
        if let pendingAnswer, pendingAnswer.inputID == input.id, pendingAnswer.answers == answers { submission = pendingAnswer }
        pendingAnswer = submission
        let sent = submission
        let generation = connectionGeneration
        busy = .answering(task.id)
        errorMessage = nil
        sendTask = Task { [weak self] in
            do {
                let updated = try await client.answer(task.id, submission: sent)
                guard let self, generation == self.connectionGeneration else { return }
                PhoneHaptics.play(.sent)
                self.replaceTask(updated)
                self.pendingAnswer = nil
                self.answerSent(taskID: task.id, inputID: input.id)
                self.release(.answering(task.id))
                self.refresh()
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                PhoneHaptics.play(.sendFailed)
                self.release(.answering(task.id))
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public static let wholeDraftOnlyLine = "Mac 화면의 확인 카드에서만 허용 · 거절은 여기서도 가능"

    public static let unstampedMacLine = "Mac 업데이트 필요 · Mac에서 결정"

    public func decideApproval(task: TaskRecord, decision: CodexApprovalDecision, spoken: Bool = false, wholeDraft: Bool = false) {
        guard !isBusy, !isDemo, isTalkQuiet, isConnected, let client,
              let current = tasks.first(where: { $0.id == task.id }), current.status == .awaitingApproval,
              let approval = current.pendingApproval, approval.expiresAt > Date() else { return }
        guard let stamp = approval.proposalDigest, !stamp.isEmpty else {
            errorMessage = Self.unstampedMacLine
            refresh()
            return
        }
        guard approval == task.pendingApproval, task.pendingApproval?.proposalDigest == stamp else {
            refresh()
            return
        }
        let wholeForm = wholeDraft && !spoken && client.acceptsWholeDraft
        if approval.acceptsOnlyWholeDraft, decision != .decline, !wholeForm {
            errorMessage = Self.wholeDraftOnlyLine
            return
        }
        var submission = CodexApprovalSubmission(approval: approval, decision: decision, spoken: spoken ? true : nil)
        if approval.acceptsOnlyWholeDraft, decision != .decline { submission.wholeDraft = true }
        if let pendingDecision, pendingDecision.approvalID == approval.id, pendingDecision.proposalSHA256 == submission.proposalSHA256 {
            guard pendingDecision.decision == decision else {
                errorMessage = "이전 결정 전달 확인 중 · 최신 상태 확인 필요"
                refresh()
                return
            }
            submission = pendingDecision
        }
        pendingDecision = submission
        beforeApprovalDecision?(current, decision)
        let sent = submission
        let generation = connectionGeneration
        busy = .deciding(task.id)
        errorMessage = nil
        sendTask = Task { [weak self] in
            do {
                let record = try await client.decideApproval(task.id, submission: sent)
                guard let self, generation == self.connectionGeneration else { return }
                PhoneHaptics.play(.sent)
                self.replaceTask(record)
                self.pendingDecision = nil
                self.release(.deciding(task.id))
                self.refresh()
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                PhoneHaptics.play(.sendFailed)
                self.release(.deciding(task.id))
                self.errorMessage = error.localizedDescription
                self.approvalDecisionFailed?(task)
                self.refresh()
            }
        }
    }

    public var codexTaskChoices: [TaskRecord] { CodexTaskThreads.latest(in: tasks) }

    public var agentTaskChoices: [TaskRecord] {
        (codexTaskChoices + CodexTaskThreads.latest(in: tasks, kind: .claude)).sorted { $0.createdAt > $1.createdAt }
    }

    public var followUpTaskChoices: [TaskRecord] {
        let conversations = [TaskKind.conversation, .research].flatMap { kind in
            CodexTaskThreads.latest(in: tasks, kind: kind).filter(\.canFollowUp)
        }
        return (agentTaskChoices + conversations).sorted { $0.createdAt > $1.createdAt }
    }

    public var selectedFollowUpTask: TaskRecord? { tasks.first { $0.id == followUpTaskID } }

    public var canChangeFollowUpTarget: Bool {
        !isDemo && !isBusy && isTalkQuiet && !showCodexPrompt && !showWorkPlan && !isConnectingAgentSession
    }

    public func loadAgentSessions() {
        guard let client, reachesMac else { agentSessionError = "Mac 끊김"; return }
        let id = UUID(), generation = connectionGeneration, kind = agentSessionKind
        agentSessionLoadID = id; agentSessions = []; agentSessionError = nil; isLoadingAgentSessions = true
        Task { [weak self] in
            do {
                let sessions = try await client.listAgentSessions(kind)
                guard let self, self.agentSessionLoadID == id, self.connectionGeneration == generation else { return }
                self.agentSessions = sessions; self.isLoadingAgentSessions = false
            } catch {
                guard let self, self.agentSessionLoadID == id, self.connectionGeneration == generation else { return }
                self.agentSessionError = error.localizedDescription; self.isLoadingAgentSessions = false
            }
        }
    }

    func resetAgentSessions() {
        agentSessionLoadID = UUID(); agentSessions = []; agentSessionError = nil
        isLoadingAgentSessions = false; showExternalAgentSessions = false
    }

    public func selectAgentSession(_ session: AgentSession) {
        guard canChangeFollowUpTarget, session.unavailableReason == nil, let client, isConnected else { return }
        let generation = connectionGeneration
        busy = .connecting; agentSessionError = nil
        Task { [weak self] in
            do {
                let record = try await client.connectAgentSession(session.kind, threadID: session.threadID)
                guard let self, self.connectionGeneration == generation else { return }
                self.upsertTask(record)
                self.release(.connecting)
                _ = self.selectFollowUpTask(record.id)
            } catch {
                guard let self, self.connectionGeneration == generation else { return }
                self.release(.connecting); self.agentSessionError = error.localizedDescription
            }
        }
    }

    public func followUpUnavailableReason(_ id: UUID) -> String? {
        guard let task = tasks.first(where: { $0.id == id }) else {
            return "선택한 작업 없음 · 다시 선택"
        }
        if task.kind.isCodingAgent, !CodexTaskThreads.isLatest(id, in: tasks, kind: task.kind) {
            return "같은 작업에 더 최근 말 있음 · 최신 작업 선택"
        }
        guard task.canFollowUp else {
            if task.canContinue { return "작업 카드에서 이어 하기" }
            if task.kind.isCodingAgent, task.status.isTerminal || task.status == .unknown, task.threadID == nil {
                return "이어 할 세션 없음 · ‘새 대화’로 보내기"
            }
            return task.status == .unknown || task.status == .failed || task.status == .cancelled
                ? "종료 상태 확인 필요 · 작업 카드"
                : "작업 끝난 뒤 선택 가능"
        }
        if task.kind.isCodingAgent && task.agentConversation != true, !RunningSessions.followsProject(task, projectPath: projectPath, tasks: tasks) {
            return "프로젝트 필요 · Mac 설정에서 선택"
        }
        return nil
    }

    @discardableResult
    public func selectFollowUpTask(_ id: UUID?) -> Bool {
        guard canChangeFollowUpTarget else { return false }
        if let id, let reason = followUpUnavailableReason(id) { errorMessage = reason; return false }
        followUpTaskID = id
        if id == nil { recentConversationID = nil }
        composerFocusRequestID = UUID()
        showTaskPicker = false
        errorMessage = nil
        return true
    }

    package func viewTask(_ id: UUID) {
        freshConversationSince = nil
        viewTaskRequest = id
        showTaskPicker = false
    }

    package func consumeViewTaskRequest() { viewTaskRequest = nil }

    @discardableResult
    package func startNewConversation() -> Bool {
        guard selectFollowUpTask(nil) else { return false }
        freshConversationSince = Date()
        return true
    }

    package func markResultsSeen() {
        if unseenResultTaskID != nil { unseenResultTaskID = nil }
    }

    public func focusComposer() {
        guard canChangeFollowUpTarget else { return }
        composerFocusPending = true
        composerFocusRequestID = UUID()
        showTaskPicker = false
    }

    public func consumeComposerFocus() -> Bool {
        defer { composerFocusPending = false }
        return composerFocusPending
    }

    public func sendFollowUp(task: TaskRecord, text: String) {
        guard selectFollowUpTask(task.id) else { return }
        draft = text
        if !text.isEmpty { send() }
    }
}
