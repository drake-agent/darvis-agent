#if os(macOS)
import SwiftUI
import AppKit
import DarvisCore

extension CallLayout {
    package static func resolved(_ auto: CallLayout, canvas: Bool, desktop: Bool, lite: Bool,
                                 ladder: CallLiteLadder.Step = .notch) -> CallLayout {
        guard canvas, !lite, !desktop, auto != .column else { return resolved(auto, desktop: desktop, lite: lite, ladder: ladder) }
        return .canvas
    }
}

package struct CallCanvasCard: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let said: String
    package let status: TaskStatus
    package let result: String?
    package let at: Date
    package let hasWork: Bool
    package var task: UUID? = nil

    package static func cards(in tasks: [TaskRecord], since: Date, skipping: Set<UUID> = []) -> [CallCanvasCard] {
        let work = CallWorkPanel.turn(in: tasks, since: since)?.id
        func firstLine(_ text: String?) -> String? {
            text?.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map(String.init)
        }
        var cards: [(card: CallCanvasCard, task: UUID)] = []
        for task in tasks where task.kind == .conversation && !skipping.contains(task.id) {
            let said = task.messages.indices.filter { task.messages[$0].role == .user }
            guard !said.isEmpty else {
                guard task.createdAt >= since else { continue }
                cards.append((CallCanvasCard(id: task.id, said: task.prompt.trimmingCharacters(in: .whitespacesAndNewlines), status: task.status,
                                             result: firstLine(task.result), at: task.createdAt, hasWork: false, task: task.id), task.id))
                continue
            }
            for (order, index) in said.enumerated() where task.messages[index].createdAt >= since {
                let message = task.messages[index]
                let last = order == said.count - 1
                let until = last ? task.messages.endIndex : said[order + 1]
                let answer = task.messages[(index + 1)..<until].last { $0.role == .assistant }?.text
                cards.append((CallCanvasCard(id: message.id, said: message.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                             status: last ? task.status : .completed, result: firstLine(answer ?? (last ? task.result : nil)),
                                             at: message.createdAt, hasWork: false, task: task.id), task.id))
            }
        }
        cards.sort { $0.card.at < $1.card.at }
        return Self.markWork(cards, work: work)
    }

    package static func working(in tasks: [TaskRecord], since: Date, skipping: Set<UUID> = []) -> Int {
        CallCanvasTopBarState.make(in: tasks, since: since, skipping: skipping).items.count
    }

    package struct Pill: Identifiable, Equatable, Sendable {
        package let id: UUID
        package let text: String
        package let status: TaskStatus
        package let at: Date
    }

    package static func pills(in tasks: [TaskRecord], since: Date, skipping: Set<UUID> = [], count: Int) -> [Pill] {
        let turns = cards(in: tasks, since: since, skipping: skipping).map { Pill(id: $0.id, text: short($0.said), status: $0.status, at: $0.at) }
        let jobs = codingJobs(in: tasks, since: since).map { Pill(id: $0.id, text: short("\($0.kind.agentTitle) · \($0.title)"), status: $0.status, at: $0.createdAt) }
        return Array((turns + jobs).sorted { $0.at < $1.at }.suffix(count))
    }

    static func codingJobs(in tasks: [TaskRecord], since: Date) -> [TaskRecord] {
        tasks.filter { $0.kind.isCodingAgent && $0.createdAt >= since }
    }

    package static func short(_ said: String) -> String {
        guard !said.isEmpty else { return "—" }
        return said.count > CallCanvasMetrics.pillText ? String(said.prefix(CallCanvasMetrics.pillText)) + "…" : said
    }

    private static func markWork(_ list: [(card: CallCanvasCard, task: UUID)], work: UUID?) -> [CallCanvasCard] {
        var cards = list
        guard let work, let index = cards.lastIndex(where: { $0.task == work }) else { return cards.map(\.card) }
        let card = cards[index].card
        cards[index].card = CallCanvasCard(id: card.id, said: card.said, status: card.status, result: card.result, at: card.at, hasWork: true, task: card.task)
        return cards.map(\.card)
    }
}

