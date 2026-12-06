#if os(macOS)
import SwiftUI
import DarvisCore

package struct CallCanvasViewport: Equatable, Sendable {
    package var pan: CGSize = .zero
    package var scale: CGFloat = 1
    package static let range: ClosedRange<CGFloat> = 0.1...4

    package init(pan: CGSize = .zero, scale: CGFloat = 1) { self.pan = pan; self.scale = scale }

    package func zoomed(by factor: CGFloat, at anchor: CGPoint) -> CallCanvasViewport {
        guard factor.isFinite, factor > 0 else { return self }
        let new = min(max(scale * factor, Self.range.lowerBound), Self.range.upperBound)
        let ratio = new / scale
        return CallCanvasViewport(pan: CGSize(width: anchor.x - (anchor.x - pan.width) * ratio,
                                              height: anchor.y - (anchor.y - pan.height) * ratio), scale: new)
    }

    package func centered(on rect: CGRect, in band: CGRect) -> CallCanvasViewport {
        CallCanvasViewport(pan: CGSize(width: band.midX - rect.midX * scale, height: band.midY - rect.midY * scale), scale: scale)
    }

    package func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - pan.width) / scale, y: (point.y - pan.height) / scale)
    }
}

package struct CallCanvasAgent: Identifiable, Equatable, Sendable {
    package struct Line: Equatable, Sendable {
        package let text: String
        package let state: AgentStep.State?
    }
    package let id: UUID
    package let agent: CodingAgent
    package let title: String
    package let status: TaskStatus
    package let lines: [Line]
    package let now: String
    package let at: Date
    package var worker: String? = nil
    package var doneSteps = 0
    package var knownSteps = 0

    package static let shownLines = 8

    package var runningStep: String? {
        guard !status.isTerminal else { return nil }
        return lines.last { $0.state == .running }?.text
    }

    package static func agents(in tasks: [TaskRecord], since: Date) -> [CallCanvasAgent] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func began(_ task: TaskRecord) -> Date {
            var current = task
            for _ in 0..<8 {
                guard let origin = current.reviewOf, let next = byID[origin] else { break }
                current = next
            }
            return current.createdAt
        }
        return tasks.filter { $0.kind.isCodingAgent && $0.createdAt >= since && began($0) >= since }
            .sorted { $0.createdAt < $1.createdAt }
            .map { task in
                let steps = task.steps ?? []
                let states = steps.enumerated().map { offset, step -> AgentStep.State in
                    step.state ?? (offset == steps.count - 1 && !task.status.isTerminal ? .running : .done)
                }
                let lines = zip(steps, states).suffix(shownLines).map { Line(text: lineText($0.0), state: $0.1) }
                return CallCanvasAgent(id: task.id, agent: task.kind.agent, title: task.title, status: task.status, lines: Array(lines),
                                       now: AgentLiveLine.line(for: task).text, at: task.createdAt, worker: task.kind == .acp ? task.target : nil,
                                       doneSteps: states.filter { $0 == .done }.count, knownSteps: steps.count)
            }
    }

    package static func lineText(_ step: AgentStep) -> String {
        let verb = AgentLiveLine.verb(step.kind)
        let detail = step.detail.isEmpty ? step.tool : step.detail
        let counts = step.kind == .edit ? AgentLiveLine.counts(added: step.added, removed: step.removed).map { " " + $0 } ?? "" : ""
        return "\(verb) · \(detail)\(counts)"
    }
}

package enum CallCanvasPages {
    package static func pages(_ pages: [LivePage], since: Date) -> [LivePage] {
        pages.filter { $0.created >= since }.sorted { $0.created < $1.created }
    }
}

