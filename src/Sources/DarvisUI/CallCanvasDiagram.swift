#if os(macOS)
import SwiftUI
import DarvisCore

package struct CallCanvasDiagramLayout: Equatable, Sendable {
    package var boxes: [String: CGRect] = [:]
    package var groups: [String: CGRect] = [:]
    package var size: CGSize = .zero

    static let boxSize = CGSize(width: 176, height: 60)
    static let noteSize = CGSize(width: 176, height: 112)
    static let frameSize = CGSize(width: 176, height: 132)
    static let columnStep: CGFloat = 240
    static let rowGap: CGFloat = 24
    static let inset: CGFloat = 14
    static let groupLabel: CGFloat = 20
    static let bandGap: CGFloat = 28

    package static func layout(_ diagram: CanvasDiagram) -> CallCanvasDiagramLayout {
        let ids = diagram.boxes.map(\.id)
        var column = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
        var back = Set<Int>(), walk: [String: Bool] = [:]
        func visit(_ id: String) {
            walk[id] = true
            for (index, edge) in diagram.edges.enumerated() where edge.from == id {
                switch walk[edge.to] { case true?: back.insert(index); case nil: visit(edge.to); case false?: break }
            }
            walk[id] = false
        }
        let targets = Set(diagram.edges.map(\.to))
        for id in ids where walk[id] == nil && !targets.contains(id) { visit(id) }
        for id in ids where walk[id] == nil { visit(id) }
        let last = max(ids.count - 1, 0)
        for _ in 0..<ids.count {
            var moved = false
            for (index, edge) in diagram.edges.enumerated() where !back.contains(index) {
                guard let from = column[edge.from], let to = column[edge.to], to < from + 1, from + 1 <= last else { continue }
                column[edge.to] = from + 1
                moved = true
            }
            if !moved { break }
        }
        var bands: [(group: String?, boxes: [CanvasDiagram.Box])] = diagram.groups.compactMap { group in
            let members = diagram.boxes.filter { $0.group == group.id }
            return members.isEmpty ? nil : (group.id, members)
        }
        let loose = diagram.boxes.filter { box in box.group == nil || !diagram.groups.contains { $0.id == box.group } }
        if !loose.isEmpty { bands.append((nil, loose)) }
        let joined = Set(diagram.edges.flatMap { [$0.from, $0.to] })
        var result = CallCanvasDiagramLayout()
        var top: CGFloat = 0
        for band in bands {
            let head = band.group == nil ? inset : groupLabel + inset
            var tallest: CGFloat = 0
            let loose = band.boxes.filter { !joined.contains($0.id) }.map(\.id)
            for (col, members) in Dictionary(grouping: band.boxes, by: { loose.firstIndex(of: $0.id) ?? column[$0.id] ?? 0 }) {
                var y: CGFloat = 0
                for box in members {
                    let size = Self.size(box)
                    result.boxes[box.id] = CGRect(origin: CGPoint(x: inset + CGFloat(col) * columnStep, y: top + head + y), size: size)
                    y += size.height + rowGap
                }
                tallest = max(tallest, y - rowGap)
            }
            let height = head + tallest + inset
            if let group = band.group {
                let cols = band.boxes.compactMap { result.boxes[$0.id].map { Int((($0.minX - inset) / columnStep).rounded()) } }
                let left = CGFloat(cols.min() ?? 0) * columnStep, right = CGFloat(cols.max() ?? 0) * columnStep + boxSize.width + inset * 2
                result.groups[group] = CGRect(x: left, y: top, width: right - left, height: height)
            }
            top += height + bandGap
        }
        let right = result.boxes.values.map(\.maxX).max().map { $0 + inset } ?? 0
        result.size = CGSize(width: right, height: max(top - bandGap, 0))
        return result
    }

    package static func route(_ from: CGRect, _ to: CGRect) -> [CGPoint] {
        if to.maxX <= from.minX {
            let below = max(from.maxY, to.maxY) + rowGap
            return [CGPoint(x: from.midX, y: from.maxY), CGPoint(x: from.midX, y: below), CGPoint(x: to.midX, y: below), CGPoint(x: to.midX, y: to.maxY)]
        }
        let (start, end) = ends(from, to)
        if start.y == from.midY {
            let mid = (start.x + end.x) / 2
            return [start, CGPoint(x: mid, y: start.y), CGPoint(x: mid, y: end.y), end]
        }
        let mid = (start.y + end.y) / 2
        return [start, CGPoint(x: start.x, y: mid), CGPoint(x: end.x, y: mid), end]
    }

    package static func ends(_ from: CGRect, _ to: CGRect) -> (CGPoint, CGPoint) {
        if to.minX >= from.maxX { return (CGPoint(x: from.maxX, y: from.midY), CGPoint(x: to.minX, y: to.midY)) }
        if to.maxX <= from.minX { return (CGPoint(x: from.minX, y: from.midY), CGPoint(x: to.maxX, y: to.midY)) }
        return to.midY >= from.midY ? (CGPoint(x: from.midX, y: from.maxY), CGPoint(x: to.midX, y: to.minY))
            : (CGPoint(x: from.midX, y: from.minY), CGPoint(x: to.midX, y: to.maxY))
    }

    static func size(_ box: CanvasDiagram.Box) -> CGSize {
        switch box.style { case nil: boxSize; case .note: noteSize; case .frame: frameSize }
    }
}

