import Foundation
import DarvisCore

extension DarvisViewModel {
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