package enum CallCanvasMetrics {
    static let cardWidth: CGFloat = CallCanvasNodeMetrics.nodeWidth
    static let cardStep: CGFloat = CallCanvasNodeMetrics.nodeWidth + CallCanvasNodeMetrics.columnGap
    static let origin = CGPoint(x: 40, y: 32)
    static let panelSize = CGSize(width: 460, height: 400)
    static let panelTop: CGFloat = CallCanvasNodeMetrics.turnHeight + CallCanvasNodeMetrics.rowGap
    static let dotStep: CGFloat = 22
    static let lineHeight: CGFloat = 56
    static let lineWidth: CGFloat = 680
    static let lineFace: CGFloat = 32
    static let pills = 2
    package static let pillText = 28
    static let faceID = "call-face"
    package static let morph = Animation.timingCurve(0.5, 0, 0.2, 1, duration: 0.5)
}

struct CallCanvasBadge: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState

    var body: some View {
        let running = CallCanvasCard.working(in: model.tasks, since: call.since, skipping: Set(model.callChatRecords.map(\.id)))
        if running > 0 {
            Text("\(running)")
                .font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(CallPalette.onAccent)
                .frame(minWidth: 16, minHeight: 16)
                .background(Circle().fill(CallPalette.corona))
                .offset(x: DarvisSpace.tight.value, y: -DarvisSpace.tight.value)
                .allowsHitTesting(false)
                .accessibilityLabel("\(StatusWord.working) \(running)")
                .transition(.opacity)
        }
    }
}

