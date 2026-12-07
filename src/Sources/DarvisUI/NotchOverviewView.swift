import SwiftUI
import DarvisCore

public struct NotchOverviewView: View {
    public enum Tab: String, Hashable, Sendable {
        case live
        case history
    }

    @Bindable var model: DarvisViewModel
    @Bindable var inbox: AgentInboxModel
    let dasks: DasksTurnsModel?
    let goals: [Goal]
    let onSelectTask: (UUID) -> Void
    let onOpenDasks: ((String) -> Void)?
    let onOpenGoal: ((UUID) -> Void)?
    let onOpenSession: ((AgentInbox.Session) -> Void)?
    let onNewChat: () -> Void
    let onDismiss: () -> Void

    @State private var clockTick = Date()
    @State private var tab: Tab = .history
    @State private var pickedInitialTab = false
    @Namespace private var tabThumb
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion

    public init(
        model: DarvisViewModel,
        inbox: AgentInboxModel = .shared,
        dasks: DasksTurnsModel? = nil,
        goals: [Goal] = [],
        onSelectTask: @escaping (UUID) -> Void,
        onOpenDasks: ((String) -> Void)? = nil,
        onOpenGoal: ((UUID) -> Void)? = nil,
        onOpenSession: ((AgentInbox.Session) -> Void)? = nil,
        onNewChat: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.model = model
        self.inbox = inbox
        self.dasks = dasks
        self.goals = goals
        self.onSelectTask = onSelectTask
        self.onOpenDasks = onOpenDasks
        self.onOpenGoal = onOpenGoal
        self.onOpenSession = onOpenSession
        self.onNewChat = onNewChat
        self.onDismiss = onDismiss
    }

    public static func defaultTab(waitingCount: Int, workingCount: Int) -> Tab {
        (waitingCount > 0 || workingCount > 0) ? .live : .history
    }

    private var tray: DecisionTray.Snapshot {
        DecisionTray.snapshot(.init(
            tasks: model.tasks,
            asks: inbox.asks,
            sessions: inbox.summary.waiting,
            dasks: dasks?.enabled == true ? (dasks?.turns ?? []) : [],
            goals: goals,
            now: clockTick
        ))
    }

    private var workingTasks: [TaskRecord] {
        model.tasks
            .filter { [.queued, .running, .cancelling].contains($0.status) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var workingSessions: [AgentInbox.Session] {
        inbox.snapshot.sessions
            .filter { $0.state == .working && clockTick.timeIntervalSince($0.lastSeen) < 1800 }
            .sorted { $0.lastSeen > $1.lastSeen }
    }

    public var body: some View {
        let currentTray = tray
        let running = workingTasks
        let extRunning = workingSessions
        let workingCount = running.count + extRunning.count

        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            tabBar(waiting: currentTray.count, working: workingCount)
                .padding(.horizontal, DarvisTheme.notchInset)
                .darvisPadding(.top, .compact)

            switch tab {
            case .live:
                if currentTray.items.isEmpty && workingCount == 0 {
                    emptyLiveState
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
                            if !currentTray.items.isEmpty {
                                waitingSection(currentTray.items)
                            }
                            if workingCount > 0 {
                                workingSection(tasks: running, sessions: extRunning)
                            }
                        }
                        .padding(.horizontal, DarvisTheme.notchInset)
                        .darvisPadding(.bottom, .roomy)
                    }
                }
            case .history:
                DarvisHistoryPicker(model: model, inline: true, onDismiss: onDismiss)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if !pickedInitialTab {
                pickedInitialTab = true
                tab = Self.defaultTab(waitingCount: currentTray.count, workingCount: workingCount)
            }
        }
        .task(id: currentTray.nextExpiry) {
            guard let expiry = currentTray.nextExpiry else { return }
            let delay = max(0.05, expiry.timeIntervalSinceNow + 0.05) // pattern-ok:
            try? await Task.sleep(for: .seconds(delay))
            clockTick = Date()
        }
    }

