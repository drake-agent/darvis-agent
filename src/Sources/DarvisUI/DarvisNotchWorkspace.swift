import SwiftUI
import DarvisCore

public struct DarvisNotchWorkspace: View {
    @Bindable var model: DarvisViewModel
    let expanded: Bool
    let presentsPrompts: Bool
    let onContentHeightChange: ((CGFloat) -> Void)?
    let onTrayHeightChange: ((CGFloat) -> Void)?
    @Bindable private var inbox: AgentInboxModel
    private let dasks: DasksTurnsModel?
    private let goals: [Goal]
    private let offers: PlateOfferDesk?
    private let onOpenDasks: ((String) -> Void)?
    private let onOpenGoal: ((UUID) -> Void)?
    private let onOpenSession: ((AgentInbox.Session) -> Void)?
    @Binding private var selectedTaskID: UUID?
    @AppStorage(WorkerChips.setting) private var showsWorkerChips: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    public init(model: DarvisViewModel, expanded: Bool, presentsPrompts: Bool, selectedTaskID: Binding<UUID?>,
                onContentHeightChange: ((CGFloat) -> Void)? = nil, onTrayHeightChange: ((CGFloat) -> Void)? = nil,
                inbox: AgentInboxModel = .shared, dasks: DasksTurnsModel? = nil, goals: [Goal] = [],
                offers: PlateOfferDesk? = nil, onOpenDasks: ((String) -> Void)? = nil, onOpenGoal: ((UUID) -> Void)? = nil,
                onOpenSession: ((AgentInbox.Session) -> Void)? = nil) {
        self.model = model
        self.inbox = inbox
        self.dasks = dasks
        self.goals = goals
        self.offers = offers
        self.onOpenDasks = onOpenDasks
        self.onOpenGoal = onOpenGoal
        self.onOpenSession = onOpenSession
        self.expanded = expanded
        self.presentsPrompts = presentsPrompts
        self._selectedTaskID = selectedTaskID
        self.onContentHeightChange = onContentHeightChange
        self.onTrayHeightChange = onTrayHeightChange
    }

    private var currentID: UUID? { Self.currentTaskID(model: model, selected: selectedTaskID) }

    package static func currentTaskID(model: DarvisViewModel, selected: UUID?) -> UUID? {
        if let selected, model.tasks.contains(where: { $0.id == selected }) { return selected }
        if model.freshConversationSince != nil { return attentionTaskID(model) }
        return attentionTaskID(model) ?? model.tasks.last?.id
    }