package enum CallCanvasNodeMetrics {
    static let nodeWidth: CGFloat = 300
    static let inset: CGFloat = DarvisSpace.regular.value
    static let header: CGFloat = 32
    static let tile: CGFloat = 28
    static let gap: CGFloat = DarvisSpace.compact.value
    static let footer: CGFloat = 16
    static let textLine: CGFloat = 16
    static let agentIdle: CGFloat = inset * 2 + header + gap + footer
    static let runningLine: CGFloat = DarvisSpace.tight.value + textLine
    static func agentHeight(_ agent: CallCanvasAgent) -> CGFloat { agentIdle + (agent.runningStep == nil ? 0 : runningLine) }
    static let agentSize = CGSize(width: nodeWidth, height: agentIdle)
    static let pagePreview: CGFloat = textLine * 2
    static let pageSize = CGSize(width: nodeWidth, height: inset * 2 + header + DarvisSpace.tight.value + pagePreview + gap + footer)
    static let turnSaid: CGFloat = 36
    static let turnHeight: CGFloat = inset * 2 + header + gap + turnSaid + DarvisSpace.tight.value + textLine + gap + footer
    static let columnGap: CGFloat = 40
    static let rowGap: CGFloat = 28
    static let grab: CGFloat = 28
    package static let appSize = CGSize(width: 640, height: 420)
    static let noteWidth: CGFloat = 240
    static let codeCardWidth: CGFloat = 440
    package static let elementCardWidth: CGFloat = 320
    static let elementPicture: CGFloat = 120
    static let elementLabel: CGFloat = 64
    static let elementBelowCode: CGFloat = 280
    static let variantLabel: CGFloat = 36
    static let letterBadge: CGFloat = 24
    static let variantResult: CGFloat = 40
    static let section: CGFloat = 48
    static let variantScale: CGFloat = 0.8
    static var variantFrameScale: CGFloat { agentSize.width / appSize.width }
    static let variantScaleFloor: CGFloat = 0.5
    static let edgeAnchor: CGFloat = inset + header / 2
    static let edgeBend: CGFloat = 36
    static let edgeWidth: CGFloat = 1.4
    static let edgeArc: CGFloat = 26
}

package enum CallCanvasNodeShapeMetrics {
    package static func agentHeight(_ agent: CallCanvasAgent) -> CGFloat { CallCanvasNodeMetrics.agentHeight(agent) }
    package static var headerBottom: CGFloat { CallCanvasNodeMetrics.inset + CallCanvasNodeMetrics.header }
    package static var panelTop: CGFloat { CallCanvasMetrics.panelTop }
    package static var panelSize: CGSize { CallCanvasMetrics.panelSize }
}

package struct CallCanvasNodeCount: Equatable, Sendable {
    package let text: String
    package let fill: Double?

    package init(text: String, fill: Double?) { self.text = text; self.fill = fill }

    package static func agent(_ agent: CallCanvasAgent) -> CallCanvasNodeCount? {
        fraction(agent.doneSteps, of: agent.knownSteps)
    }

    package static func page(_ page: LivePage) -> CallCanvasNodeCount? {
        var total = 0, ticked = 0
        for block in page.blocks {
            switch block.content {
            case .checklist(let list):
                total += list.count; ticked += list.filter(\.checked).count
            case .markdown(let text):
                for line in text.split(whereSeparator: \.isNewline) {
                    let item = line.trimmingCharacters(in: .whitespaces)
                    guard isListItem(item) else { continue }
                    total += 1
                    if item.contains("[x]") || item.contains("[X]") { ticked += 1 }
                }
            default: break
            }
        }
        guard total > 0 else { return nil }
        return CallCanvasNodeCount(text: "\(total) 항목", fill: Double(ticked) / Double(total))
    }

    static func isListItem(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") { return true }
        let digits = line.prefix { $0.isNumber }
        return !digits.isEmpty && (line.dropFirst(digits.count).hasPrefix(". ") || line.dropFirst(digits.count).hasPrefix(") "))
    }

    package static func turn(_ jobs: [TaskStatus]) -> CallCanvasNodeCount? {
        fraction(jobs.filter { $0 == .completed }.count, of: jobs.count)
    }

    static func fraction(_ done: Int, of total: Int) -> CallCanvasNodeCount? {
        guard total > 0 else { return nil }
        return CallCanvasNodeCount(text: "\(done)/\(total)", fill: Double(done) / Double(total))
    }
}