package struct CallCanvasDiagramMarks: Equatable, Sendable {
    package var tags: [String: String] = [:]
    package var titles: [String: String] = [:]

    package static func of(_ diagram: CanvasDiagram, tasks: [TaskRecord], pages: [LivePage], bots: BotCatalog?) -> CallCanvasDiagramMarks {
        var marks = CallCanvasDiagramMarks()
        marks.tags = diagram.liveTags(tasks).mapValues { $0.displayName(in: bots) }
        for node in diagram.boxes.compactMap(\.frame) {
            if node.hasPrefix("agent-"), let id = UUID(uuidString: String(node.dropFirst(6))), let task = tasks.first(where: { $0.id == id }) {
                marks.titles[node] = task.title
            } else if let page = pages.first(where: { CanvasGraph.pageID($0) == node }) { marks.titles[node] = page.title }
        }
        return marks
    }

    package static func frameEdges(_ diagram: CanvasDiagram) -> [CanvasEdge] {
        diagram.boxes.compactMap { box in box.frame.map { CanvasEdge(from: "box-\(box.id)", to: $0, kind: .frame, live: false) } }
    }

    package static func frames(_ diagram: CanvasDiagram, origin: CGPoint) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: CallCanvasDiagramLayout.layout(diagram).boxes.map { ("box-\($0.key)", $0.value.offsetBy(dx: origin.x, dy: origin.y)) })
    }
}

package struct CallCanvasBoxState: Equatable, Sendable {
    package enum Tone: Equatable, Sendable { case idle, working(CodingAgent), succeeded, failed, ended }
    package let tone: Tone
    package let tag: String?

    package static func of(box: String, in tasks: [TaskRecord], since: Date) -> CallCanvasBoxState {
        guard let job = tasks.filter({ $0.canvasBox == box && $0.kind.isCodingAgent && $0.createdAt >= since }).max(by: { $0.createdAt < $1.createdAt }) else {
            return CallCanvasBoxState(tone: .idle, tag: nil)
        }
        let name = job.kind == .acp ? job.target : job.kind.agent.title
        guard job.status.isTerminal else { return CallCanvasBoxState(tone: .working(job.kind.agent), tag: "\(name) · \(AgentLiveLine.line(for: job).text)") }
        let tone: Tone = job.status == .failed || job.agentOutcome == .failed ? .failed
            : job.status == .completed && job.agentOutcome == .succeeded ? .succeeded : .ended
        return CallCanvasBoxState(tone: tone, tag: "\(name) · \(job.statusTitle)")
    }

    var tint: Color {
        switch tone {
        case .idle: CallPalette.line
        case .working(let agent): agent.canvasTint
        case .succeeded: CallPalette.ok
        case .failed: CallPalette.red
        case .ended: CallPalette.silver
        }
    }
}

struct CallCanvasDiagramBlock: View {
    let diagram: CanvasDiagram
    let tasks: [TaskRecord]
    let since: Date
    let origin: CGPoint
    let store: any CanvasMoveStore
    let scale: CGFloat
    var marks = CallCanvasDiagramMarks()

    static func width(_ diagram: CanvasDiagram?) -> CGFloat {
        diagram.map { CallCanvasDiagramLayout.layout($0).size.width + CallCanvasNodeMetrics.columnGap } ?? 0
    }