    private var attentionTaskID: UUID? { Self.attentionTaskID(model) }
    private static func attentionTaskID(_ model: DarvisViewModel) -> UUID? {
        if let id = model.lastTask(where: { $0.showsApproval || $0.showsInput })?.id { return id }
        return model.tasks.last(where: {
            !$0.status.isTerminal && !($0.mission?.needsPerson?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        })?.id
    }

    @State private var contentHeight: CGFloat?

    package struct NotchRow: Equatable, Sendable {
        package let showsControls: Bool
        package let height: CGFloat
    }

    package static func notchRow(speaking: Bool, isDemo: Bool) -> NotchRow {
        NotchRow(showsControls: speaking || isDemo, height: 44)
    }

    private var row: NotchRow { Self.notchRow(speaking: model.isSpeaking, isDemo: model.isDemo) }
    private var showsControls: Bool { row.showsControls }

    private var chips: [WorkerChips.Chip] { showsWorkerChips ? WorkerChips.chips(in: model.tasks) : [] }
    private var showsChips: Bool { !chips.isEmpty }
    private var traySnapshot: DecisionTray.Snapshot {
        let activeOffer = offers.flatMap { $0.alreadyStarted ? nil : $0.current }
        return DecisionTray.snapshot(.init(
            tasks: model.tasks,
            asks: inbox.asks,
            sessions: inbox.summary.waiting,
            dasks: dasks?.enabled == true ? (dasks?.turns ?? []) : [],
            goals: goals,
            offer: activeOffer,
            now: usageTick
        ))
    }
    private var showsTray: Bool {
        let snap = traySnapshot
        return snap.hasWaiting || (snap.offer != nil && snap.offer?.needsAlex == false && offers != nil)
    }
    @State private var trayHeight: CGFloat = 0

    @State private var usageTick = Date()
    @State private var prLineHeight: CGFloat = 0
    private var quietToday: [TaskRecord] { Attention.quietToday(model.tasks, now: usageTick) }
    @State private var quietRowHeight: CGFloat = 0

    package static func chipsBand(model: DarvisViewModel, chipsOn: Bool, inboxShown: Bool = false, askHeight: CGFloat = 0,
                                  trayHeight: CGFloat = 0, now: Date = Date()) -> Range<CGFloat>? {
        guard chipsOn, !WorkerChips.chips(in: model.tasks, now: now).isEmpty else { return nil }
        let row = notchRow(speaking: model.isSpeaking, isDemo: model.isDemo)
        let top = (row.showsControls ? row.height : 0) + (trayHeight > 0 ? trayHeight : (inboxShown ? NotchAgentInboxRow.height : 0) + askHeight)
        return top..<(top + NotchWorkerChipsRow.height)
    }

    private var topTrayAndReceiptHeight: CGFloat {
        (showsTray ? trayHeight : 0) + (inbox.receipt == nil ? 0 : AgentDecisionReceiptRow.height)
    }

    private func reportHeight() {
        let topBand = topTrayAndReceiptHeight
        onTrayHeightChange?(topBand)
        guard let contentHeight else { return }
        onContentHeightChange?(contentHeight + (showsControls ? row.height : 0) + (showsChips ? NotchWorkerChipsRow.height : 0)
                               + (model.prLineOffer != nil ? prLineHeight : 0)
                               + topBand
                               + (quietToday.isEmpty ? 0 : quietRowHeight))
    }

    public var body: some View {
        let tray = traySnapshot
        let trayVisible = tray.hasWaiting || (tray.offer != nil && tray.offer?.needsAlex == false && offers != nil)
        VStack(spacing: 0) {
            if showsControls {
                HStack {
                    Spacer()
                    if model.isSpeaking {
                        Button { model.stopSpeaking() } label: {
                            Label("읽기 중지", systemImage: "stop.fill")
                                .font(.callout).frame(minHeight: 44)
                        }.buttonStyle(.darvisPress).fixedSize()
                    }
                    if model.isDemo {
                        Text("미리보기").font(.caption).foregroundStyle(.darvisSecondary)
                    }
                }
                .padding(.horizontal, DarvisTheme.notchInset)
            }
            if trayVisible {
                NotchDecisionTray(
                    snapshot: tray,
                    model: model,
                    inbox: inbox,
                    dasks: dasks,
                    offers: offers,
                    selectedTaskID: currentID,
                    onSelectTask: { selectedTaskID = $0 },
                    onOpenDasks: onOpenDasks,
                    onOpenGoal: onOpenGoal,
                    onOpenSession: { session in
                        if let onOpenSession { onOpenSession(session) } else { inbox.open?(session) }
                    }
                )
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { trayHeight = $0; reportHeight() }
                .transition(.opacity)
            }
            if let receipt = inbox.receipt {
                AgentDecisionReceiptRow(receipt: receipt).transition(.opacity)
            }
            if showsChips {
                NotchWorkerChipsRow(chips: chips, selectedID: currentID, reduceMotion: reduceMotion) { selectedTaskID = $0 }
                    .transition(.opacity)
            }
            if let offer = model.prLineOffer {
                PRLineOfferCard(model: model, offer: offer)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { prLineHeight = $0; reportHeight() }
                    .transition(.opacity)
            }
                DarvisConversationView(model: model, showsHeader: false, presentsPrompts: presentsPrompts,
                                       showsStarterChips: !trayVisible,
                                       focusedTaskID: currentID,
                                       freshSince: currentID == nil ? model.freshConversationSince : nil,
                                       onContentHeightChange: { contentHeight = $0; reportHeight() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            let quiet = quietToday
            if !quiet.isEmpty {
                NotchQuietDoneRow(quiet: quiet, seen: Attention.seenToday(model.tasks, now: usageTick)) { selectedTaskID = $0 }
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { quietRowHeight = $0; reportHeight() }
                    .transition(.opacity)
            }
        }
        .onChange(of: showsControls) { _, _ in reportHeight() }
        .onChange(of: showsChips) { _, _ in reportHeight() }
        .task(id: tray.nextExpiry) {
            while !Task.isCancelled {
                let now = Date()
                let wait: TimeInterval
                if let expiry = tray.nextExpiry {
                    wait = min(60, max(0.2, expiry.timeIntervalSince(now) + 0.05))
                } else {
                    wait = 60
                }
                try? await Task.sleep(for: .seconds(wait))
                usageTick = Date()
            }
        }
        .onChange(of: showsTray) { _, active in
            if !active { trayHeight = 0 }
            reportHeight()
        }
        .onChange(of: model.prLineOffer == nil) { _, _ in reportHeight() }
        .onChange(of: inbox.receipt == nil) { _, _ in reportHeight() }
        .onChange(of: quietToday.isEmpty) { _, _ in reportHeight() }
        .onChange(of: model.taskFlags) { _, _ in usageTick = Date() }
        .onChange(of: inbox.asks.count) { _, _ in usageTick = Date() }
        .onChange(of: selectedTaskID, initial: true) { _, id in model.panelSelectedTaskID = id }
        .onChange(of: model.followUpTaskID) { _, id in
            if let id { selectedTaskID = id }
        }
        .onChange(of: model.freshConversationSince) { _, since in
            if since != nil { selectedTaskID = nil }
        }
        .onChange(of: model.viewTaskRequest) { _, id in
            guard let id else { return }
            selectedTaskID = id
            model.consumeViewTaskRequest()
        }
        .onChange(of: model.lastSubmittedTaskID) { _, id in
            selectedTaskID = id
        }
        .onChange(of: attentionTaskID) { _, id in
            if let id { selectedTaskID = id }
        }
    }

}
