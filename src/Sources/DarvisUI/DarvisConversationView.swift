import Foundation
import SwiftUI
import DarvisCore

public struct DarvisConversationView: View {
    @Bindable var model: DarvisViewModel
    private let showsHeader: Bool
    private let presentsPrompts: Bool
    private let showsStarterChips: Bool
    private let computerAddress: String?
    private let onSelectComputer: (() -> Void)?
    private let focusedTaskID: UUID?
    private let scrollRequest: ConversationScrollRequest?
    private let freshSince: Date?
    private let onContentHeightChange: ((CGFloat) -> Void)?
    @State private var scrollContentHeight: CGFloat = 0
    @State private var composerHeight: CGFloat = 0
    @State private var followsLatest = true
    @State private var hasUnreadActivity = false
    @State private var composerRequested = false
    #if os(iOS)
    @State private var topBarWidth: CGFloat = 0
    private let onCall: (() -> Void)?
    private let onTasks: (() -> Void)?
    private let taskBadgeCount: Int
    private let taskBadgeUrgent: Bool
    private let inbox: AgentInboxModel?
    private let courier: PhoneCourierModel?
    #endif
    private let today: PhoneTodayModel?
    private let chatCards: PhoneChatCards?
    private let onOpenMemo: (UUID) -> Void
    @State private var showTurns = false
    @State private var dockScrollRequest: ConversationScrollRequest?
    @State private var dockScrollSerial = 0
    @Environment(\.darvisNotch) private var notch
    @Environment(\.notchWorkspaceProbe) private var probe

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    #if os(iOS)
    public init(model: DarvisViewModel, showsHeader: Bool = true, presentsPrompts: Bool = true,
                showsStarterChips: Bool = false,
                focusedTaskID: UUID? = nil, freshSince: Date? = nil, computerAddress: String? = nil, onSelectComputer: (() -> Void)? = nil,
                onContentHeightChange: ((CGFloat) -> Void)? = nil, today: PhoneTodayModel? = nil,
                scrollRequest: ConversationScrollRequest? = nil, chatCards: PhoneChatCards? = nil,
                onOpenMemo: @escaping (UUID) -> Void = { _ in },
                onCall: (() -> Void)? = nil, onTasks: (() -> Void)? = nil,
                taskBadgeCount: Int = 0, taskBadgeUrgent: Bool = false,
                inbox: AgentInboxModel? = nil, courier: PhoneCourierModel? = nil) {
        self.model = model
        self.chatCards = chatCards
        self.onOpenMemo = onOpenMemo
        self.scrollRequest = scrollRequest
        self.today = today
        self.showsHeader = showsHeader
        self.presentsPrompts = presentsPrompts
        self.showsStarterChips = showsStarterChips
        self.focusedTaskID = focusedTaskID
        self.freshSince = freshSince
        self.computerAddress = computerAddress
        self.onSelectComputer = onSelectComputer
        self.onContentHeightChange = onContentHeightChange
        self.onCall = onCall
        self.onTasks = onTasks
        self.taskBadgeCount = taskBadgeCount
        self.taskBadgeUrgent = taskBadgeUrgent
        self.inbox = inbox
        self.courier = courier
    }
    #else
    public init(model: DarvisViewModel, showsHeader: Bool = true, presentsPrompts: Bool = true,
                showsStarterChips: Bool = false,
                focusedTaskID: UUID? = nil, freshSince: Date? = nil, computerAddress: String? = nil, onSelectComputer: (() -> Void)? = nil,
                onContentHeightChange: ((CGFloat) -> Void)? = nil, today: PhoneTodayModel? = nil,
                scrollRequest: ConversationScrollRequest? = nil, chatCards: PhoneChatCards? = nil,
                onOpenMemo: @escaping (UUID) -> Void = { _ in }) {
        self.model = model
        self.chatCards = chatCards
        self.onOpenMemo = onOpenMemo
        self.scrollRequest = scrollRequest
        self.today = today
        self.showsHeader = showsHeader
        self.presentsPrompts = presentsPrompts
        self.showsStarterChips = showsStarterChips
        self.focusedTaskID = focusedTaskID
        self.freshSince = freshSince
        self.computerAddress = computerAddress
        self.onSelectComputer = onSelectComputer
        self.onContentHeightChange = onContentHeightChange
    }
    #endif