    var body: some View {
        let layout = CallCanvasDiagramLayout.layout(diagram)
        let placed = Dictionary(uniqueKeysWithValues: layout.boxes.map { id, rect in
            let moved = store.canvasMoves["box-\(id)"] ?? .zero, live = store.canvasLive["box-\(id)"] ?? .zero
            return (id, rect.offsetBy(dx: origin.x + moved.width + live.width, dy: origin.y + moved.height + live.height))
        })
        let hues = Self.hues(diagram)
        ZStack(alignment: .topLeading) {
            ForEach(diagram.groups.filter { layout.groups[$0.id] != nil && CanvasSkeleton.isSlot($0.id) }, id: \.id) { group in
                let rect = layout.groups[group.id]!.offsetBy(dx: origin.x, dy: origin.y)
                CallCanvasSkeletonBand(size: rect.size).offset(x: rect.minX, y: rect.minY).allowsHitTesting(false)
            }
            ForEach(diagram.groups.filter { layout.groups[$0.id] != nil && !CanvasSkeleton.isSlot($0.id) }, id: \.id) { group in
                let rect = layout.groups[group.id]!.offsetBy(dx: origin.x, dy: origin.y)
                let hue = hues[group.id] ?? CallPalette.silver
                RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                    .fill(hue.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(hue.opacity(0.3), lineWidth: 1))
                    .frame(width: rect.width, height: rect.height)
                    .overlay(alignment: .topLeading) {
                        Text(group.label).font(.caption2.weight(.bold).smallCaps()).foregroundStyle(hue).lineLimit(1)
                            .darvisPadding(.horizontal, .regular).darvisPadding(.top, .tight)
                    }
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
                    .accessibilityLabel(group.label)
            }
            ForEach(Array(diagram.edges.enumerated()), id: \.offset) { _, edge in
                if let from = placed[edge.from], let to = placed[edge.to] {
                    if CanvasSkeleton.isSlot(edge.to) {
                        Self.line(from, to).stroke(CallPalette.silver.opacity(0.5), style: CallCanvasSkeletonSlot.dash)
                            .allowsHitTesting(false)
                    } else {
                        Self.line(from, to).stroke(Self.hue(of: edge.from, in: diagram, hues: hues), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            .allowsHitTesting(false)
                    }
                }
            }
            ForEach(Array(diagram.edges.enumerated()).filter { $0.element.label != nil }, id: \.offset) { _, edge in
                if let from = placed[edge.from], let to = placed[edge.to], let label = edge.label {
                    let point = Self.labelPoint(from, to)
                    let hue = Self.hue(of: edge.from, in: diagram, hues: hues)
                    Text(label).font(.caption2.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1).fixedSize()
                        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
                        .background(Capsule().fill(CallPalette.panelOpaque))
                        .overlay(Capsule().strokeBorder(hue, lineWidth: 1))
                        .position(point)
                        .allowsHitTesting(false)
                }
            }
            ForEach(diagram.boxes.filter { CanvasSkeleton.isSlot($0.id) }, id: \.id) { box in
                if let rect = layout.boxes[box.id] {
                    CallCanvasSkeletonSlot(size: CallCanvasDiagramLayout.size(box), first: box.id == diagram.boxes.first { CanvasSkeleton.isSlot($0.id) }?.id,
                                           hue: box.group.flatMap { hues[$0] })
                        .offset(x: origin.x + rect.minX, y: origin.y + rect.minY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            ForEach(diagram.boxes.filter { !CanvasSkeleton.isSlot($0.id) }, id: \.id) { box in
                if let rect = layout.boxes[box.id] {
                    CallCanvasDiagramBox(box: box, state: CallCanvasBoxState.of(box: box.id, in: tasks, since: since), author: marks.tags[box.id],
                                         title: box.frame.flatMap { marks.titles[$0] }, hue: box.group.flatMap { hues[$0] })
                        .canvasMovable("box-\(box.id)", at: CGPoint(x: origin.x + rect.minX, y: origin.y + rect.minY), store: store, scale: scale, name: box.label)
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topLeading)))
                }
            }
        }
    }

    static func hues(_ diagram: CanvasDiagram) -> [String: Color] {
        Dictionary(diagram.groups.filter { !CanvasSkeleton.isSlot($0.id) }.enumerated().map { ($0.element.id, CallPalette.groupHues[$0.offset % CallPalette.groupHues.count]) },
                   uniquingKeysWith: { first, _ in first })
    }

    static func hue(of box: String, in diagram: CanvasDiagram, hues: [String: Color]) -> Color {
        diagram.boxes.first { $0.id == box }?.group.flatMap { hues[$0] } ?? CallPalette.silver
    }

    static func labelPoint(_ from: CGRect, _ to: CGRect) -> CGPoint {
        let corners = CallCanvasDiagramLayout.route(from, to)
        return CGPoint(x: (corners[1].x + corners[2].x) / 2, y: (corners[1].y + corners[2].y) / 2)
    }

    static func line(_ from: CGRect, _ to: CGRect) -> Path {
        let corners = CallCanvasDiagramLayout.route(from, to)
        var path = Path()
        path.addLines(corners)
        guard let end = corners.last, corners.count > 1 else { return path }
        let before = corners[corners.count - 2]
        let length = max(hypot(end.x - before.x, end.y - before.y), 1)
        let dx = (end.x - before.x) / length, dy = (end.y - before.y) / length
        path.move(to: CGPoint(x: end.x - 7 * dx - 5 * dy, y: end.y - 7 * dy + 5 * dx))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x - 7 * dx + 5 * dy, y: end.y - 7 * dy - 5 * dx))
        return path
    }
}