package struct CallCanvasView<Work: View>: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let caption: String
    let faceState: DarvisCharacterState
    let color: DarvisRGB
    let faceSpace: Namespace.ID
    let avatar: String?
    let onMute: () -> Void
    let onEnd: () -> Void
    let work: Work
    @State private var viewport = CallCanvasViewport()
    @State private var width: CGFloat = 0
    @State private var size: CGSize = .zero
    @State private var expiryTick = Date()
    @State private var expandedDeliverables: Set<UUID> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(model: DarvisViewModel, call: CallWindowState, caption: String, faceState: DarvisCharacterState, color: DarvisRGB,
                 faceSpace: Namespace.ID, avatar: String? = nil, onMute: @escaping () -> Void, onEnd: @escaping () -> Void, @ViewBuilder work: () -> Work) {
        self.model = model; self.call = call; self.caption = caption; self.faceState = faceState; self.color = color
        self.faceSpace = faceSpace; self.avatar = avatar; self.onMute = onMute; self.onEnd = onEnd; self.work = work()
    }

    private var pillList: [CallCanvasCard.Pill] {
        CallCanvasCard.pills(in: model.tasks, since: call.since, skipping: Set(model.callChatRecords.map(\.id)), count: CallCanvasMetrics.pills)
    }

    private var cards: [CallCanvasCard] {
        CallCanvasCard.cards(in: model.tasks, since: call.since, skipping: Set(model.callChatRecords.map(\.id)))
    }

    private func home(asking: Bool) -> CallCanvasViewport {
        var start = CallCanvasViewport()
        start.pan.height += CallCanvasTopBarMetrics.clearance
        if asking { start.pan.height += CallCanvasAskMetrics.band }
        return start
    }

    private struct Shown {
        let cards: [CallCanvasCard]
        let board: CallCanvasBoardContent
        let jobs: [TaskRecord]
        let since: Date
        let seen: [UUID: URL]
        let compares: [CompareRun]
        let unblocked: [CallCanvasAgent]
        let variants: [CallCanvasVariantRow]
        let agents: [CallCanvasAgent]
        let deliverables: [CanvasDeliverable]
        let pages: [LivePage]
        let edges: [CanvasEdge]
        let all: [CallCanvasAgent]
        let asks: [CallCanvasAsk]
    }

    private var shown: Shown {
        let cards = cards
        let board = CallCanvasBoardContent(board: call.canvasBoard, tasks: model.tasks, since: call.since, pictures: call.canvasBoardPictures)
        let jobs = board.jobs, since = board.since
        let seen = call.appPreviewsSeen.merging(board.savedFrames) { live, _ in live }
        let all = CallCanvasAgent.agents(in: jobs, since: since)
        let compares = CanvasCompare.groups(in: jobs, since: since)
        let unblocked = CanvasCompare.excluding(all, compares)
        let variants = CallCanvasVariantRow.rows(in: jobs, since: since, seen: seen)
        let inRows = CallCanvasVariantRow.shown(variants)
        let now = call.frozenNow ?? expiryTick
        let deliverables = CanvasDesk.deliverables(in: jobs, since: since, now: now, excludingTaskIDs: inRows)
        let pages = board.pages(call.canvasPages)
        return Shown(cards: cards, board: board, jobs: jobs, since: since, seen: seen, compares: compares, unblocked: unblocked,
                     variants: variants, agents: unblocked.filter { !inRows.contains($0.id) }, deliverables: deliverables, pages: pages,
                     edges: CanvasGraph.edges(cards: cards, agents: unblocked, pages: pages, tasks: model.tasks, compares: compares),
                     all: all,
                     asks: CallCanvasAsk.asks(cards: cards, agents: all, tasks: model.tasks, compares: compares, waited: model.approvalShownAt))
    }

    private func detail(_ shown: Shown) -> CanvasDetail? {
        guard let target = call.canvasDetail else { return nil }
        return CanvasDetail.make(target, cards: shown.cards, agents: shown.all, pages: shown.pages, tasks: model.tasks,
                                 edges: shown.edges, compares: shown.compares, now: call.frozenNow ?? Date())
    }

    package var body: some View {
        let shown = shown
        let now = call.frozenNow ?? expiryTick
        let nextExpiry = call.frozenNow == nil ? CanvasDesk.nextExpiry(in: shown.jobs, now: now) : nil
        let canvasTray = DecisionTray.snapshot(.init(
            tasks: shown.jobs,
            asks: call.isStill ? [] : AgentInboxModel.shared.asks,
            sessions: call.isStill ? [] : AgentInboxModel.shared.summary.waiting,
            now: now
        ))
        let detail = detail(shown)
        let asking = !shown.asks.isEmpty
        CanvasSurface(viewport: $viewport, lift: CallCanvasMetrics.lineHeight + DarvisSpace.compact.value, home: { _ in home(asking: asking) },
                      frozen: detail != nil || call.canvasBrowser.focusedTileID != nil,
                      coveredTop: CallCanvasTopBarMetrics.clearance,
                      onUserPan: {
                          if call.canvasBrowser.runState.isActive { call.canvasBrowser.autoFollow = false }
                      }) { viewport in
            world(shown, scale: viewport.scale)
        } over: { viewport in
            ZStack {
                CallCanvasPenLayer(pen: call.canvasPen, viewport: viewport)
                if !call.canvasRouteChips.isEmpty || call.canvasContextNote != nil {
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        CallCanvasRouteChips(chips: call.canvasRouteChips, context: call.canvasContextNote, nodes: call.canvasPen.nodes, viewport: viewport,
                                             now: call.frozenNow ?? context.date)
                    }
                }
            }
        } accessory: {
            ZStack {
                CallCanvasTopBar(model: model, call: call, now: now)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .darvisPadding(.regular)
                if let since = call.canvasSince, !since.isDone {
                    CallCanvasSinceChip(since: since, onNext: nextChange)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, CallCanvasTopBarMetrics.clearance)
                        .transition(.opacity)
                }
                VStack(alignment: .trailing, spacing: DarvisSpace.compact.value) {
                    CanvasBrowserActivityPanel(workspace: call.canvasBrowser, frozenNow: call.frozenNow,
                                               isStill: call.isStill, onFocusTile: { focusBrowserTile($0) })
                    if call.canvasViewMode == .deliverables && canvasTray.hasWaiting {
                        CallCanvasDecisionHUD(
                            snapshot: canvasTray,
                            onFocusTask: { focusCanvasTask($0, deliverables: shown.deliverables) },
                            onOpenExternal: { openExternalDecision($0) }
                        )
                    }
                    if call.canvasBoard != nil {
                        CallCanvasBriefPanel(brief: call.canvasBoard?.brief ?? CanvasBoardBrief(), call: call)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .darvisPadding(.regular)
                .padding(.top, CallCanvasTopBarMetrics.clearance)
                if call.canvasBoard != nil {
                    CallCanvasDraftPanel(call: call)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .darvisPadding(.roomy)
                        .padding(.bottom, CallCanvasMetrics.lineHeight + DarvisSpace.roomy.value)
                }
                if let detail {
                    CanvasDetailOverlay(detail: detail, bottom: CallCanvasMetrics.lineHeight + DarvisSpace.roomy.value * 2,
                                        canRetry: model.isConnected && model.canChangeFollowUpTarget
                                            && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                        scrolls: !call.isStill, ask: detail.ask.map { AnyView(CallCanvasAskForm(model: model, ask: $0)) },
                                        pen: call.canvasPen,
                                        onAction: act, onClose: { call.closeDetail() })
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                }
                if call.canvasBrowser.barOpen || call.canvasBrowser.hasContent {
                    CanvasBrowserLaunchBar(workspace: call.canvasBrowser, isStill: call.isStill)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, CallCanvasMetrics.lineHeight + DarvisSpace.roomy.value + DarvisSpace.compact.value)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                line
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .darvisPadding(.bottom, .roomy)
                if let focusedID = call.canvasBrowser.focusedTileID,
                   let focusedTile = call.canvasBrowser.tile(id: focusedID) {
                    CanvasBrowserFocusOverlay(workspace: call.canvasBrowser, tile: focusedTile)
                        .transition(.opacity)
                }
                CallCanvasApprovalKeys(model: model, shown: CallWindowState.shownApproval(
                    tasks: model.tasks, since: call.since, lite: false, liteCard: .none, layout: .canvas, visible: true,
                    detail: detail == nil ? nil : call.canvasDetail))
            }
            .animation(call.isStill ? nil : .smooth(duration: 0.2), value: call.canvasDetail)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0; width = $0.width }
        .onChange(of: detail == nil, initial: true) { _, gone in if gone { call.followDetail(nil) } }
        .onChange(of: asking) { _, now in
            let shift = CallCanvasAskMetrics.band * viewport.scale * (now ? 1 : -1)
            withAnimation(call.animates(reduceMotion: reduceMotion) ? .smooth(duration: 0.3) : nil) { viewport.pan.height += shift }
        }
        .onChange(of: call.canvasBrowser.followTarget?.token) { _, _ in
            if let tileID = call.canvasBrowser.followTarget?.tileID, call.canvasBrowser.autoFollow {
                focusBrowserTile(tileID)
            }
        }
        .task(id: nextExpiry) {
            guard let expiry = nextExpiry else { return }
            let wait = max(0.05, expiry.timeIntervalSince(Date()) + 0.05) // pattern-ok:
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { expiryTick = Date() }
        }
    }

    private func centerViewport(on frame: CGRect) {
        let top = CallCanvasTopBarMetrics.clearance, bottom = CallCanvasMetrics.lineHeight + DarvisSpace.roomy.value
        let band = CGRect(x: 0, y: top, width: size.width, height: max(size.height - top - bottom, 0))
        withAnimation(call.animates(reduceMotion: reduceMotion) ? .smooth(duration: 0.4) : nil) {
            viewport = viewport.centered(on: frame, in: band)
        }
    }

    private func focusBrowserTile(_ tileID: UUID) {
        guard let tile = call.canvasBrowser.tile(id: tileID) else { return }
        centerViewport(on: tile.frame)
    }

    private func focusCanvasTask(_ taskID: UUID, deliverables: [CanvasDeliverable]) {
        if let match = deliverables.first(where: { $0.taskIDs.contains(taskID) || $0.id == taskID }) {
            expandedDeliverables.insert(match.id)
            let key = CanvasDeliverableLayout.cardKey(for: match)
            if let frame = call.canvasNodeRects[key] ?? call.canvasNodeRects[CanvasGraph.agentID(taskID)] {
                centerViewport(on: frame)
                return
            }
        } else if let frame = call.canvasNodeRects[CanvasGraph.agentID(taskID)] {
            centerViewport(on: frame)
            return
        }
        call.onOpenTask?(taskID)
    }

    private func openExternalDecision(_ item: DecisionItem) {
        switch item.source {
        case .agentSession(let sessionID):
            if let session = AgentInboxModel.shared.summary.waiting.first(where: { $0.id == sessionID }) {
                AgentInboxModel.shared.open?(session)
            } else {
                AgentInboxModel.shared.openFirst()
            }
        default:
            AgentInboxModel.shared.openFirst()
        }
    }

    private func nextChange() {
        guard var since = call.canvasSince else { return }
        let nodes = call.canvasNodeRects
        let target = since.next { nodes[$0] != nil }
        call.canvasSince = since
        guard let target, let frame = nodes[target] else { return }
        centerViewport(on: frame)
    }

    private func act(_ action: CanvasDetail.Action) {
        switch action {
        case .openAgent(let id), .openConversation(let id): call.onOpenTask?(id)
        case .retry(let id): model.retryAgentConversation(id)
        case .openPage(let id): NotificationCenter.default.post(name: LivePages.showRequest, object: id)
        }
        call.closeDetail()
    }

    private func world(_ shown: Shown, scale: CGFloat) -> some View {
        let cards = shown.cards, board = shown.board, jobs = shown.jobs, since = shown.since, seen = shown.seen
        let compares = shown.compares, variants = shown.variants, agents = shown.agents, pages = shown.pages
        let inRows = CallCanvasVariantRow.shown(variants)
        let apps = CallCanvasAppFrame.frames(in: jobs, since: since, seen: seen).filter { !inRows.contains($0.id) }
        let shots = board.shots(call.appShots)
        let diagram = call.canvasDiagram.flatMap { $0.isEmpty ? nil : $0 }
        let boxes = diagram.map { CallCanvasDiagramMarks.frames($0, origin: CallCanvasMetrics.origin) } ?? [:]
        let laid = CanvasSkeleton.laid(cards.map { CanvasSkeleton.Turn(line: $0.said, running: !$0.status.isTerminal, record: $0.task) }, over: diagram)
        return ZStack(alignment: .topLeading) {
            if let diagram = laid {
                CallCanvasDiagramBlock(diagram: diagram, tasks: jobs, since: since, origin: CallCanvasMetrics.origin, store: call, scale: scale,
                                       marks: .of(diagram, tasks: model.tasks, pages: pages, bots: model.callJobs.botCatalog))
            }
            CanvasWorld(cards: cards, agents: agents, pages: pages,
                        edges: shown.edges + (diagram.map(CallCanvasDiagramMarks.frameEdges) ?? []),
                        store: call, scale: scale, animates: call.animates(reduceMotion: reduceMotion), showsWork: true,
                        work: work.environment(\.callWorkInlineApproval, false),
                        apps: apps, appShots: shots, onOpenApp: call.onOpenApp, codeCards: CallCanvasCodeCard.cards(in: model.tasks, apps: apps), liveApp: CanvasLiveApp(call), variants: variants, viewWidth: width,
                        lead: CallCanvasDiagramBlock.width(laid), compares: compares, diagramFrames: boxes, onPick: { run, entry in
                model.sendCanvasLine(CanvasCompare.pickLine(run, entry))
                call.onCanvasPicked?(CanvasCompare.pickLine(run, entry))
            }, onOpen: { call.openDetail($0) }, asks: shown.asks, askInitial: CallCanvasMyNode.userInitial,
                        onOpenTask: call.onOpenTask, viewMode: call.canvasViewMode, deliverables: shown.deliverables,
                        model: model, expandedDeliverables: expandedDeliverables, onToggleDeliverable: { id in
                withAnimation(call.animates(reduceMotion: reduceMotion) ? .easeOut(duration: 0.16) : nil) {
                    if expandedDeliverables.contains(id) { expandedDeliverables.remove(id) }
                    else { expandedDeliverables.insert(id) }
                }
            }, hasBrowserContent: call.canvasBrowser.hasContent)
            if call.canvasBoard != nil, !call.canvasBoardCards.isEmpty {
                CallCanvasCardRow(cards: call.canvasBoardCards, call: call, scale: scale)
            }
            CallCanvasBoardOrphans(pictures: board.orphans, top: CallCanvasBoardOrphans.top(laid ?? call.canvasDiagram))
            if call.canvasBrowser.hasContent {
                CanvasBrowserWorldLayer(workspace: call.canvasBrowser, scale: scale, isStill: call.isStill)
            }
        }
    }

    private var line: some View {
        VStack(spacing: DarvisSpace.compact.value) {
            pills
            strip
        }
        .darvisPadding(.horizontal, .roomy)
    }

    private var pills: some View {
        VStack(spacing: DarvisSpace.tight.value) {
            ForEach(pillList) { pill in
                HStack(spacing: DarvisSpace.compact.value) {
                    Circle().fill(CallCanvasTurnCard.tint(pill.status)).frame(width: 6, height: 6)
                    Text(pill.text).font(.caption).foregroundStyle(CallPalette.star).lineLimit(1)
                    Text(pill.status.title).font(.caption).foregroundStyle(CallPalette.dim)
                }
                .fixedSize()
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                .background(Capsule().fill(CallPalette.panelOpaque))
                .overlay(Capsule().strokeBorder(CallPalette.line))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(call.animates(reduceMotion: reduceMotion) ? .smooth(duration: 0.3) : nil, value: pillList.map(\.id))
    }

    private var strip: some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Button { call.onCanvas?(false) } label: {
                Group {
                    CallFace(state: faceState, diameter: CallCanvasMetrics.lineFace, color: color,
                             speaking: call.speaking(darvis: model.isSpeaking), animates: call.animates(reduceMotion: reduceMotion), rings: false)
                }
                    .matchedGeometryEffect(id: CallCanvasMetrics.faceID, in: faceSpace)
                    .frame(width: CallCanvasMetrics.lineFace + 6, height: CallCanvasMetrics.lineFace + 6)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("얼굴 보기")
            .help("얼굴 보기")
            Text(caption)
                .font(.body).foregroundStyle(CallPalette.star)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(caption)
            CallPillWave(speaking: call.speaking(darvis: model.isSpeaking) && !model.isSpeechMuted,
                         listening: call.hearing || model.isListening, animates: call.animates(reduceMotion: reduceMotion),
                         preview: call.previewLevels, bars: 18)
                .accessibilityHidden(true)
            if let onCanvasPen = call.onCanvasPen {
                Button { onCanvasPen(!call.canvasPen.on) } label: {
                    Image(systemName: "pencil.tip")
                        .font(.system(size: DarvisTextSize.body.value, weight: .semibold))
                        .foregroundStyle(call.canvasPen.on ? CallPalette.onAccent : CallPalette.red)
                        .frame(width: 40, height: 40) // design-ok:
                        .background(Circle().fill(call.canvasPen.on ? CallPalette.red : CallPalette.dim.opacity(DarvisOpacity.wash.value)))
                        .overlay(Circle().strokeBorder(call.canvasPen.on ? Color.clear : CallPalette.line))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(call.canvasPen.on ? "펜 끄기" : "펜 켜기")
                .help("펜 · ⌃⌥L")
            }
            CallRoundButton(symbol: call.muted ? "mic.slash.fill" : "mic.fill", on: false, label: call.muted ? "마이크 켜기" : "마이크 끄기", action: onMute)
            CallRoundButton(symbol: "phone.down.fill", on: false, label: "통화 끝내기 · esc", fill: CallPalette.red, action: onEnd)
                .keyboardShortcut(.cancelAction)
        }
        .darvisPadding(.leading, .compact).darvisPadding(.trailing, .compact)
        .frame(maxWidth: CallCanvasMetrics.lineWidth)
        .frame(height: CallCanvasMetrics.lineHeight)
        .background(Capsule().fill(CallPalette.panelOpaque))
        .overlay(Capsule().strokeBorder(CallPalette.line))
    }
}

struct CallCanvasTurnCard: View {
    let card: CallCanvasCard
    var jobs: [TaskStatus] = []

    private var tint: Color { Self.tint(card.status) }

    static func tint(_ status: TaskStatus) -> Color {
        switch status {
        case .completed: return CallPalette.ok
        case .failed, .cancelled: return CallPalette.red
        case .awaitingInput, .awaitingApproval: return CallPalette.corona
        default: return CallPalette.run
        }
    }

    private var finishedResult: String? {
        guard card.status == .completed, jobs.allSatisfy(\.isTerminal),
              let result = card.result?.trimmingCharacters(in: .whitespaces), !result.isEmpty else { return nil }
        return result
    }

    var body: some View {
        if let result = finishedResult {
            resultCard(result)
        } else {
            turnCard
        }
    }

    private func resultCard(_ result: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Circle().fill(CallPalette.ok).frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
                Text(result).font(.callout.weight(.semibold)).foregroundStyle(CallPalette.star)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Text("내 말 · \(card.said.isEmpty ? "—" : card.said) · \(card.at.formatted(date: .omitted, time: .shortened))")
                .font(.caption).foregroundStyle(CallPalette.dim).lineLimit(1)
                .frame(height: CallCanvasNodeMetrics.footer)
        }
        .darvisPadding(.regular)
        .frame(width: CallCanvasNodeMetrics.nodeWidth, height: CallCanvasNodeMetrics.turnHeight, alignment: .topLeading)
        .background(CallPalette.panelOpaque)
        .darvisCorner(.field)
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
        .accessibilityElement(children: .combine)
    }

    private var turnCard: some View {
        CallCanvasNodeShape(name: "내 말", subtitle: card.at.formatted(date: .omitted, time: .shortened), count: .turn(jobs),
                            chip: (card.status.title, tint), height: CallCanvasNodeMetrics.turnHeight,
                            border: CallCanvasAsk.isAsking(card.status) ? CallPalette.corona
                                : card.status.isTerminal ? CallPalette.line : tint.opacity(0.6)) {
            CallCanvasNodeTile(symbol: "text.bubble")
        } middle: {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text(card.said.isEmpty ? "—" : "“\(card.said)”")
                    .font(.callout).foregroundStyle(CallPalette.star)
                    .lineLimit(2).frame(height: CallCanvasNodeMetrics.turnSaid, alignment: .topLeading)
                if let result = card.result, !result.isEmpty {
                    Text(result).font(.caption).foregroundStyle(CallPalette.silver).lineLimit(1)
                }
            }
            .darvisPadding(.top, .compact)
        }
    }
}
#endif