    public var body: some View {
        VStack(spacing: 0) {
            if showsHeader { topBar }
            #if os(iOS)
            if showsHeader && model.showsPreviewMarks {
                HStack {
                    PreviewBadge { model.clearDemo() }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DarvisTheme.horizontalPadding)
                .darvisPadding(.bottom, .tight)
            }
            if let courier { PhoneCourierCard(model: courier) }
            if let inbox {
                PhoneDecisionDock(
                    model: model,
                    inbox: inbox,
                    onJumpToTask: { id in
                        dockScrollSerial += 1
                        dockScrollRequest = ConversationScrollRequest(taskID: id, serial: dockScrollSerial)
                    },
                    onOpenTasks: onTasks,
                    onOpenDasks: { cardID in
                        if let turn = DasksTurnsModel.shared.turns.first(where: { $0.card.id == cardID }) {
                            DasksTurnsModel.shared.focus(turn)
                        }
                        showTurns = true
                    }
                )
            }
            todayCard
            #endif
            conversation
            if notch {
                bottomChrome
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        composerHeight = height
                        reportContentHeight()
                    }
            }
        }
        .background((notch ? Color.clear : DarvisTheme.screen(for: colorScheme)).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !notch { bottomChrome }
        }
        .tint(DarvisTheme.accent(for: colorScheme))
        .onChange(of: probe == nil ? [] : shownTaskIDs, initial: true) { _, ids in probe?.shownTaskIDs = ids }
        .modifier(AnnouncementsWhen(active: showsHeader, model: model))
        .sheet(isPresented: Binding(get: { presentsPrompts && model.showCodexPrompt },
                                    set: { if presentsPrompts { model.showCodexPrompt = $0 } })) {
            CodexPromptSheet(model: model)
                #if os(iOS)
                .phoneTheme()
                #endif
        }
        .sheet(isPresented: Binding(get: { presentsPrompts && !notch && model.showWorkPlan },
                                    set: { if !$0 { model.closeWorkPlan() } })) {
            WorkPlanScreen(model: model)
                #if os(iOS)
                .presentationBackground(DarvisTheme.notchCanvas)
                .preferredColorScheme(.dark)
                #else
                .frame(minWidth: 360, idealWidth: 560, minHeight: 500, idealHeight: 650)
                #endif
        }
        #if os(iOS)
        .fullScreenCover(item: Binding(get: { model.missionWindow }, set: { model.missionWindow = $0 })) { window in
            PhoneMissionWindowView(window: window, model: model, onClose: { model.missionWindow = nil }).phoneTheme()
        }
        .sheet(isPresented: $showTurns) {
            DasksTurnPanel(model: DasksTurnsModel.shared, onBack: { showTurns = false })
                .background(DarvisTheme.notchCanvas.ignoresSafeArea())
                .environment(\.colorScheme, .dark)
                .presentationDetents([.large, .medium])
                .presentationDragIndicator(.visible)
        }
        #endif
        #if os(macOS)
        .frame(minWidth: 360)
        #endif
    }

    #if os(iOS)
    private var topBar: some View {
        ZStack {
            if let onSelectComputer {
                Button(action: onSelectComputer) { PhoneComputerCapsule(model: model, maxWidth: computerCapsuleWidth) }
                    .buttonStyle(.darvisPress)
                    .disabled(!model.canChangeComputer)
                    .accessibilityLabel("실행할 컴퓨터: \(model.connectionLabel)")
                    .accessibilityValue(model.isDemo ? "미리보기" : model.isConnected ? "연결됨" : "연결 안 됨")
                    .accessibilityHint("설정에서 저장한 Mac을 선택합니다")
            } else { ConnectionCapsule(model: model) }
            HStack(spacing: DarvisSpace.tight.value) {
                characterButton
                if let onTasks { tasksButton(action: onTasks) }
                Spacer(minLength: 0)
                if let onCall { PhoneCallButton(action: onCall).disabled(model.isDemo || model.remoteClient == nil) }
                Button {
                    model.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.title2)
                        .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                }
                .accessibilityLabel("설정")
                .accessibilityHint("설정 열기")
                .buttonStyle(.darvisPress)
                .foregroundStyle(.primary)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { topBarWidth = $0 }
        .padding(.horizontal, DarvisTheme.horizontalPadding)
        .darvisPadding(.vertical, .tight)
        .zIndex(1)
    }

    private func tasksButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "checklist")
                .font(.system(size: 20, weight: .regular))  // design-ok:
                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                .overlay(alignment: .topTrailing) {
                    if taskBadgeCount > 0 {
                        Text(verbatim: taskBadgeCount > 9 ? "9+" : "\(taskBadgeCount)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())  // design-ok:
                            .foregroundStyle(DarvisTheme.onAccent(for: colorScheme))
                            .padding(.horizontal, 4)  // design-ok:
                            .frame(minWidth: 16, minHeight: 16)  // design-ok:
                            .background(Capsule().fill(taskBadgeUrgent ? DarvisTheme.attention(for: colorScheme) : DarvisTheme.accent(for: colorScheme)))
                            .offset(x: -4, y: 5)  // design-ok:
                    }
                }
        }
        .buttonStyle(.darvisPress)
        .foregroundStyle(.primary)
        .accessibilityLabel(taskBadgeCount > 0 ? "작업, \(taskBadgeCount)개" : "작업")
        .accessibilityHint("작업 목록 열기")
    }

    private var computerCapsuleWidth: CGFloat {
        guard topBarWidth > 0 else { return 220 }
        return max(120, min(220, topBarWidth - 2 * (44 + 4 + 44 + 8)))
    }

    @ViewBuilder private var todayCard: some View {
        if let today, let card = today.card(turns: DasksTurnsModel.shared.turns, tasks: model.tasks) {
            PhoneTodayCard(today: card, now: today.now, calendar: today.calendar, onTurn: { showTurns = true },
                           onClose: { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { today.dismiss() } })
                .padding(.horizontal, DarvisTheme.horizontalPadding)
                .darvisPadding(.bottom, .compact)
                .transition(.opacity)
        }
    }

    private var characterButton: some View {
        DarvisTiltCharacter(model: model, diameter: 36).frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
    }
    #else
    private var topBar: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            #if os(iOS)
            DarvisTiltCharacter(model: model, diameter: 36).frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
            #endif
            if model.showsPreviewMarks { PreviewBadge { model.clearDemo() } }
            Button { model.openWorkPlan() } label: {
                Image(systemName: "list.bullet.rectangle").frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
            }.buttonStyle(.plain).accessibilityLabel("작업 묶음 만들기").disabled(!model.canChangeComputer || model.isDemo)
            Spacer(minLength: 0)
            if let onSelectComputer {
                Button(action: onSelectComputer) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        ConnectionCapsule(model: model)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }.frame(minHeight: DarvisTarget.minimum)
                }
                .buttonStyle(.darvisPress)
                .help(computerAddress ?? "")
                .disabled(!model.canChangeComputer)
                .accessibilityLabel("실행할 컴퓨터: \(model.connectionLabel), \(computerAddress ?? "연결 없음")")
                .accessibilityHint("저장한 Mac을 선택합니다")
            } else { ConnectionCapsule(model: model) }
            Spacer(minLength: 0)
            Button {
                model.showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
            }
            .accessibilityLabel("설정")
            .accessibilityHint("설정 열기")
            .buttonStyle(.darvisPress)
            .foregroundStyle(.primary)
        }
        .padding(.horizontal, DarvisTheme.horizontalPadding)
        .darvisPadding(.vertical, .tight)
    }

    #endif

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                Group {
                    if isEmpty {
                        if notch {
                            NotchEmptyState(model: model, showsStarterChips: showsStarterChips)
                        } else {
                            #if os(iOS)
                            EmptyConversation(model: model, canListen: canListen, onCall: onCall)
                                .frame(maxWidth: .infinity)
                                .containerRelativeFrame(.vertical)
                            #else
                            EmptyConversation(model: model, canListen: canListen)
                                .frame(maxWidth: .infinity)
                                .containerRelativeFrame(.vertical)
                            #endif
                        }
                    } else {
                        LazyVStack(alignment: .leading, spacing: Self.turnSpacing) {
                            ForEach(timeline) { item in
                                switch item {
                                case .message(let message):
                                    VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                                        MessageBubble(message: message, attachments: attachments(for: message))
                                            #if os(iOS)
                                            .phoneEntrance("message-\(message.id)", createdAt: message.createdAt, offset: 22,
                                                           scale: message.role == .user ? 0.96 : 1, anchor: .bottomTrailing)
                                            #endif
                                        if message.role != .user,
                                           let directive = DarvisBrowserHandoffDirective.extract(from: message.text).directive {
                                            InlineDarvisBrowserHandoffCard(directive: directive) { resumeText in
                                                let preservedDraft = model.draft
                                                model.draft = resumeText
                                                model.send()
                                                model.draft = preservedDraft
                                            }
                                        }
                                    }
                                case .work(let task) where task.kind == .workPlan:
                                    WorkPlanCard(task: task, model: model).id(task.id)
                                case .work(let task) where task.kind == .mission:
                                    MissionCard(task: task, marksPreview: model.showsPreviewMarks, isPreview: model.isDemo,
                                                canCancel: model.reachesMac && !model.isBusy && !model.isListening,
                                                onCancel: { model.cancel(task: task) },
                                                onWindow: model.offersMissionWindow ? { model.openMissionWindow(task) } : nil)
                                    .id(task.id)
                                    .transition(notch ? DarvisNotchMotion.swap(reduceMotion: reduceMotion) : .identity)
                                case .work(let task):
                                    TaskCard(
                                        model: model,
                                        task: task,
                                        marksPreview: model.showsPreviewMarks,
                                        isPreview: model.isDemo,
                                        isAnswering: model.answeringTaskID == task.id,
                                        allowsInteraction: model.reachesMac && !model.isBusy && !model.isListening,
                                        onCancel: { model.cancel(task: task) },
                                        onAnswer: { model.answer(task: task, answers: $0) }
                                    )
                                    .id(task.id)
                                    .transition(notch ? DarvisNotchMotion.swap(reduceMotion: reduceMotion) : .identity)
                                case .chat(let card):
                                    if let chatCards {
                                        PhoneChatCardView(card: card, cards: chatCards, onOpenMemo: onOpenMemo).id(card.id)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, notch ? DarvisTheme.notchInset : DarvisTheme.horizontalPadding)
                        .darvisPadding(.top, .compact)
                        .darvisPadding(.bottom, .regular)
                        .animation(notch && !reduceMotion ? DarvisNotchMotion.swapTiming : nil, value: focusedTaskID)
                    }
                }
                #if os(iOS)
                PhoneCallEndLine(model: model)
                #endif
                LiveDarvisBrowserWaitingBanner { resumeText in
                    let preservedDraft = model.draft
                    model.draft = resumeText
                    model.send()
                    model.draft = preservedDraft
                }
                .padding(.horizontal, notch ? DarvisTheme.notchInset : DarvisTheme.horizontalPadding)
                .darvisPadding(.bottom, .compact)
                Color.clear
                    .frame(height: 1)
                    .id(Self.endAnchor)
                }
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                    guard notch else { return }
                    scrollContentHeight = height
                    reportContentHeight()
                }
            }
            .modifier(PhoneKeyboardDismissal(active: !notch))
            .defaultScrollAnchor(focusedTaskID == nil ? .bottom : .top, for: .initialOffset)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 80
            } action: { _, nearBottom in
                followsLatest = nearBottom
                if nearBottom { hasUnreadActivity = false }
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { model.refresh() }
            .onChange(of: scrollToken) { _, _ in
                if followsLatest { scrollToEnd(proxy) }
                else { hasUnreadActivity = true }
            }
            .overlay(alignment: .bottom) {
                if hasUnreadActivity {
                    Button {
                        hasUnreadActivity = false
                        scrollToEnd(proxy)
                    } label: {
                        Label("새 활동 보기", systemImage: "arrow.down")
                            .font(.callout.weight(.medium)).darvisPadding(.horizontal, .roomy).frame(minHeight: DarvisTarget.minimum)
                    }.buttonStyle(.darvisGlass(Capsule())).darvisPadding(.bottom, .compact)
                }
            }
            .onChange(of: model.followUpTaskID) { _, id in
                guard let id, model.selectedFollowUpTask != nil else { return }
                let jump = { proxy.scrollTo(id, anchor: UnitPoint.top) }
                if reduceMotion { jump() }
                else { withAnimation(.easeOut(duration: 0.22), jump) }
            }
            .onChange(of: focusedTaskID) { _, id in
                if id != nil, let anchor = focusAnchorID { proxy.scrollTo(anchor, anchor: .top) }
            }
            .onAppear {
                if let anchor = focusAnchorID, anchor != timeline.first?.id { proxy.scrollTo(anchor, anchor: .top) }
            }
            .onChange(of: scrollRequest) { _, request in
                guard let request else { return }
                let jump = { proxy.scrollTo(request.taskID, anchor: UnitPoint.top) }
                if reduceMotion { jump() }
                else { withAnimation(.easeOut(duration: 0.22), jump) }
            }
            .onChange(of: dockScrollRequest) { _, request in
                guard let request else { return }
                let jump = { proxy.scrollTo(request.taskID, anchor: UnitPoint.top) }
                if reduceMotion { jump() }
                else { withAnimation(.easeOut(duration: 0.22), jump) }
            }
            .modifier(DecisionScroll(proxy: proxy, token: pendingDecision, taskID: focusedTaskID, reduceMotion: reduceMotion))
        }
    }

    private var bottomChrome: some View {
        ConversationBottomChrome(
            model: model,
            isEmpty: isEmpty,
            canListen: canListen,
            decisionToken: decisionToken,
            focusedTaskID: focusedTaskID,
            presentsPrompts: presentsPrompts,
            composerRequested: $composerRequested
        )
    }

    private var isEmpty: Bool {
        freshSince != nil ? timeline.isEmpty : model.messages.isEmpty && model.tasks.isEmpty && (chatCards?.cards.isEmpty ?? true)
    }

    private var decisionToken: String? {
        if notch { return pendingDecision }
        return model.lastTask(where: { $0.showsApproval || $0.showsInput }).map { "\($0.id)-\($0.pendingApproval?.id.uuidString ?? $0.pendingInput?.id.uuidString ?? "")" }
    }

    private func reportContentHeight() {
        guard notch, scrollContentHeight > 0, composerHeight > 0 else { return }
        onContentHeightChange?(scrollContentHeight + composerHeight)
    }

    private var canListen: Bool {
        model.reachesMac && model.answerSpeechTarget == nil && (!model.isBusy || model.isPreparingSpeech || model.isFinishingSpeech)
    }

    private var shownTaskIDs: [UUID] {
        timeline.compactMap { if case .work(let task) = $0 { task.id } else { nil } }
    }

    private var focusAnchorID: UUID? {
        guard let focusedTaskID else { return nil }
        let rows = timeline
        guard let card = rows.firstIndex(where: { $0.id == focusedTaskID }) else { return focusedTaskID }
        if card > 0, case .message(let message) = rows[card - 1], message.role == .user { return message.id }
        return focusedTaskID
    }

    private var timeline: [TimelineItem] {
        if let focusedTaskID, let task = model.task(id: focusedTaskID) {
            return TimelineItem.inserting(chatCards?.cards ?? [], into: TimelineItem.focused(task, in: model.tasks),
                                          since: task.createdAt)
        }
        let rows = freshSince == nil
            ? model.cachedBaseTimeline()
            : TimelineItem.timeline(messages: model.messages, tasks: model.tasks, since: freshSince)
        return TimelineItem.inserting(chatCards?.cards ?? [], into: rows, since: freshSince)
    }

    private func attachments(for message: ConversationMessage) -> [PointingAttachment] {
        guard message.role == .user else { return [] }
        let found = model.attachments(forMessageID: message.id)
        guard !found.isEmpty, PointingMarkers.markers(in: message.text).first != nil else { return [] }
        return found
    }

    private var scrollToken: String {
        let last = model.tasks.last
        return [
            "\(model.messages.count)",
            "\(model.tasks.count)",
            "\(chatCards?.cards.count ?? 0)",
            last?.progress ?? "",
            last?.status.title ?? "",
            "\(last?.result?.count ?? 0)",
            "\(last?.error?.count ?? 0)",
            "\(last?.mission?.rows.count ?? 0)",
            last?.mission?.narration ?? ""
        ].joined(separator: "|")
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        guard !isEmpty else { return }
        let jump = { proxy.scrollTo(Self.endAnchor, anchor: UnitPoint.bottom) }
        if reduceMotion {
            jump()
        } else {
            withAnimation(.easeOut(duration: 0.22), jump)
        }
    }

    private static let endAnchor = "darvis-end"

    #if os(iOS)
    private static let turnSpacing: CGFloat = 12
    #else
    private static let turnSpacing: CGFloat = 4
    #endif

    static func decisionAnchor(_ id: UUID) -> String { "darvis-decision-\(id.uuidString)" }

    private var pendingDecision: String? {
        guard notch, let focusedTaskID, let task = model.task(id: focusedTaskID) else { return nil }
        if task.status == .awaitingApproval, let approval = task.pendingApproval { return "\(task.id)-\(approval.id)" }
        if task.status == .awaitingInput, let input = task.pendingInput { return "\(task.id)-\(input.id)" }
        return nil
    }
}