struct CallCanvasSkeletonSlot: View {
    let size: CGSize
    var first = false
    var hue: Color?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = 0

    static let tag = "구조도 그리는 중"
    static let dash = StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 4]) // design-ok:

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Capsule().fill(CallPalette.star.opacity(0.12)).frame(width: size.width * 0.62, height: DarvisSpace.regular.value)
            Capsule().fill(CallPalette.star.opacity(0.08)).frame(width: size.width * 0.38, height: DarvisSpace.compact.value)
        }
        .darvisPadding(.horizontal, .regular)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .overlay {
            if !reduceMotion {
                LinearGradient(colors: [.clear, CallPalette.star.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: size.width * 0.5)
                    .offset(x: (phase * 2 - 1) * size.width)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
            .strokeBorder((hue ?? CallPalette.silver).opacity(0.5), style: Self.dash))
        .overlay(alignment: .topLeading) {
            if first {
                Text(Self.tag).font(.caption2.weight(.semibold)).foregroundStyle(CallPalette.silver).lineLimit(1).fixedSize()
                    .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
                    .background(Capsule().fill(CallPalette.panelOpaque))
                    .overlay(Capsule().strokeBorder(CallPalette.line, lineWidth: 1))
                    .offset(y: -(DarvisSpace.loose.value + DarvisSpace.tight.value))
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
        }
        .accessibilityElement()
        .accessibilityLabel(Self.tag)
    }
}

struct CallCanvasSkeletonBand: View {
    let size: CGSize

    var body: some View {
        RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
            .fill(CallPalette.star.opacity(0.03))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                .strokeBorder(CallPalette.silver.opacity(0.3), style: CallCanvasSkeletonSlot.dash))
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topLeading) {
                Capsule().fill(CallPalette.star.opacity(0.1)).frame(width: size.width * 0.2, height: DarvisSpace.compact.value)
                    .darvisPadding(.horizontal, .regular).darvisPadding(.top, .compact)
            }
            .accessibilityHidden(true)
    }
}

struct CallCanvasDiagramBox: View {
    let box: CanvasDiagram.Box
    let state: CallCanvasBoxState
    var author: String?
    var title: String?
    var hue: Color?

    var body: some View {
        let size = CallCanvasDiagramLayout.size(box)
        content
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(fill))
            .overlay(alignment: .leading) {
                if let hue, box.style == nil {
                    Capsule().fill(hue).frame(width: 3).darvisPadding(.vertical, .regular)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                .strokeBorder(state.tone == .idle ? (hue?.opacity(0.55) ?? CallPalette.silver.opacity(0.4)) : state.tint.opacity(0.9),
                              lineWidth: state.tone == .idle ? 1.5 : 2))
            .overlay(alignment: .topLeading) {
                if let tag = state.tag { CallCanvasTag(text: tag, tint: state.tint) }
            }
            .overlay(alignment: .topTrailing) {
                if let author { CallCanvasTag(text: author, tint: box.author?.bot == nil ? CallPalette.star : CallPalette.corona) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel([box.label, title, state.tag, author.map { "\($0) 그리는 중" }].compactMap { $0 }.joined(separator: ", "))
    }

    private var fill: Color {
        box.style == .note ? CallPalette.corona.opacity(0.16) : CallPalette.graphite
    }

    @ViewBuilder private var content: some View {
        switch box.style {
        case nil:
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text(box.label).font(.callout.weight(.medium)).foregroundStyle(CallPalette.star).lineLimit(2)
                if let kind = box.kind { Text(kind).font(.caption2.smallCaps()).foregroundStyle(CallPalette.dim).lineLimit(1) }
            }
            .darvisPadding(.horizontal, .regular)
            .frame(maxHeight: .infinity, alignment: .leading)
        case .note:
            Text(box.label).font(.caption).foregroundStyle(CallPalette.star).lineLimit(6)
                .darvisPadding(.regular)
        case .frame:
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: "rectangle.on.rectangle").font(.caption).foregroundStyle(CallPalette.silver)
                    Text(box.label).font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .darvisPadding(.horizontal, .regular)
                .frame(height: CallCanvasNodeMetrics.grab)
                .background(CallPalette.star.opacity(0.05))
                Rectangle().fill(CallPalette.line).frame(height: 1)
                Text(title ?? "캔버스에 없는 화면")
                    .font(.caption).foregroundStyle(title == nil ? CallPalette.dim : CallPalette.silver).lineLimit(3)
                    .darvisPadding(.regular)
            }
        }
    }
}
#endif
