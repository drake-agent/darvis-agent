import SwiftUI
import DarvisCore

@MainActor
package protocol CanvasMoveStore: AnyObject {
    var canvasMoves: [String: CGSize] { get set }
    var canvasLive: [String: CGSize] { get set }
    func canvasPlaced(_ id: String, frame: CanvasNodeFrame?)
    func canvasLiveAlias(_ id: String, present: Bool)
    var canvasSinceDots: Set<String> { get }
    func canvasRested(_ id: String, frame: CGRect?)
}

extension CanvasMoveStore {
    package func canvasPlaced(_ id: String, frame: CanvasNodeFrame?) {}
    package func canvasLiveAlias(_ id: String, present: Bool) {}
    package var canvasSinceDots: Set<String> { [] }
    package func canvasRested(_ id: String, frame: CGRect?) {}
}

@MainActor @Observable
public final class WorkCanvasState: CanvasMoveStore {
    package var canvasMoves: [String: CGSize] = [:]
    package var canvasLive: [String: CGSize] = [:]
    #if os(macOS)
    package let browser = CanvasBrowserWorkspace()
    #endif
    public init() {}
    package func canvasPlaced(_ id: String, frame: CanvasNodeFrame?) {}
}

#if os(macOS)

extension CallWindowState: CanvasMoveStore {
    package func canvasPlaced(_ id: String, frame: CanvasNodeFrame?) {
        if canvasPen.nodes[id] != frame { canvasPen.nodes[id] = frame }
    }
    package func canvasLiveAlias(_ id: String, present: Bool) {
        if present { canvasPen.liveAliases.insert(id) } else { canvasPen.liveAliases.remove(id) }
    }
    package var canvasSinceDots: Set<String> { canvasSince?.dots ?? [] }
    package func canvasRested(_ id: String, frame: CGRect?) { canvasNodeRects[id] = frame }
}

package struct CanvasEdge: Hashable, Sendable {
    package enum Kind: Hashable, Sendable {
        case spawn
        case review
        case followUp
        case page
        case compare
        case frame
    }
    package let from: String
    package let to: String
    package let kind: Kind
    package let live: Bool

    package init(from: String, to: String, kind: Kind, live: Bool) { self.from = from; self.to = to; self.kind = kind; self.live = live }
}

package enum CanvasGraph {
    static let pageSlack: TimeInterval = 2

    package static func turnID(_ card: CallCanvasCard) -> String { "turn-\(card.id)" }
    package static func agentID(_ id: UUID) -> String { "agent-\(id)" }
    package static func pageID(_ page: LivePage) -> String { "page-\(page.id)" }

    package static func edges(cards: [CallCanvasCard], agents: [CallCanvasAgent], pages: [LivePage], tasks: [TaskRecord],
                              compares: [CompareRun] = []) -> [CanvasEdge] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let onCanvas = Set(agents.map(\.id))
        func card(of record: UUID, at: Date) -> CallCanvasCard? {
            let mine = cards.filter { $0.task == record }
            return mine.last { $0.at <= at } ?? mine.first
        }
        var edges: [CanvasEdge] = []
        for agent in agents {
            guard let task = byID[agent.id] else { continue }
            let live = !agent.status.isTerminal
            if let build = task.reviewOf {
                if onCanvas.contains(build) { edges.append(CanvasEdge(from: agentID(build), to: agentID(agent.id), kind: .review, live: live)) }
            } else if let parent = task.parentTaskID, onCanvas.contains(parent) {
                edges.append(CanvasEdge(from: agentID(parent), to: agentID(agent.id), kind: .followUp, live: live))
            } else if let turn = task.dispatchedBy, let card = card(of: turn, at: task.createdAt) {
                edges.append(CanvasEdge(from: turnID(card), to: agentID(agent.id), kind: .spawn, live: live))
            }
        }
        for run in compares {
            let question = CanvasCompare.questionID(run)
            let asked = run.entries.compactMap { byID[$0.taskID]?.createdAt }.min() ?? .distantFuture
            if let card = card(of: run.turn, at: asked) {
                edges.append(CanvasEdge(from: turnID(card), to: question, kind: .spawn, live: run.entries.contains { $0.state == .running }))
            }
            for entry in run.entries {
                edges.append(CanvasEdge(from: question, to: CanvasCompare.answerID(entry), kind: .compare, live: entry.state == .running))
            }
        }
        let records = Set(cards.compactMap(\.task)).compactMap { byID[$0] }
        for page in pages {
            let makers = records.filter { $0.createdAt <= page.created && page.created <= $0.updatedAt.addingTimeInterval(pageSlack) }
            if makers.count == 1, let card = card(of: makers[0].id, at: page.created) {
                edges.append(CanvasEdge(from: turnID(card), to: pageID(page), kind: .page, live: false))
            }
        }
        return edges
    }

    package static func curve(from a: CGRect, to b: CGRect, avoiding others: [CGRect] = [])
        -> (start: CGPoint, c1: CGPoint, c2: CGPoint, end: CGPoint) {
        func anchor(_ rect: CGRect) -> CGFloat { rect.minY + min(rect.height / 2, CallCanvasNodeMetrics.edgeAnchor) }
        if b.minX >= a.maxX || b.maxX <= a.minX {
            let right = b.minX >= a.maxX
            let start = CGPoint(x: right ? a.maxX : a.minX, y: anchor(a))
            let end = CGPoint(x: right ? b.minX : b.maxX, y: anchor(b))
            let band = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
                .insetBy(dx: 1, dy: -1)
            let blocking = others.filter { $0 != a && $0 != b && $0.intersects(band) }
            if !blocking.isEmpty {
                let top = (blocking + [a, b]).map(\.minY).min()! - CallCanvasNodeMetrics.edgeArc
                let over = CGPoint(x: a.midX, y: a.minY), down = CGPoint(x: b.midX, y: b.minY)
                return (over, CGPoint(x: over.x, y: top), CGPoint(x: down.x, y: top), down)
            }
            let bend = max(CallCanvasNodeMetrics.edgeBend, abs(end.x - start.x) / 2) * (right ? 1 : -1)
            return (start, CGPoint(x: start.x + bend, y: start.y), CGPoint(x: end.x - bend, y: end.y), end)
        }
        let start = CGPoint(x: a.minX, y: anchor(a)), end = CGPoint(x: b.minX, y: anchor(b))
        let out = min(start.x, end.x) - CallCanvasNodeMetrics.edgeBend
        return (start, CGPoint(x: out, y: start.y), CGPoint(x: out, y: end.y), end)
    }
}