    private func tabBar(waiting: Int, working: Int) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.hairline.value) {
                tabChip(.live, title: "현황", count: waiting + working, urgent: waiting > 0)
                tabChip(.history, title: "기록", count: 0, urgent: false)
            }
            .darvisPadding(.hairline)
            .background(Capsule().fill(.white.opacity(DarvisOpacity.wash.value)))
            .overlay(Capsule().strokeBorder(.white.opacity(DarvisOpacity.edge.value), lineWidth: 1))

            Spacer(minLength: 0)

            if tab == .live && (waiting > 0 || working > 0) {
                HStack(spacing: DarvisSpace.compact.value) {
                    if waiting > 0 {
                        metricPill(label: "결재함", count: waiting, color: DarvisTheme.attention(for: .dark))
                    }
                    if working > 0 {
                        metricPill(label: StatusWord.working, count: working, color: DarvisTheme.accent(for: .dark))
                    }
                }
            }
        }
    }

    private func tabChip(_ target: Tab, title: String, count: Int, urgent: Bool) -> some View {
        let selected = tab == target
        let reduceMotion = systemReduceMotion || forcedReduceMotion
        return Button {
            let animation: Animation = reduceMotion ? .easeOut(duration: 0.12) : DarvisButtonMotion.release
            withAnimation(animation) { tab = target }
        } label: {
            HStack(spacing: DarvisSpace.tight.value) {
                if count > 0 {
                    Circle()
                        .fill(urgent ? DarvisTheme.attention(for: .dark) : DarvisTheme.accent(for: .dark))
                        .frame(width: 6, height: 6) // design-ok:
                        .accessibilityHidden(true)
                }
                Text(verbatim: count > 0 ? "\(title) \(count)" : title)
                    .darvisFont(.caption, weight: selected ? .semibold : .medium)
                    .monospacedDigit()
                    .foregroundStyle(selected ? .white : .white.opacity(DarvisOpacity.secondary.value))
            }
            .darvisPadding(.horizontal, .regular)
            .darvisPadding(.vertical, .tight)
            .background {
                if selected {
                    Capsule()
                        .fill(.white.opacity(DarvisOpacity.line.value))
                        .matchedGeometryEffect(id: "overview-tab-thumb", in: tabThumb)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.darvisPress)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func metricPill(label: String, count: Int, color: Color) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Circle().fill(color).frame(width: 6, height: 6) // design-ok:
                .accessibilityHidden(true)
            Text(verbatim: "\(label) \(count)")
                .darvisFont(.caption, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
        }
        .darvisPadding(.horizontal, .compact)
        .darvisPadding(.vertical, .tight)
    }

    private func waitingSection(_ items: [DecisionItem]) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            sectionHeader("결재함", count: items.count, color: DarvisTheme.attention(for: .dark))
            ForEach(items) { item in
                Button { open(item) } label: {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Circle()
                            .fill(DarvisTheme.attention(for: .dark))
                            .frame(width: 8, height: 8) // design-ok:
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                            Text(verbatim: item.title)
                                .darvisFont(.body, weight: .semibold)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if !item.context.isEmpty || !item.detail.isEmpty {
                                Text(verbatim: [item.badge, item.context, item.detail].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .darvisFont(.caption)
                                    .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        Spacer(minLength: 0)
                        Text("열기")
                            .darvisFont(.caption, weight: .semibold)
                            .foregroundStyle(DarvisTheme.onAccent(for: .dark))
                            .darvisPadding(.horizontal, .compact)
                            .darvisPadding(.vertical, .tight)
                            .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(DarvisTheme.accent(for: .dark)))
                    }
                    .darvisPadding(.regular)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.notchSurface))
                    .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(.white.opacity(DarvisOpacity.edge.value), lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
                }
                .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.field.value))
            }
        }
    }

    private func workingSection(tasks: [TaskRecord], sessions: [AgentInbox.Session]) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            sectionHeader(StatusWord.working, count: tasks.count + sessions.count, color: DarvisTheme.accent(for: .dark))
            ForEach(tasks) { task in
                Button { onSelectTask(task.id) } label: {
                    HStack(spacing: DarvisSpace.compact.value) {
                        AgentGlyph(letter: task.kind.isCodingAgent ? task.kind.agentGlyph : "D",
                                   name: task.kind.agentTitle,
                                   size: DarvisSpace.loose.value,
                                   font: .system(size: DarvisTextSize.caption.value, weight: .semibold))
                            .environment(\.colorScheme, .dark)
                        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                            Text(verbatim: task.title)
                                .darvisFont(.body, weight: .medium)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(verbatim: AgentLiveLine.line(for: task).verb)
                                .darvisFont(.caption)
                                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        TimelineView(.periodic(from: task.createdAt, by: 1)) { ctx in
                            Text(verbatim: AgentLiveCard.elapsed(ctx.date.timeIntervalSince(task.createdAt)))
                                .darvisFont(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(DarvisOpacity.half.value))
                        }
                    }
                    .darvisPadding(.regular)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(.white.opacity(DarvisOpacity.wash.value)))
                    .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
                }
                .buttonStyle(.darvisPress)
            }
            ForEach(sessions) { session in
                Button { onOpenSession?(session) } label: {
                    HStack(spacing: DarvisSpace.compact.value) {
                        AgentGlyph(letter: session.agent == .claude ? "C" : "X",
                                   name: session.agent.name,
                                   size: DarvisSpace.loose.value,
                                   font: .system(size: DarvisTextSize.caption.value, weight: .semibold))
                            .environment(\.colorScheme, .dark)
                        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                            Text(verbatim: "\(session.agent.name) · \(session.folderName)")
                                .darvisFont(.body, weight: .medium)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(verbatim: StatusWord.working)
                                .darvisFont(.caption)
                                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                        }
                        Spacer(minLength: 0)
                        Text("열기")
                            .darvisFont(.caption)
                            .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                    }
                    .darvisPadding(.regular)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(.white.opacity(DarvisOpacity.wash.value)))
                    .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
                }
                .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.field.value))
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int, color: Color) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Text(verbatim: title)
                .darvisFont(.caption, weight: .semibold)
                .foregroundStyle(color)
            Text(verbatim: "\(count)")
                .darvisFont(.caption)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(DarvisOpacity.half.value))
            Spacer(minLength: 0)
        }
    }

    private var emptyLiveState: some View {
        VStack(spacing: DarvisSpace.regular.value) {
            Text("진행 중인 작업 없음")
                .darvisFont(.body, weight: .medium)
                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
            HStack(spacing: DarvisSpace.compact.value) {
                Button("기록") {
                    withAnimation(.easeOut(duration: 0.14)) { tab = .history }
                }
                .buttonStyle(.darvisAction(.secondary, size: .roomy, shape: .capsule))

                Button("새 대화", action: onNewChat)
                    .buttonStyle(.darvisAction(.primary, size: .roomy, shape: .capsule))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func open(_ item: DecisionItem) {
        switch item.source {
        case .taskApproval(let id), .taskInput(let id), .missionPerson(let id):
            onSelectTask(id)
        case .dasksTurn(let cardID):
            onOpenDasks?(cardID)
        case .goal(let id):
            onOpenGoal?(id)
        case .agentSession(let sessionID):
            if let session = inbox.summary.waiting.first(where: { $0.id == sessionID }) {
                onOpenSession?(session)
            } else {
                inbox.openFirst()
            }
        case .agentAsk:
            onNewChat()
        }
    }
}