struct CallCanvasTag: View {
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Image(systemName: "cursorarrow").font(.caption2.weight(.bold))
            Text(text).font(.caption2.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(CallPalette.onAccent)
        .fixedSize()
        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
        .background(Capsule().fill(tint))
        .offset(y: -(DarvisSpace.loose.value + DarvisSpace.tight.value))
        .allowsHitTesting(false)
        .accessibilityLabel(text)
    }
}

extension CodingAgent {
    var canvasTint: Color { self == .claude ? CallPalette.corona : CallPalette.run }
}

struct CallCanvasNodeShape<Tile: View, Middle: View>: View {
    let name: String
    let subtitle: String
    let count: CallCanvasNodeCount?
    let chip: (text: String, tint: Color)?
    let height: CGFloat
    var border: Color = CallPalette.line
    @ViewBuilder let tile: () -> Tile
    @ViewBuilder let middle: () -> Middle

    var body: some View {
        let metrics = CallCanvasNodeMetrics.self
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DarvisSpace.compact.value) {
                tile().frame(width: metrics.tile, height: metrics.tile)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1)
                    Text(subtitle.isEmpty ? "—" : subtitle).font(.caption).foregroundStyle(CallPalette.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(height: metrics.header)
            middle()
            Spacer(minLength: 0)
            footer.frame(height: metrics.footer)
        }
        .darvisPadding(.regular)
        .frame(width: metrics.nodeWidth, height: height, alignment: .topLeading)
        .background(CallPalette.panelOpaque)
        .darvisCorner(.field)
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(border))
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            if let fill = count?.fill {
                Capsule().fill(CallPalette.line)
                    .overlay(alignment: .leading) {
                        GeometryReader { box in
                            Capsule().fill(chip?.tint ?? CallPalette.silver).frame(width: box.size.width * min(max(fill, 0), 1))
                        }
                    }
                    .frame(height: DarvisSpace.tight.value)
            } else {
                Spacer(minLength: 0)
            }
            if let count {
                Text(count.text).font(.caption2.monospacedDigit()).foregroundStyle(CallPalette.silver).fixedSize()
            }
            if let chip {
                Text(chip.text).font(.caption2.weight(.semibold)).foregroundStyle(chip.tint).lineLimit(1).fixedSize()
                    .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
                    .background(Capsule().fill(chip.tint.opacity(0.14)))
            }
        }
    }
}

struct CallCanvasNodeTile: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol).font(.caption).foregroundStyle(CallPalette.silver)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(CallPalette.star.opacity(0.06)))
    }
}

struct CallCanvasAgentNode: View {
    let agent: CallCanvasAgent

    var body: some View {
        let running = agent.runningStep
        CallCanvasNodeShape(name: agent.worker ?? agent.agent.title, subtitle: agent.title, count: .agent(agent),
                            chip: (agent.status.title, CallCanvasTurnCard.tint(agent.status)),
                            height: CallCanvasNodeMetrics.agentHeight(agent),
                            border: CallCanvasAsk.isAsking(agent.status) ? CallPalette.corona
                                : agent.status.isTerminal ? CallPalette.line : agent.agent.canvasTint.opacity(0.6)) {
            Text(agent.worker == nil ? agent.agent.glyph : TaskKind.acp.agentGlyph)
                .font(.caption.weight(.bold).monospaced()).foregroundStyle(CallPalette.onAccent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(agent.agent.canvasTint))
        } middle: {
            if let running {
                HStack(spacing: DarvisSpace.tight.value) {
                    Text(Self.mark(.running)).foregroundStyle(Self.tint(.running))
                    Text(running).foregroundStyle(CallPalette.star).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(.caption, design: .monospaced))
                .frame(height: CallCanvasNodeMetrics.textLine)
                .darvisPadding(.top, .tight)
            }
        }
    }

    static func mark(_ state: AgentStep.State?) -> String {
        switch state {
        case .running: return "▸"
        case .failed: return "✕"
        default: return "✓"
        }
    }

    static func tint(_ state: AgentStep.State?) -> Color {
        switch state {
        case .running: return CallPalette.corona
        case .failed: return CallPalette.red
        default: return CallPalette.ok
        }
    }
}

struct CallCanvasPageNode: View {
    let page: LivePage