package enum CanvasLayout {
    package static func frames(cards: [CallCanvasCard], agents: [CallCanvasAgent], pages: [LivePage], showsWork: Bool,
                               edges: [CanvasEdge] = [], lead: CGFloat = 0, compares: [CompareRun] = []) -> [String: CGRect] {
        let origin = CGPoint(x: CallCanvasMetrics.origin.x + lead, y: CallCanvasMetrics.origin.y)
        var frames: [String: CGRect] = [:]
        for (index, card) in cards.enumerated() {
            frames[CanvasGraph.turnID(card)] = CGRect(x: origin.x + CGFloat(index) * CallCanvasMetrics.cardStep, y: origin.y,
                                                      width: CallCanvasMetrics.cardWidth, height: CallCanvasNodeMetrics.turnHeight)
        }
        let column = Self.column(cards: cards, showsWork: showsWork, lead: lead)
        let order = stacked(agents, edges: edges)
        let rows = agentRows(order, top: origin.y)
        for agent in order {
            frames[CanvasGraph.agentID(agent.id)] = CGRect(x: column, y: rows.tops[agent.id] ?? origin.y,
                                                           width: CallCanvasNodeMetrics.nodeWidth, height: CallCanvasNodeMetrics.agentHeight(agent))
        }
        var blockY = rows.bottom
        for run in compares {
            frames[CanvasCompare.questionID(run)] = CGRect(origin: CGPoint(x: column, y: blockY), size: CanvasCompareMetrics.question)
            let answerX = column + CanvasCompareMetrics.question.width + CallCanvasNodeMetrics.columnGap
            for (index, entry) in run.entries.enumerated() {
                let y = blockY + CGFloat(index) * (CanvasCompareMetrics.answer.height + CallCanvasNodeMetrics.rowGap)
                frames[CanvasCompare.answerID(entry)] = CGRect(origin: CGPoint(x: answerX, y: y), size: CanvasCompareMetrics.answer)
            }
            blockY += CanvasCompare.blockSize(run).height + CallCanvasNodeMetrics.rowGap * 2
        }
        let columnWidth = max(agents.isEmpty ? 0 : CallCanvasNodeMetrics.agentSize.width,
                              compares.map { CanvasCompare.blockSize($0).width }.max() ?? 0)
        let pageX = column + (columnWidth == 0 ? 0 : columnWidth + CallCanvasNodeMetrics.columnGap)
        for (index, page) in pages.enumerated() {
            let y = origin.y + CGFloat(index) * (CallCanvasNodeMetrics.pageSize.height + CallCanvasNodeMetrics.rowGap)
            frames[CanvasGraph.pageID(page)] = CGRect(origin: CGPoint(x: pageX, y: y), size: CallCanvasNodeMetrics.pageSize)
        }
        return frames
    }

    package static func agentRows(_ order: [CallCanvasAgent], top: CGFloat) -> (tops: [UUID: CGFloat], bottom: CGFloat) {
        var tops: [UUID: CGFloat] = [:], y = top
        for agent in order {
            tops[agent.id] = y
            y += CallCanvasNodeMetrics.agentHeight(agent) + CallCanvasNodeMetrics.rowGap
        }
        return (tops, y)
    }

    package static func turnJobs(edges: [CanvasEdge], jobs: [CallCanvasAgent], compares: [CompareRun]) -> [String: [TaskStatus]] {
        let byNode = Dictionary(jobs.map { (CanvasGraph.agentID($0.id), $0.status) }, uniquingKeysWith: { first, _ in first })
        let asked = Dictionary(compares.map { run in
            (CanvasCompare.questionID(run), run.entries.map { entry -> TaskStatus in
                switch entry.state {
                case .running: return .running
                case .succeeded: return .completed
                case .failed, .noReport: return .failed
                }
            })
        }, uniquingKeysWith: { first, _ in first })
        return Dictionary(grouping: edges.filter { $0.kind == .spawn }, by: \.from)
            .mapValues { $0.flatMap { edge in byNode[edge.to].map { [$0] } ?? asked[edge.to] ?? [] } }
    }

    package static func stacked(_ agents: [CallCanvasAgent], edges: [CanvasEdge]) -> [CallCanvasAgent] {
        var children: [String: [String]] = [:], hasParent = Set<String>()
        for edge in edges where edge.kind == .review || edge.kind == .followUp {
            children[edge.from, default: []].append(edge.to)
            hasParent.insert(edge.to)
        }
        let byID = Dictionary(agents.map { (CanvasGraph.agentID($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        var order: [CallCanvasAgent] = [], seen = Set<String>()
        func visit(_ id: String) {
            guard !seen.contains(id), let agent = byID[id] else { return }
            seen.insert(id)
            order.append(agent)
            for child in children[id] ?? [] { visit(child) }
        }
        for agent in agents where !hasParent.contains(CanvasGraph.agentID(agent.id)) { visit(CanvasGraph.agentID(agent.id)) }
        for agent in agents { visit(CanvasGraph.agentID(agent.id)) }
        return order
    }

    static func column(cards: [CallCanvasCard], showsWork: Bool, lead: CGFloat = 0) -> CGFloat {
        let origin = CGPoint(x: CallCanvasMetrics.origin.x + lead, y: CallCanvasMetrics.origin.y)
        let turnsRight = origin.x + CGFloat(cards.count) * CallCanvasMetrics.cardStep
        let workIndex = showsWork ? cards.lastIndex(where: \.hasWork) : nil
        let panelRight = workIndex.map { origin.x + CGFloat($0) * CallCanvasMetrics.cardStep + CallCanvasMetrics.panelSize.width + CallCanvasNodeMetrics.columnGap } ?? 0
        return max(turnsRight, panelRight)
    }
}

package enum WorkCanvasSpan {
    package static let turns = 8

    package static func since(_ tasks: [TaskRecord], turns: Int = WorkCanvasSpan.turns) -> Date {
        let cards = CallCanvasCard.cards(in: tasks, since: .distantPast)
        return cards.count > turns ? cards[cards.count - turns].at : .distantPast
    }

    package static func diagram(_ tasks: [TaskRecord], cards: [CallCanvasCard]) -> CanvasDiagram? {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for card in cards.reversed() {
            guard var current = card.task.flatMap({ byID[$0] }) else { continue }
            for _ in 0..<256 {
                guard let parent = current.parentTaskID, let next = byID[parent] else { break }
                current = next
            }
            if current.parentTaskID == nil, let diagram = current.canvasDiagram, !diagram.isEmpty { return diagram }
        }
        return nil
    }
}

extension CallCanvasViewport {
    package static func fitting(_ bounds: CGRect, in size: CGSize, margin: CGFloat = CallCanvasMetrics.origin.x) -> CallCanvasViewport {
        guard bounds.width > 0, bounds.height > 0, size.width > margin * 2, size.height > margin * 2 else { return CallCanvasViewport() }
        let fit = min(1, (size.width - margin * 2) / bounds.width, (size.height - margin * 2) / bounds.height)
        let scale = min(max(fit, range.lowerBound), range.upperBound)
        return CallCanvasViewport(pan: CGSize(width: margin - bounds.minX * scale, height: margin - bounds.minY * scale), scale: scale)
    }
}

struct CanvasEdgesLayer: View {
    let edges: [CanvasEdge]
    let frames: [String: CGRect]
    let store: any CanvasMoveStore
    let scale: CGFloat
    var resolveKey: (String) -> String = { $0 }
    let tint: (CanvasEdge) -> Color

    var body: some View {
        let moves = store.canvasMoves, live = store.canvasLive
        func frame(_ id: String) -> CGRect? {
            guard let base = frames[id] else { return nil }
            let moveKey = resolveKey(id)
            let moved = moves[moveKey] ?? .zero, dragging = live[moveKey] ?? .zero
            return base.offsetBy(dx: moved.width + dragging.width, dy: moved.height + dragging.height)
        }
        let width = min(max(CallCanvasNodeMetrics.edgeWidth / scale, CallCanvasNodeMetrics.edgeWidth), CallCanvasNodeMetrics.edgeWidth * 3)
        let all = frames.keys.compactMap(frame)
        return ZStack(alignment: .topLeading) {
            ForEach(edges, id: \.self) { edge in
                if let a = frame(edge.from), let b = frame(edge.to) {
                    let curve = CanvasGraph.curve(from: a, to: b, avoiding: all)
                    Path { path in
                        path.move(to: curve.start)
                        path.addCurve(to: curve.end, control1: curve.c1, control2: curve.c2)
                    }
                    .stroke(tint(edge), style: StrokeStyle(lineWidth: width, lineCap: .round,
                                                           dash: [.page, .frame].contains(edge.kind) ? [width * 3, width * 3] : []))
                    Circle().fill(tint(edge))
                        .frame(width: width * 3, height: width * 3)
                        .position(curve.end)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CanvasWorld<Work: View>: View {
    let cards: [CallCanvasCard]
    let agents: [CallCanvasAgent]
    let pages: [LivePage]
    let edges: [CanvasEdge]
    let store: any CanvasMoveStore
    let scale: CGFloat
    let animates: Bool
    let showsWork: Bool
    let work: Work
    var apps: [CallCanvasAppFrame] = []
    var appShots: [UUID: CallCanvasAppShot] = [:]
    var onOpenApp: ((UUID) -> Void)?
    var codeCards: [CallCanvasCodeCard] = []
    var liveApp = CanvasLiveApp()
    var variants: [CallCanvasVariantRow] = []
    var viewWidth: CGFloat = 0

    var lead: CGFloat = 0
    var compares: [CompareRun] = []
    var diagramFrames: [String: CGRect] = [:]
    var onPick: ((CompareRun, CompareRun.Entry) -> Void)? = nil
    var onOpen: ((CanvasDetailTarget) -> Void)? = nil
    var asks: [CallCanvasAsk] = []
    var askInitial: String = "나"
    var onOpenTask: ((UUID) -> Void)? = nil
    var viewMode: CanvasViewMode = .engine
    var deliverables: [CanvasDeliverable] = []
    var model: DarvisViewModel? = nil
    var expandedDeliverables: Set<UUID> = []
    var onToggleDeliverable: ((UUID) -> Void)? = nil
    var hasBrowserContent: Bool = false

    var body: some View {
        let isDesk = viewMode == .deliverables
        let askNodeIDs = Set(asks.map(\.nodeID))
        let visibleCards = isDesk ? cards.filter { askNodeIDs.contains(CanvasGraph.turnID($0)) } : cards
        let visibleAgents = isDesk ? [] : agents
        let visibleEdges = isDesk ? edges.filter { $0.kind == .compare || $0.kind == .frame } : edges
        let origin = CGPoint(x: CallCanvasMetrics.origin.x + lead, y: CallCanvasMetrics.origin.y)
        let desk = isDesk
            ? CanvasDeliverableLayout.deskFrames(cards: visibleCards, deliverables: deliverables, pages: pages, compares: compares, lead: lead, expandedIDs: expandedDeliverables)
            : nil
        var frames = desk?.frames ?? CanvasLayout.frames(cards: visibleCards, agents: visibleAgents, pages: pages,
                                                         showsWork: showsWork, edges: visibleEdges, lead: lead,
                                                         compares: compares)
        let aliases = desk?.aliases ?? [:]
        let column = desk?.column ?? CanvasLayout.column(cards: visibleCards, showsWork: showsWork, lead: lead)
        let columnWidth = desk?.columnWidth ?? max(visibleAgents.isEmpty ? 0 : CallCanvasNodeMetrics.agentSize.width,
                                                   compares.map { CanvasCompare.blockSize($0).width }.max() ?? 0)
        let wider = max(0, columnWidth - CallCanvasNodeMetrics.agentSize.width)
        let rows = CanvasLayout.agentRows(CanvasLayout.stacked(visibleAgents, edges: visibleEdges), top: origin.y)
        let deliverableTops: [UUID: CGFloat] = isDesk
            ? Dictionary(deliverables.flatMap { item in
                let y = frames[CanvasDeliverableLayout.cardKey(for: item)]?.minY ?? origin.y
                return item.taskIDs.map { ($0, y) }
            }, uniquingKeysWith: { first, _ in first })
            : rows.tops
        let appPlaces = CallCanvasAppFrame.places(apps, tops: deliverableTops, column: column, pagesShown: !pages.isEmpty)
            .mapValues { CGPoint(x: $0.x + wider, y: $0.y) }
        let compareIDs = Set(compares.flatMap { run in [CanvasCompare.questionID(run)] + run.entries.map(CanvasCompare.answerID) })
        let rowsTop = ([rows.bottom, desk?.bottom ?? origin.y,
                        origin.y + CGFloat(pages.count) * (CallCanvasNodeMetrics.pageSize.height + CallCanvasNodeMetrics.rowGap)]
                       + appPlaces.values.map { $0.y + CallCanvasNodeMetrics.appSize.height + CallCanvasNodeMetrics.rowGap }
                       + frames.filter { compareIDs.contains($0.key) }.map { $0.value.maxY + CallCanvasNodeMetrics.rowGap }).max() ?? origin.y
        let variantScale = CallCanvasVariantRow.scale(variants, available: viewWidth - column - origin.x)
        let variantPlaces = CallCanvasVariantRow.places(variants, column: column, top: rowsTop, scale: variantScale)
        let versions = Dictionary(variants.flatMap(\.versions).map { ($0.id, $0.agent) }, uniquingKeysWith: { first, _ in first })
        for (id, place) in variantPlaces {
            let height = versions[id].map(CallCanvasNodeMetrics.agentHeight) ?? CallCanvasNodeMetrics.agentIdle
            frames[CanvasGraph.agentID(id)] = CGRect(origin: CGPoint(x: place.x, y: place.y + CallCanvasNodeMetrics.variantLabel * variantScale),
                                                     size: CGSize(width: CallCanvasNodeMetrics.nodeWidth * variantScale, height: height * variantScale))
        }
        frames.merge(diagramFrames) { node, _ in node }
        let byAgent = Dictionary(visibleAgents.map { (CanvasGraph.agentID($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        let started = CanvasLayout.turnJobs(edges: visibleEdges, jobs: visibleAgents + variants.flatMap { $0.versions.map(\.agent) }, compares: compares)
        let recommended = Set(compares.flatMap { run in run.entries.filter { $0.slot == run.recommended }.map(CanvasCompare.answerID) })
        let askAt = CallCanvasAskPlace.node(asks, origin: CGPoint(x: CallCanvasMetrics.origin.x, y: origin.y))
        let askingAnswers = Dictionary(asks.map { ($0.nodeID, $0) }, uniquingKeysWith: { first, _ in first })
        let askFrames = Dictionary(asks.compactMap { ask -> (String, CGRect)? in
            guard let frame = frames[ask.nodeID] else { return nil }
            let moveKey = aliases[ask.nodeID] ?? ask.nodeID
            let moved = store.canvasMoves[moveKey] ?? .zero, live = store.canvasLive[moveKey] ?? .zero
            return (ask.nodeID, frame.offsetBy(dx: moved.width + live.width, dy: moved.height + live.height))
        }, uniquingKeysWith: { first, _ in first })
        return ZStack(alignment: .topLeading) {
            if !isDesk && visibleCards.count > 1 {
                Path { path in
                    for index in 1..<visibleCards.count {
                        let y = origin.y + CallCanvasNodeMetrics.edgeAnchor
                        path.move(to: CGPoint(x: origin.x + CGFloat(index - 1) * CallCanvasMetrics.cardStep + CallCanvasMetrics.cardWidth, y: y))
                        path.addLine(to: CGPoint(x: origin.x + CGFloat(index) * CallCanvasMetrics.cardStep, y: y))
                    }
                }
                .stroke(CallPalette.silver.opacity(0.45), lineWidth: 1.2)
                .allowsHitTesting(false)
            }
            CanvasEdgesLayer(edges: visibleEdges, frames: frames, store: store, scale: scale, resolveKey: { aliases[$0] ?? $0 }) { edge in
                if edge.kind == .compare {
                    return recommended.contains(edge.to) ? CallPalette.corona : edge.live ? CallPalette.run : CallPalette.silver.opacity(0.5)
                }
                guard edge.live, let agent = byAgent[edge.to] else { return CallPalette.silver.opacity(0.5) }
                return agent.agent.canvasTint
            }
            if !asks.isEmpty {
                CallCanvasAskLines(asks: asks, at: askAt, frames: askFrames)
                    .transition(.opacity)
            }
            ForEach(visibleCards) { card in
                let at = frames[CanvasGraph.turnID(card)]?.origin ?? origin
                CallCanvasTurnCard(card: card, jobs: started[CanvasGraph.turnID(card)] ?? [])
                    .frame(width: CallCanvasMetrics.cardWidth, alignment: .leading)
                    .canvasMovable(CanvasGraph.turnID(card), at: at, store: store, scale: scale, name: card.said,
                                   onClick: onOpen.map { open in { open(.turn(card.id)) } })
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
                if showsWork && !isDesk && card.hasWork {
                    work
                        .frame(width: CallCanvasMetrics.panelSize.width, height: CallCanvasMetrics.panelSize.height)
                        .background(CallPalette.panelOpaque)
                        .darvisCorner(.card)
                        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(CallPalette.line))
                        .overlay(alignment: .topLeading) {
                            if !card.status.isTerminal { CallCanvasTag(text: "Darvis · \(StatusWord.working)", tint: CallPalette.star) }
                        }
                        .canvasMovable("work", at: CGPoint(x: at.x, y: origin.y + CallCanvasMetrics.panelTop), store: store, scale: scale, name: card.said)
                }
            }
            if isDesk {
                ForEach(deliverables) { deliverable in
                    let stableKey = CanvasDeliverableLayout.cardKey(for: deliverable)
                    let penTarget = CanvasGraph.agentID(deliverable.focusTaskID)
                    let memberKeys = deliverable.taskIDs.map(CanvasGraph.agentID)
                    let openDetail: (() -> Void)? = deliverable.isCoding
                        ? onOpen.map { open in { open(.agent(deliverable.focusTaskID)) } }
                        : onOpenTask.map { openTask in { openTask(deliverable.focusTaskID) } }
                    let toggle: (() -> Void)? = onToggleDeliverable.map { fn in { fn(deliverable.id) } }
                    let isExpanded = expandedDeliverables.contains(deliverable.id)
                    CallCanvasDeliverableCard(
                        deliverable: deliverable,
                        expanded: isExpanded,
                        model: model,
                        onToggleExpand: toggle,
                        onOpenDetail: openDetail
                    )
                    .canvasMovable(stableKey, at: frames[stableKey]?.origin ?? origin, store: store, scale: scale,
                                   name: deliverable.title, penID: penTarget, aliasIDs: memberKeys, onClick: toggle ?? openDetail)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
                }
            }
            ForEach(visibleAgents) { agent in
                CallCanvasAgentNode(agent: agent)
                    .overlay(alignment: .topLeading) {
                        if !agent.status.isTerminal { CallCanvasTag(text: "\(agent.agent.title) · \(agent.now)", tint: agent.agent.canvasTint) }
                    }
                    .canvasMovable(CanvasGraph.agentID(agent.id), at: frames[CanvasGraph.agentID(agent.id)]?.origin ?? origin, store: store, scale: scale,
                                   name: agent.title, onClick: onOpen.map { open in { open(.agent(agent.id)) } })
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
            }
            ForEach(compares) { run in
                CanvasCompareQuestionNode(run: run)
                    .canvasMovable(CanvasCompare.questionID(run), at: frames[CanvasCompare.questionID(run)]?.origin ?? origin, store: store,
                                   scale: scale, name: run.question)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
                ForEach(run.entries) { entry in
                    let ask = askingAnswers[CanvasCompare.answerID(entry)]
                    CanvasCompareAnswerNode(run: run, entry: entry, onPick: onPick.map { pick in { pick(run, entry) } }, asking: ask?.status)
                        .canvasMovable(CanvasCompare.answerID(entry), at: frames[CanvasCompare.answerID(entry)]?.origin ?? origin, store: store,
                                       scale: scale, name: entry.label,
                                       onClick: ask.flatMap { ask in onOpen.map { open in { open(ask.target) } } })
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
                }
            }
            ForEach(pages) { page in
                CallCanvasPageNode(page: page)
                    .canvasMovable(CanvasGraph.pageID(page), at: frames[CanvasGraph.pageID(page)]?.origin ?? origin, store: store, scale: scale,
                                   name: page.title, onClick: onOpen.map { open in { open(.page(page.id)) } })
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
            }
            ForEach(codeCards) { card in
                let frameID = "app-\(card.app)"
                let moved = store.canvasMoves[frameID] ?? .zero
                let frame = (appPlaces[card.app] ?? .zero).applying(CGAffineTransform(translationX: moved.width, y: moved.height))
                let at = CallCanvasCodeCard.place(frame: frame)
                let cardMoved = store.canvasMoves["code-\(card.app)"] ?? .zero
                Path { path in
                    path.move(to: CGPoint(x: frame.x + CallCanvasNodeMetrics.appSize.width, y: frame.y + CallCanvasNodeMetrics.edgeAnchor))
                    path.addLine(to: CGPoint(x: at.x + cardMoved.width, y: at.y + cardMoved.height + CallCanvasNodeMetrics.edgeAnchor))
                }
                .stroke(CallPalette.corona.opacity(0.6), style: StrokeStyle(lineWidth: CallCanvasNodeMetrics.edgeWidth, lineCap: .round))
                .allowsHitTesting(false)
                CallCanvasCodeCardView(card: card)
                    .canvasMovable("code-\(card.app)", at: at, store: store, scale: scale)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
            }
            ForEach(apps) { app in
                CallCanvasAppFrameNode(frame: app, shot: appShots[app.id], onOpen: onOpenApp.map { open in { open(app.id) } },
                                       liveOn: liveApp.id == app.id, live: liveApp.id == app.id ? liveApp.view : nil,
                                       picking: liveApp.id == app.id && liveApp.picking, onLive: liveApp.onAction)
                    .canvasMovable("app-\(app.id)", at: appPlaces[app.id] ?? .zero, store: store, scale: scale,
                                   name: app.url.isFileURL ? app.url.lastPathComponent : app.url.absoluteString)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
            }
            if let element = liveApp.element, let onAction = liveApp.onAction, let place = appPlaces[element.app] {
                let frameID = "app-\(element.app)"
                let moved = store.canvasMoves[frameID] ?? .zero
                let frame = place.applying(CGAffineTransform(translationX: moved.width, y: moved.height))
                let below = codeCards.contains { $0.app == element.app } ? CallCanvasNodeMetrics.elementBelowCode : 0
                let at = CGPoint(x: frame.x + CallCanvasNodeMetrics.appSize.width + CallCanvasNodeMetrics.columnGap, y: frame.y + below)
                let cardMoved = store.canvasMoves["element-\(element.app)"] ?? .zero
                Path { path in
                    path.move(to: CGPoint(x: frame.x + CallCanvasNodeMetrics.appSize.width, y: frame.y + CallCanvasNodeMetrics.edgeAnchor))
                    path.addLine(to: CGPoint(x: at.x + cardMoved.width, y: at.y + cardMoved.height + CallCanvasNodeMetrics.edgeAnchor))
                }
                .stroke(CallPalette.corona.opacity(DarvisOpacity.secondary.value), style: StrokeStyle(lineWidth: CallCanvasNodeMetrics.edgeWidth, lineCap: .round, dash: CallCanvasAskMetrics.dash))
                .allowsHitTesting(false)
                CallCanvasElementCard(edit: element, image: liveApp.image, refused: liveApp.refused, onAction: onAction, still: liveApp.still)
                    .canvasMovable("element-\(element.app)", at: at, store: store, scale: scale, name: "요소 · \(element.tag)")
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
            }
            ForEach(variants.flatMap(\.versions)) { version in
                CallCanvasVariantNode(version: version, shot: appShots[version.id],
                                      onOpen: liveApp.onAction.map { act in { act(.window(version.id)) } } ?? onOpenApp.map { open in { open(version.id) } },
                                      scale: variantScale)
                    .canvasMovable(CanvasGraph.agentID(version.id), at: variantPlaces[version.id] ?? .zero, store: store, scale: scale,
                                   name: "\(version.agent.title) · 버전 \(version.letter)",
                                   onClick: onOpen.map { open in { open(.agent(version.id)) } })
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
            }
            if !asks.isEmpty {
                CallCanvasMyNode(asks: asks, initial: askInitial, onOpen: onOpen)
                    .canvasBounds(at: askAt)
                    .offset(x: askAt.x, y: askAt.y)
                    .transition(.opacity)
            }
            if visibleCards.isEmpty && visibleAgents.isEmpty && (!isDesk || deliverables.isEmpty) && pages.isEmpty
                && compares.isEmpty && apps.isEmpty && variants.isEmpty && lead == 0 && !hasBrowserContent {
                Text("대화 없음")
                    .font(.callout).foregroundStyle(CallPalette.dim)
                    .offset(x: origin.x, y: origin.y)
            }
        }
        .animation(animates ? .smooth(duration: 0.35) : nil,
                   value: visibleCards.map(\.id) + visibleAgents.map(\.id) + (isDesk ? deliverables.map(\.id) : [])
                       + apps.map(\.id) + variants.flatMap { $0.versions.map(\.id) }
                       + pages.compactMap { UUID(uuidString: $0.id) } + asks.map(\.id))
    }
}

struct CanvasSurface<World: View, Over: View, Accessory: View>: View {
    @Binding var viewport: CallCanvasViewport
    let lift: CGFloat
    let home: (CGSize) -> CallCanvasViewport
    var frozen: Bool = false
    var coveredTop: CGFloat = 0
    var onUserPan: (() -> Void)? = nil
    @ViewBuilder let world: (CallCanvasViewport) -> World
    @ViewBuilder let over: (CallCanvasViewport) -> Over
    @ViewBuilder let accessory: () -> Accessory
    @State private var panFrom: CallCanvasViewport?
    @State private var pinchFrom: (viewport: CallCanvasViewport, anchor: CGPoint)?
    @State private var size: CGSize = .zero
    @State private var placed = false
    @State private var worldBounds: CGRect = .null

    var body: some View {
        GeometryReader { geometry in
            let current = placed ? viewport : home(geometry.size)
            ZStack(alignment: .topLeading) {
                CallCanvasBackdrop(viewport: current)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                        guard !frozen else { return }
                        if panFrom == nil { onUserPan?() }
                        let from = panFrom ?? viewport
                        panFrom = from
                        viewport.pan = CGSize(width: from.pan.width + value.translation.width, height: from.pan.height + value.translation.height)
                    }.onEnded { _ in panFrom = nil })
                world(current)
                    .onPreferenceChange(CanvasWorldBoundsKey.self) { worldBounds = $0 }
                    .scaleEffect(current.scale, anchor: .topLeading)
                    .offset(current.pan)
                over(current)
                zoomControls(current)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .darvisPadding(.leading, .roomy)
                    .darvisPadding(.bottom, .roomy)
                accessory()
            }
        }
        .background(CanvasScrollCatcher { input in
            guard !frozen, placed else { return false }
            viewport = viewport.scrolled(input)
            return true
        })
        .clipped()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
            size = new
            guard !placed, new.width > 0 else { return }
            placed = true
            viewport = home(new)
        }
        .simultaneousGesture(MagnifyGesture().onChanged { value in
            guard !frozen else { return }
            let from = pinchFrom ?? (viewport, value.startLocation)
            pinchFrom = from
            viewport = from.viewport.zoomed(by: value.magnification, at: from.anchor)
        }.onEnded { _ in pinchFrom = nil })
    }

    private func zoomControls(_ current: CallCanvasViewport) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            zoomButton("minus", label: "축소", key: "-") { zoom(by: 1 / CanvasScroll.buttonZoom) }
            Text("\(Int((current.scale * 100).rounded()))%")
                .font(.system(.caption, design: .monospaced)).foregroundStyle(CallPalette.silver)
                .frame(minWidth: 40)
            zoomButton("plus", label: "확대", key: "=") { zoom(by: CanvasScroll.buttonZoom) }
            zoomButton("arrow.up.left.and.down.right.magnifyingglass", label: "전체 보기", key: "0") {
                if !frozen { viewport = .fitAll(worldBounds, in: size, top: coveredTop, bottom: lift, fallback: home(size)) }
            }
            zoomButton("arrow.counterclockwise", label: "처음 위치") { if !frozen { viewport = home(size) } }
        }
        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
        .background(Capsule().fill(CallPalette.panelOpaque))
        .overlay(Capsule().strokeBorder(CallPalette.line))
        .padding(.bottom, lift)
    }

    private func zoom(by factor: CGFloat) {
        guard !frozen else { return }
        viewport = viewport.zoomed(by: factor, at: CGPoint(x: size.width / 2, y: size.height / 2))
    }

    private func zoomButton(_ symbol: String, label: String, key: Character? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption.weight(.medium)).foregroundStyle(CallPalette.star)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(CanvasZoomShortcut(key: key))
        .accessibilityLabel(label)
        .help(key.map { "\(label) · ⌘\(CanvasZoomShortcut.shown($0))" } ?? label)
    }
}

private struct CanvasZoomShortcut: ViewModifier {
    let key: Character?

    func body(content: Content) -> some View {
        if let key { content.keyboardShortcut(KeyEquivalent(key), modifiers: .command) } else { content }
    }

    static func shown(_ key: Character) -> String { key == "=" ? "+" : key == "-" ? "−" : String(key) }
}

package struct ChatCanvasView: View {
    @Bindable var model: DarvisViewModel
    let pages: [LivePage]
    let store: WorkCanvasState
    @State private var viewport = CallCanvasViewport()
    @State private var viewMode: CanvasViewMode
    @State private var expiryTick = Date()
    @State private var expandedDeliverables: Set<UUID> = []
    @State private var canvasSize: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(model: DarvisViewModel, pages: [LivePage], store: WorkCanvasState, viewMode: CanvasViewMode? = nil) {
        self.model = model; self.pages = pages; self.store = store
        self._viewMode = State(initialValue: viewMode ?? CanvasViewMode.current())
    }

    private func pick(_ run: CompareRun, _ entry: CompareRun.Entry) {
        model.sendCanvasLine(CanvasCompare.pickLine(run, entry))
    }

    package var body: some View {
        let since = WorkCanvasSpan.since(model.tasks)
        let cards = CallCanvasCard.cards(in: model.tasks, since: since)
        let compares = CanvasCompare.groups(in: model.tasks, since: since)
        let agents = CanvasCompare.excluding(CallCanvasAgent.agents(in: model.tasks, since: since), compares)
        let deliverables = CanvasDesk.deliverables(in: model.tasks, since: since, now: expiryTick, excludeVariants: false)
        let nextExpiry = CanvasDesk.nextExpiry(in: model.tasks, now: expiryTick)
        let shown = CallCanvasPages.pages(pages, since: since)
        let diagram = WorkCanvasSpan.diagram(model.tasks, cards: cards)
        let lead = CallCanvasDiagramBlock.width(diagram)
        let marks = diagram.map { CallCanvasDiagramMarks.of($0, tasks: model.tasks, pages: shown, bots: model.callJobs.botCatalog) }
        let boxes = diagram.map { CallCanvasDiagramMarks.frames($0, origin: CallCanvasMetrics.origin) } ?? [:]
        let edges = CanvasGraph.edges(cards: cards, agents: agents, pages: shown, tasks: model.tasks, compares: compares)
            + (diagram.map(CallCanvasDiagramMarks.frameEdges) ?? [])
        let isDesk = viewMode == .deliverables
        let frames: [String: CGRect] = isDesk
            ? CanvasDeliverableLayout.deskFrames(cards: [], deliverables: deliverables, pages: shown, compares: compares, lead: lead, expandedIDs: expandedDeliverables)
                .frames.merging(boxes) { node, _ in node }
            : CanvasLayout.frames(cards: cards, agents: agents, pages: shown, showsWork: false, edges: edges, lead: lead, compares: compares)
                .merging(boxes) { node, _ in node }
        let headroom = CallCanvasNodeMetrics.edgeArc + DarvisSpace.section.value
        let bounds = frames.values.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: 0, dy: -headroom / 2).offsetBy(dx: 0, dy: -headroom / 2)
        let showsBrowserBar = store.browser.barOpen || store.browser.hasContent
        CanvasSurface(viewport: $viewport, lift: showsBrowserBar ? 56 : 0, home: { size in
            bounds.isNull ? CallCanvasViewport() : .fitting(bounds, in: size)
        }, frozen: store.browser.focusedTileID != nil, onUserPan: {
            if store.browser.runState.isActive { store.browser.autoFollow = false }
        }) { viewport in
            ZStack(alignment: .topLeading) {
                if let diagram {
                    CallCanvasDiagramBlock(diagram: diagram, tasks: model.tasks, since: since, origin: CallCanvasMetrics.origin, store: store,
                                           scale: viewport.scale, marks: marks ?? CallCanvasDiagramMarks())
                }
                CanvasWorld(cards: cards, agents: agents, pages: shown, edges: edges, store: store, scale: viewport.scale,
                            animates: !reduceMotion, showsWork: false, work: EmptyView(), lead: lead, compares: compares,
                            diagramFrames: boxes, onPick: pick, viewMode: viewMode, deliverables: deliverables,
                            model: model, expandedDeliverables: expandedDeliverables, onToggleDeliverable: { id in
                    if expandedDeliverables.contains(id) { expandedDeliverables.remove(id) }
                    else { expandedDeliverables.insert(id) }
                }, hasBrowserContent: store.browser.hasContent)
                if store.browser.hasContent {
                    CanvasBrowserWorldLayer(workspace: store.browser, scale: viewport.scale)
                }
            }
        } over: { _ in
            EmptyView()
        } accessory: {
            ZStack {
                VStack(alignment: .trailing, spacing: DarvisSpace.compact.value) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        chatBrowserToggle
                        HStack(spacing: DarvisSpace.hairline.value) {
                            ForEach(CanvasViewMode.allCases, id: \.self) { mode in
                                let selected = viewMode == mode
                                Button {
                                    viewMode = mode
                                    UserDefaults.standard.set(mode.rawValue, forKey: CanvasViewMode.settingKey)
                                } label: {
                                    Text(verbatim: mode.label)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? CallPalette.star : CallPalette.dim)
                                        .darvisPadding(.horizontal, .compact)
                                        .darvisPadding(.vertical, .tight)
                                        .background(Capsule().fill(selected ? CallPalette.line : Color.clear))
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.darvisPress)
                            }
                        }
                        .darvisPadding(.hairline)
                        .background(Capsule().fill(CallPalette.panelOpaque))
                        .overlay(Capsule().strokeBorder(CallPalette.line))
                    }

                    CanvasBrowserActivityPanel(workspace: store.browser, onFocusTile: { focusBrowserTile($0) })
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .darvisPadding(.roomy)

                if showsBrowserBar {
                    CanvasBrowserLaunchBar(workspace: store.browser)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .darvisPadding(.bottom, .roomy)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if let focusedID = store.browser.focusedTileID,
                   let focusedTile = store.browser.tile(id: focusedID) {
                    CanvasBrowserFocusOverlay(workspace: store.browser, tile: focusedTile)
                        .transition(.opacity)
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
        .onChange(of: store.browser.followTarget?.token) { _, _ in
            if let tileID = store.browser.followTarget?.tileID, store.browser.autoFollow {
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

    private var chatBrowserToggle: some View {
        let on = store.browser.barOpen || store.browser.hasContent
        let active = store.browser.runState.isActive
        return Button {
            store.browser.barOpen.toggle()
        } label: {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "globe")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? CallPalette.browserCursor : (on ? CallPalette.star : CallPalette.dim))
                Text("브라우저")
                    .font(.caption.weight(on ? .semibold : .regular))
                    .foregroundStyle(on ? CallPalette.star : CallPalette.dim)
                if active {
                    Circle().fill(CallPalette.browserCursor).frame(width: 6, height: 6) // design-ok:
                }
            }
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .tight)
            .background(Capsule().fill(on ? CallPalette.line : CallPalette.panelOpaque))
            .overlay(Capsule().strokeBorder(active ? CallPalette.browserCursor.opacity(DarvisOpacity.half.value) : CallPalette.line))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("l", modifiers: .command)
        .help("브라우저 열기 · ⌘L")
        .accessibilityLabel("브라우저")
    }

    private func focusBrowserTile(_ tileID: UUID) {
        guard let tile = store.browser.tile(id: tileID), canvasSize.width > 0 else { return }
        let band = CGRect(x: 0, y: DarvisSpace.section.value,
                          width: canvasSize.width, height: max(canvasSize.height - 96, 120))
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) {
            viewport = viewport.centered(on: tile.frame, in: band)
        }
    }
}
#endif
