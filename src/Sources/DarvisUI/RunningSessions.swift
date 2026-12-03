import SwiftUI
import DarvisCore

package enum RunningSessions {
    package enum Source: Equatable, Sendable {
        case darvis(UUID)
        case outside(agent: CodingAgent, sessionID: String, cwd: String)
    }

    package struct Row: Equatable, Identifiable, Sendable {
        package var id: String
        package var title: String
        package var agent: CodingAgent
        package var acp = false
        package var state: WorkerChips.State
        package var since: Date
        package var place: String
        package var source: Source
        package var model: String? = nil

        package var modelName: String { model.map(RunningSessions.modelName) ?? (acp ? "ACP" : agent.title) }

        package var needsYou: Bool { state == .question || state == .approval }
        package var isOutside: Bool { if case .outside = source { return true } else { return false } }
        package var canAdopt: Bool { if case .outside(.claude, _, _) = source { return true } else { return false } }
        package var trailing: String { state.word }
        package func trailing(now: Date) -> String {
            state == .working ? WorkerChips.elapsed(since: since, now: now) : state.word
        }
    }

    package enum Steer: Equatable, Sendable {
        case now
        case afterDone
        case none
    }

    package static func steer(for row: Row, in tasks: [TaskRecord]) -> Steer {
        guard case .darvis(let id) = row.source, let task = tasks.first(where: { $0.id == id }) else { return .none }
        if task.canSteer { return .now }
        if task.canSteerAfter { return .afterDone }
        return .none
    }

    package static func rows(tasks: [TaskRecord], claude: [LiveClaudeSessions.Session], codex: [LiveCodexSessions.Session] = [],
                             inbox: [AgentInbox.Session], now: Date = Date()) -> [Row] {
        var rows: [Row] = []
        var ownThreads = Set<String>()
        for task in tasks where task.kind.isCodingAgent {
            guard let state = WorkerChips.state(of: task), state != .finished, state != .failed else { continue }
            if let thread = task.threadID ?? task.externalAgentSession?.threadID { ownThreads.insert(thread) }
            let since = state == .working || state == .waiting ? task.createdAt : task.updatedAt
            rows.append(Row(id: "darvis:\(task.id.uuidString)", title: task.title, agent: task.kind.agent, acp: task.kind == .acp,
                            state: state, since: since, place: "Darvis", source: .darvis(task.id), model: task.provider?.model))
        }
        var inboxByID: [String: AgentInbox.Session] = [:]
        for session in inbox { inboxByID["\(session.agent.rawValue):\(session.sessionID)"] = session }
        var seen = Set<String>()
        let darvisCodexThreads = Set(tasks.filter { $0.kind == .codex }.compactMap { $0.threadID?.lowercased() })
        for session in codex where !darvisCodexThreads.contains(session.sessionID) && !ownThreads.contains(session.sessionID) {
            let key = "codex:\(session.sessionID)"
            guard seen.insert(key).inserted else { continue }
            var state: WorkerChips.State = session.busy ? .working : .finished
            if let heard = inboxByID[key], let inboxState = heard.effectiveState(now: now),
               let mapped = Self.state(inboxState), mapped == .question || mapped == .approval { state = mapped }
            rows.append(Row(id: key, title: session.name, agent: .codex, state: state, since: session.since,
                            place: place(cwd: session.cwd, codexSource: session.source),
                            source: .outside(agent: .codex, sessionID: session.sessionID, cwd: session.cwd), model: session.model))
        }
        for session in claude where !ownThreads.contains(session.sessionID) {
            let key = "claude:\(session.sessionID)"
            seen.insert(key)
            var state: WorkerChips.State = session.busy ? .working : .finished
            if let heard = inboxByID[key], let inboxState = heard.effectiveState(now: now), let mapped = Self.state(inboxState),
               mapped == .question || mapped == .approval { state = mapped }
            rows.append(Row(id: key, title: session.name, agent: .claude, state: state, since: session.since,
                            place: place(cwd: session.cwd, entrypoint: session.entrypoint),
                            source: .outside(agent: .claude, sessionID: session.sessionID, cwd: session.cwd), model: session.model))
        }
        for session in inbox where !seen.contains(session.id) && !seen.contains(session.id.lowercased())
            && !ownThreads.contains(session.sessionID) {
            guard let inboxState = session.effectiveState(now: now), let state = Self.state(inboxState), state != .finished else { continue }
            if session.agent == .claude, !claude.isEmpty || inboxState == .done { continue }
            let agent: CodingAgent = session.agent == .claude ? .claude : .codex
            rows.append(Row(id: session.id, title: session.folderName, agent: agent, state: state, since: session.stateSince,
                            place: session.folderName, source: .outside(agent: agent, sessionID: session.sessionID, cwd: session.cwd)))
        }
        return rows.sorted { a, b in
            let ra = rank(a.state), rb = rank(b.state)
            return ra != rb ? ra < rb : a.since > b.since
        }
    }

    static func state(_ inbox: AgentInbox.State) -> WorkerChips.State? {
        switch inbox {
        case .working: return .working
        case .waiting: return .question
        case .blocked: return .approval
        case .done: return .finished
        case .ended: return nil
        }
    }

    static func rank(_ state: WorkerChips.State) -> Int {
        switch state {
        case .question, .approval: return 0
        case .working: return 1
        case .waiting: return 2
        case .failed: return 3
        case .finished: return 4
        }
    }

    package static func modelName(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return id }
        let parts: [String] = String(id.dropFirst("claude-".count)).components(separatedBy: "-")
            .filter { !$0.isEmpty && !($0.count == 8 && $0.allSatisfy(\.isNumber)) }
        guard let family = parts.first, family.first?.isLetter == true else { return id }
        let version = parts[1...].filter { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
        let name = family.prefix(1).uppercased() + family.suffix(family.count - 1)
        return version.isEmpty ? name : "\(name) \(version)"
    }

    static func place(cwd: String, entrypoint: String?) -> String {
        let folder = (cwd as NSString).lastPathComponent
        switch entrypoint {
        case "claude-desktop": return "\(folder) · Claude 앱"
        case "cli": return "\(folder) · 터미널"
        default: return folder
        }
    }

    static func place(cwd: String, codexSource: String?) -> String {
        let folder = (cwd as NSString).lastPathComponent
        return codexSource == "cli" || codexSource == "exec" ? "\(folder) · 터미널" : folder
    }

    package static let askBudget = 2_900

    package static func askPrompt(question: String, row: Row, excerpt: String?, budget: Int = askBudget) -> String? {
        var lines = ["[세션 질문] 아래 세션에 대해 묻는 말이에요. 아래 기록을 보고 짧게 답해 주세요.", // copy:prompt
                     "세션: \(row.title) · \(row.agent.title) · \(row.modelName) · \(row.place) · \(row.state.word)"] // copy:prompt
        let ask = "질문: \(question)" // copy:prompt
        let fixed = (lines + [ask]).joined(separator: "\n")
        guard fixed.utf8.count <= budget else { return nil }
        var kept = (excerpt ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let header = "최근 기록:" // copy:prompt
        while !kept.isEmpty, fixed.utf8.count + header.utf8.count + 2 + kept.reduce(0, { $0 + $1.utf8.count + 1 }) > budget {
            kept.removeFirst()
        }
        if !kept.isEmpty { lines.append(header + "\n" + kept.joined(separator: "\n")) }
        lines.append(ask)
        return lines.joined(separator: "\n")
    }

    package static func clearsField(sentRowID: String, sentWords: String, selectedRowID: String?, field: String) -> Bool {
        selectedRowID == sentRowID && field == sentWords
    }

    package static func askEnded(taken: Bool, sentRowID: String, sentWords: String, selectedRowID: String?,
                                 field: String) -> (field: String, notice: String)? {
        guard selectedRowID == sentRowID else { return nil }
        guard taken else { return (field, "보내기 실패") }
        return (clearsField(sentRowID: sentRowID, sentWords: sentWords, selectedRowID: selectedRowID, field: field) ? "" : field,
                "보냄 · 노치에 답")
    }

    package static func excerpt(of task: TaskRecord) -> String? {
        var lines: [String] = []
        if let plan = task.agentPlan, !plan.isEmpty {
            lines.append("계획: " + plan.prefix(8).map(\.text).joined(separator: " / ")) // copy:prompt
        }
        if let narration = task.narration, !narration.isEmpty { lines.append("최근 말: \(narration)") } // copy:prompt
        if !task.progress.isEmpty { lines.append("진행: \(task.progress)") } // copy:prompt
        if let result = task.result, !result.isEmpty { lines.append("결과: \(String(result.prefix(600)))") } // copy:prompt
        guard !lines.isEmpty else { return nil }
        return SecretText.scrub(SecretText.scrubCommand(lines.joined(separator: "\n")))
    }
}

extension RunningSessions {
    package static func followsProject(_ task: TaskRecord, projectPath: String, tasks: [TaskRecord] = []) -> Bool {
        guard !projectPath.isEmpty, let own = task.projectPath else { return false }
        if own == projectPath { return true }
        let root = projectPath.hasSuffix("/") ? projectPath : projectPath + "/"
        guard own.hasPrefix(root) else { return false }
        var current: TaskRecord? = task, seen = Set<UUID>()
        while let record = current, seen.insert(record.id).inserted, record.projectPath == own {
            if record.forkedFrom != nil { return true }
            current = record.parentTaskID.flatMap { id in tasks.first { $0.id == id } }
        }
        return false
    }
}

extension DarvisViewModel {
    package func routesAsCoding(_ text: String, sessionAsk: Bool) -> Bool {
        !sessionAsk && CodingCommand.matches(text)
    }

    @discardableResult
    package func askAboutSession(_ question: String, row: RunningSessions.Row, excerpt: String?,
                                 done: @escaping (Bool) -> Void = { _ in }) -> Bool {
        let words = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isBusy, isConnected,
              let prompt = RunningSessions.askPrompt(question: words, row: row, excerpt: excerpt) else { return false }
        let saved = draft, savedFollowUp = followUpTaskID, savedRecent = recentConversationID
        let savedPictures = pendingAttachments
        pendingAttachments = []
        followUpTaskID = nil
        recentConversationID = nil
        draft = prompt
        bypassesWorkPlanSuggestion = true
        sendsSessionAsk = true
        sessionAskDone = done
        send()
        let handedOff = sessionAskDone == nil
        sessionAskDone = nil
        sendsSessionAsk = false
        bypassesWorkPlanSuggestion = false
        let started = isBusy
        if !started { followUpTaskID = savedFollowUp; recentConversationID = savedRecent }
        draft = saved
        pendingAttachments = savedPictures
        if started, !handedOff { Task { @MainActor in done(false) } }
        return started
    }

    package func adoptOutsideSession(_ row: RunningSessions.Row, words: String, done: @escaping (UUID?, String?, Bool) -> Void) {
        guard case .outside(.claude, let sessionID, let cwd) = row.source, isConnected, let client else {
            done(nil, nil, false); return
        }
        let generation = connectionGeneration
        Task { [weak self] in
            do {
                let record = try await client.adoptClaudeSession(sessionID, cwd: cwd, title: row.title)
                guard let self, generation == self.connectionGeneration else { return }
                self.upsertTask(record)
                _ = self.selectFollowUpTask(record.id)
                let typed = words.trimmingCharacters(in: .whitespacesAndNewlines)
                let moves = !typed.isEmpty && self.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if moves { self.draft = typed }
                done(record.id, nil, moves || typed.isEmpty)
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                done(nil, error.localizedDescription, false)
            }
        }
    }
}

package struct RunningSessionsView: View {
    @Bindable var model: DarvisViewModel
    let rows: [RunningSessions.Row]
    let openTask: (UUID) -> Void
    let openOutside: (RunningSessions.Row) -> Void
    let outsideExcerpt: (RunningSessions.Row) -> String?
    let showConversation: () -> Void
    let close: () -> Void
    @State private var selectedID: String?
    @State private var text = ""
    @State private var notice: String?
    @State private var pendingAsk: UUID?
    @FocusState private var fieldFocused: Bool

    package init(model: DarvisViewModel, rows: [RunningSessions.Row], selectedID: String? = nil,
                 openTask: @escaping (UUID) -> Void, openOutside: @escaping (RunningSessions.Row) -> Void,
                 outsideExcerpt: @escaping (RunningSessions.Row) -> String?, showConversation: @escaping () -> Void = {},
                 close: @escaping () -> Void) {
        self.model = model; self.rows = rows; self.openTask = openTask; self.openOutside = openOutside
        self.outsideExcerpt = outsideExcerpt; self.showConversation = showConversation; self.close = close
        _selectedID = State(initialValue: selectedID)
    }

    package static let width: CGFloat = 340

    package var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                header
                if rows.isEmpty {
                    Text("일하는 세션 없음")
                        .darvisFont(.body)
                        .foregroundStyle(.white.opacity(0.5))
                        .darvisPadding(.vertical, .regular)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                            ForEach(rows) { row in rowView(row, now: context.date) }
                        }
                    }
                    .frame(maxHeight: 560)  // design-ok:
                }
            }
            .darvisPadding(.regular)
            .frame(width: Self.width, alignment: .leading)
            .background(DarvisTheme.notchCanvas)
            .darvisCorner(.panel)
            .environment(\.colorScheme, .dark)
        }
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text("일하는 세션")
                .darvisFont(.body, weight: .semibold)
                .foregroundStyle(.white)
            Text(verbatim: "\(rows.filter { $0.state != .finished && $0.state != .failed }.count)")
                .darvisFont(.callout)
                .foregroundStyle(.white.opacity(0.45))
            OpenAsksCount(titles: RunningSessions.openAsks(tasks: model.tasks))
            Spacer(minLength: 0)
            Text(verbatim: "⌃⌥A")
                .darvisFont(.caption)
                .foregroundStyle(.white.opacity(0.35))
            Button(action: close) {
                Image(systemName: "xmark").darvisFont(.caption, weight: .semibold)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.5))
            .accessibilityLabel("닫기")
        }
    }

    private func rowView(_ row: RunningSessions.Row, now: Date) -> some View {
        let selected = row.id == selectedID
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { selectedID = selected ? nil : row.id }
                text = ""; notice = nil
                fieldFocused = !selected
            } label: {
                HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                    WorkerChipDot(state: row.state, reduceMotion: true)
                        .darvisPadding(.top, .tight)
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        Text(verbatim: row.title)
                            .font(.system(size: DarvisTextSize.body.value + 2, weight: .semibold))  // design-ok:
                            .foregroundStyle(.white)
                            .lineLimit(2).truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: DarvisSpace.tight.value) {
                            AgentGlyph(kind: row.acp ? .acp : row.agent.taskKind, size: 14, font: .system(size: DarvisTextSize.caption.value - 1, weight: .medium))  // design-ok:
                            Text(verbatim: row.modelName)
                                .darvisFont(.callout, weight: .medium)
                                .foregroundStyle(.white.opacity(0.78))
                                .lineLimit(1)
                            Text(verbatim: "· \(row.place)")
                                .darvisFont(.callout)
                                .foregroundStyle(.white.opacity(0.4))
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: DarvisSpace.tight.value)
                    Text(verbatim: row.trailing(now: now))
                        .darvisFont(.callout)
                        .monospacedDigit()
                        .foregroundStyle(row.needsYou ? DarvisTheme.attention(for: .dark) : .white.opacity(0.45))
                        .lineLimit(1)
                        .darvisPadding(.top, .hairline)
                }
                .darvisPadding(.horizontal, .compact)
                .darvisPadding(.vertical, .compact)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(row.title) · \(row.modelName) · \(row.trailing(now: now))")
            if selected { field(row) }
        }
        .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value).fill(.white.opacity(selected ? 0.08 : 0.03)))
    }

    private func field(_ row: RunningSessions.Row) -> some View {
        let steer = RunningSessions.steer(for: row, in: model.tasks)
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            TextField("지금 어디까지 했어?", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .darvisFont(.body)
                .foregroundStyle(.white)
                .lineLimit(1...4)
                .focused($fieldFocused)
                .darvisPadding(.compact)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value).fill(.white.opacity(0.06)))
                .onSubmit { ask(row) }
            HStack(spacing: DarvisSpace.compact.value) {
                actionButton("대화하기", primary: true) { ask(row) }
                switch steer {
                case .now: actionButton("한마디", primary: false) { send(row, afterDone: false) }
                case .afterDone: actionButton("끝나고 하기", primary: false) { send(row, afterDone: true) }
                case .none: EmptyView()
                }
                if row.canAdopt { actionButton("이어받기", primary: false) { adopt(row) } }
                Spacer(minLength: 0)
                Button(row.isOutside ? "앱에서 열기" : "열기") { open(row) }
                    .buttonStyle(.plain)
                    .darvisFont(.callout)
                    .foregroundStyle(.white.opacity(0.6))
            }
            if let notice {
                Text(verbatim: notice)
                    .darvisFont(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            } else if steer == .none {
                Text(row.isOutside ? "Enter로 대화 · 한마디는 그 앱에서" : "Enter로 대화 · 한마디는 일하는 중에만")
                    .darvisFont(.caption)
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .darvisPadding(.horizontal, .compact)
        .darvisPadding(.bottom, .compact)
    }

    private func actionButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .darvisFont(.callout, weight: .semibold)
            .foregroundStyle(primary ? DarvisTheme.notchCanvas : .white.opacity(0.85))
            .darvisPadding(.horizontal, .regular)
            .darvisPadding(.vertical, .tight)
            .background(Capsule().fill(.white.opacity(primary ? 0.9 : 0)))
            .overlay(Capsule().strokeBorder(.white.opacity(primary ? 0 : 0.3)))
    }

    private func send(_ row: RunningSessions.Row, afterDone: Bool) {
        guard case .darvis(let id) = row.source, let task = model.tasks.first(where: { $0.id == id }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        notice = "보내는 중"
        let words = text
        model.steer(task: task, text: words, afterDone: afterDone) { sent in
            notice = sent ? "보냄" : "보내기 실패"
            if sent, RunningSessions.clearsField(sentRowID: row.id, sentWords: words, selectedRowID: selectedID, field: text) { text = "" }
        }
    }

    private func ask(_ row: RunningSessions.Row) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let excerpt: String?
        switch row.source {
        case .darvis(let id): excerpt = model.tasks.first(where: { $0.id == id }).flatMap(RunningSessions.excerpt(of:))
        case .outside: excerpt = outsideExcerpt(row)
        }
        let words = text, attempt = UUID()
        let started = model.askAboutSession(words, row: row, excerpt: excerpt) { taken in
            guard pendingAsk == attempt else { return }
            pendingAsk = nil
            guard let ended = RunningSessions.askEnded(taken: taken, sentRowID: row.id, sentWords: words,
                                                       selectedRowID: selectedID, field: text) else { return }
            text = ended.field; notice = ended.notice
        }
        if started {
            pendingAsk = attempt; notice = "보내는 중"
            showConversation()
        } else {
            notice = "보내기 실패"
        }
    }

    private func adopt(_ row: RunningSessions.Row) {
        notice = "이어받는 중"
        let words = text
        model.adoptOutsideSession(row, words: words) { id, refusal, moved in
            guard let id else { notice = refusal.map { "이어받기 실패 · \($0)" } ?? "이어받기 실패"; return }
            if moved, text == words { text = "" }
            notice = "이어받음 · 노치에서 이어 말하기"
            openTask(id)
        }
    }

    private func open(_ row: RunningSessions.Row) {
        switch row.source {
        case .darvis(let id): openTask(id)
        case .outside: openOutside(row)
        }
    }
}