    var body: some View {
        let failed = page.refreshError != nil
        CallCanvasNodeShape(name: "페이지", subtitle: page.title, count: .page(page),
                            chip: (failed ? StatusWord.failed : StatusWord.done, failed ? CallPalette.red : CallPalette.ok),
                            height: CallCanvasNodeMetrics.pageSize.height) {
            CallCanvasNodeTile(symbol: "doc.richtext")
        } middle: {
            Text(Self.preview(page))
                .font(.caption).foregroundStyle(CallPalette.silver)
                .lineLimit(2).frame(height: CallCanvasNodeMetrics.pagePreview, alignment: .topLeading)
                .darvisPadding(.top, .tight)
        }
    }

    static func preview(_ page: LivePage, scrub: (String) -> String = { $0 }) -> String {
        let text = page.blocks.lazy.compactMap { block -> String? in
            switch block.content {
            case .markdown(let body): return body
            case .table(let header, let rows): return ([header] + rows).map { $0.joined(separator: " · ") }.joined(separator: "\n")
            case .checklist(let items): return items.map { ($0.checked ? "✓ " : "· ") + $0.text }.joined(separator: "\n")
            case .status(let label, let value): return "\(label): \(value)"
            }
        }.first ?? ""
        return scrub(text).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#*>-|` ")) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension LivePage {
    package func canvasPreview(scrub: (String) -> String) -> String { CallCanvasPageNode.preview(self, scrub: scrub) }
}

struct CallCanvasMovable: ViewModifier {
    let id: String
    let at: CGPoint
    let store: any CanvasMoveStore
    let scale: CGFloat
    var name: String = ""
    var penID: String? = nil
    var aliasIDs: [String] = []
    var onClick: (() -> Void)? = nil
    @GestureState private var live: CGSize = .zero
    @State private var passed = false
    @State private var pressAt: CGPoint?
    @State private var size: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activePenID: String { penID ?? id }
    private var allRestedIDs: [String] {
        var out = [id]
        for alias in aliasIDs where alias != id && !out.contains(alias) { out.append(alias) }
        return out
    }

    func body(content: Content) -> some View {
        let moved = store.canvasMoves[id] ?? .zero
        let dragging = live != .zero
        let targetPenID = activePenID
        let restedIDs = allRestedIDs
        let placed = CanvasNodeKind(nodeID: targetPenID).flatMap { kind in
            size == .zero ? nil : CanvasNodeFrame(id: targetPenID, kind: kind, name: name,
                                                  frame: CGRect(origin: CGPoint(x: at.x + moved.width, y: at.y + moved.height), size: size))
        }
        let rested = size == .zero ? nil : CGRect(origin: CGPoint(x: at.x + moved.width, y: at.y + moved.height), size: size)
        let hasSinceDot = restedIDs.contains { store.canvasSinceDots.contains($0) }
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay(alignment: .topTrailing) {
                if hasSinceDot {
                    Circle().fill(CallPalette.corona)
                        .frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
                        .darvisPadding(.compact)
                        .allowsHitTesting(false)
                        .accessibilityLabel("바뀜")
                        .transition(.opacity)
                }
            }
            .scaleEffect(dragging && !reduceMotion ? 1.02 : 1, anchor: .topLeading)
            .shadow(color: .black.opacity(dragging ? 0.45 : 0), radius: 18, y: 8)
            .offset(x: at.x + moved.width + live.width / scale, y: at.y + moved.height + live.height / scale)
            .gesture(DragGesture(minimumDistance: onClick == nil ? CanvasClick.threshold : 0, coordinateSpace: .global)
                .updating($live) { value, state, _ in
                    if onClick == nil || passed || CanvasClick.passes(value.translation) { state = value.translation }
                }
                .onChanged { value in
                    if value.startLocation != pressAt { pressAt = value.startLocation; passed = false }
                    if onClick != nil, !passed {
                        guard CanvasClick.passes(value.translation) else { return }
                        passed = true
                    }
                    store.canvasLive[id] = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
                }
                .onEnded { value in
                    let click = onClick != nil && CanvasClick.isClick(value.translation, passed: passed)
                    passed = false
                    pressAt = nil
                    store.canvasLive[id] = nil
                    if click { onClick?(); return }
                    store.canvasMoves[id] = CGSize(width: moved.width + value.translation.width / scale,
                                                   height: moved.height + value.translation.height / scale)
                })
            .onChange(of: dragging) { _, now in if !now { store.canvasLive[id] = nil } }
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: dragging)
            .onChange(of: targetPenID) { old, _ in
                if old != targetPenID { store.canvasPlaced(old, frame: nil) }
                store.canvasPlaced(targetPenID, frame: placed)
            }
            .onChange(of: placed, initial: true) { _, frame in store.canvasPlaced(targetPenID, frame: frame) }
            .onChange(of: restedIDs) { old, new in
                for removed in Set(old).subtracting(new) {
                    store.canvasRested(removed, frame: nil)
                    store.canvasLiveAlias(removed, present: false)
                }
                for key in new {
                    store.canvasRested(key, frame: rested)
                    store.canvasLiveAlias(key, present: rested != nil)
                }
            }
            .onChange(of: rested, initial: true) { _, frame in
                for key in restedIDs {
                    store.canvasRested(key, frame: frame)
                    store.canvasLiveAlias(key, present: frame != nil)
                }
            }
            .preference(key: CanvasWorldBoundsKey.self,
                        value: size == .zero ? .null : CGRect(origin: CGPoint(x: at.x + moved.width, y: at.y + moved.height), size: size))
            .onDisappear {
                store.canvasPlaced(targetPenID, frame: nil)
                for key in restedIDs {
                    store.canvasRested(key, frame: nil)
                    store.canvasLiveAlias(key, present: false)
                }
            }
    }
}