private struct ConversationBottomChrome: View {
    @Bindable var model: DarvisViewModel
    let isEmpty: Bool
    let canListen: Bool
    let decisionToken: String?
    let focusedTaskID: UUID?
    let presentsPrompts: Bool
    @Binding var composerRequested: Bool
    @Environment(\.darvisNotch) private var notch
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    private var canSend: Bool {
        let hasDraft = !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasDraft && (model.reachesMac || model.canQueueOffline) && !model.isBusy && !model.isListening
    }

    private var composerAnimation: Animation? {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return presentsPrompts ? DarvisNotchMotion.stagger(2, reduceMotion: false) : DarvisNotchMotion.contentsOut
    }

    var body: some View {
        VStack(spacing: DarvisSpace.compact.value) {
            if model.showsDisconnected && !isEmpty {
                HStack(spacing: DarvisSpace.regular.value) {
                    Label("Mac 끊김", systemImage: "wifi.exclamationmark")
                        .font(.callout).foregroundStyle(.darvisSecondary)
                        .symbolRenderingMode(.hierarchical)
                    Spacer(minLength: 0)
                    Button("연결하기") { model.openSettings(page: .connections) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
            if !model.outboxItems.isEmpty { PhoneOutboxList(model: model) }
            #if os(iOS)
            if let ask = model.outboxItems.last(where: { model.asksMacStatus($0.text) }) {
                PhoneMacStatusCards(model: model, key: ask.id)
            }
            #endif
            if let error = model.errorMessage, !error.isEmpty {
                Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.caption)
                    .foregroundStyle(DarvisTheme.error(for: colorScheme))
                    .symbolRenderingMode(.hierarchical)
                    .darvisPadding(.regular)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius, style: .continuous)
                            .fill(DarvisTheme.error(for: colorScheme).opacity(DarvisOpacity.line.value))
                    )
            }
            if decisionToken != nil && !composerRequested && model.draft.isEmpty && !model.isListening {
                HStack {
                    Spacer(minLength: 0)
                    Button { composerRequested = true } label: {
                        Label("새로 쓰기", systemImage: "square.and.pencil").font(.callout)
                    }
                    .buttonStyle(.bordered).controlSize(.regular)
                    .disabled(model.isDemo)
                    .accessibilityHint("확인 중인 작업과 별개로 새 대화 쓰기")
                }
                .opacity(!notch || presentsPrompts ? 1 : 0)
            } else {
                ComposerBar(model: model, canSend: canSend, canListen: canListen, shownTaskID: focusedTaskID)
                    .opacity(!notch || presentsPrompts ? 1 : 0)
                    .offset(y: notch && !presentsPrompts && !reduceMotion ? -8 : 0)
                    .animation(notch ? composerAnimation : nil, value: presentsPrompts)
            }
        }
        .onChange(of: decisionToken) { _, _ in composerRequested = false }
        .padding(.horizontal, notch ? DarvisTheme.notchInset : DarvisTheme.horizontalPadding)
        .darvisPadding(.top, .compact)
        .padding(.bottom, notch ? 0 : DarvisSpace.compact.value)
        .background(notch ? Color.clear : DarvisTheme.screen(for: colorScheme))
    }
}

public struct ConversationScrollRequest: Equatable, Sendable {
    public var taskID: UUID
    public var serial: Int
    public init(taskID: UUID, serial: Int) { self.taskID = taskID; self.serial = serial }
}