extension View {
    func canvasMovable(_ id: String, at: CGPoint, store: any CanvasMoveStore, scale: CGFloat, name: String = "",
                       penID: String? = nil, aliasIDs: [String] = [], onClick: (() -> Void)? = nil) -> some View {
        modifier(CallCanvasMovable(id: id, at: at, store: store, scale: scale, name: name, penID: penID, aliasIDs: aliasIDs, onClick: onClick))
    }
}

package struct CallCanvasBackdrop: View {
    let viewport: CallCanvasViewport

    package init(viewport: CallCanvasViewport) { self.viewport = viewport }

    package var body: some View {
        Canvas { context, size in
            guard let grid = CallCanvasGrid(scale: viewport.scale) else { return }
            let radius = CallCanvasGrid.radius(scale: viewport.scale)
            let kept = CallPalette.star.opacity(CallCanvasGrid.dotOpacity)
            let fading = CallPalette.star.opacity(CallCanvasGrid.dotOpacity * grid.minorFade)
            let step = grid.step
            let firstColumn = Int((-viewport.pan.width / step).rounded(.down)) - 1
            let firstRow = Int((-viewport.pan.height / step).rounded(.down)) - 1
            var column = firstColumn
            var x = viewport.pan.width + CGFloat(column) * step
            while x <= size.width + step {
                var row = firstRow
                var y = viewport.pan.height + CGFloat(row) * step
                while y <= size.height + step {
                    let stays = column % 2 == 0 && row % 2 == 0
                    if stays || grid.minorFade > 0 {
                        context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                                     with: .color(stays ? kept : fading))
                    }
                    row += 1; y += step
                }
                column += 1; x += step
            }
        }
        .background(CallPalette.space)
        .accessibilityHidden(true)
    }
}

package struct CallCanvasGrid: Equatable, Sendable {
    package static let minSpacing: CGFloat = 14
    static let dotOpacity: CGFloat = 0.08
    package static let worldStep: CGFloat = CallCanvasMetrics.dotStep
    package let step: CGFloat
    package let minorFade: CGFloat

    package init?(scale: CGFloat) {
        var step = Self.worldStep * scale
        guard step.isFinite, step > 0 else { return nil }
        while step < Self.minSpacing { step *= 2 }
        self.step = step
        minorFade = min(1, max(0, (step - Self.minSpacing) / (Self.minSpacing / 2)))
    }

    static func radius(scale: CGFloat) -> CGFloat { max(0.6, 0.75 * min(scale, 2)) }
}
#endif
