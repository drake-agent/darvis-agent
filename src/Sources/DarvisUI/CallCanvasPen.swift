#if os(macOS)
import SwiftUI
import DarvisCore

@MainActor @Observable
package final class CallCanvasPenState {
    package struct Stroke: Identifiable, Equatable {
        package let id: UUID
        package var points: [CGPoint]
        package var mark: UUID?
        package var marks: [UUID]
        package var fadeFrom: Date?

        package init(id: UUID = UUID(), points: [CGPoint], mark: UUID?, marks: [UUID]? = nil, fadeFrom: Date?) {
            self.id = id; self.points = points
            let resolved = marks ?? (mark.map { [$0] } ?? [])
            self.mark = mark ?? resolved.first
            self.marks = resolved
            self.fadeFrom = fadeFrom
        }
    }

    package var on = false
    package var strokes: [Stroke] = []
    package var drawing: [CGPoint] = []
    @ObservationIgnored package var nodes: [String: CanvasNodeFrame] = [:]
    @ObservationIgnored package var liveAliases: Set<String> = []
    @ObservationIgnored package var onStroke: ((CGRect) -> UUID?)?
    @ObservationIgnored package var onStrokePoints: (([CGPoint], CGRect) -> [UUID])?

    package struct TextStroke: Identifiable, Equatable {
        package let id: UUID
        package var node: String
        package var points: [CGPoint]
        package var gesture: CanvasTextGesture?
        package var mark: UUID?
        package var fadeFrom: Date?

        package init(id: UUID = UUID(), node: String, points: [CGPoint], gesture: CanvasTextGesture?, mark: UUID?, fadeFrom: Date?) {
            self.id = id; self.node = node; self.points = points; self.gesture = gesture; self.mark = mark; self.fadeFrom = fadeFrom
        }
    }

    package var textStrokes: [TextStroke] = []
    package var textDrawing: [CGPoint] = []
    @ObservationIgnored package var textUnits: [String: CanvasTextUnit] = [:]
    @ObservationIgnored package var onTextStroke: ((String, CanvasTextGesture, [CanvasTextUnit]) -> UUID?)?
    @ObservationIgnored package var onSend: ((String) -> Void)?

    package func waitingText(on node: String) -> Int {
        textStrokes.filter { $0.node == node && $0.mark != nil && $0.fadeFrom == nil }.count
    }

    package func addText(_ point: CGPoint) { textDrawing.append(point) }

    package func finishText(on node: String, now: Date = Date()) {
        let points = textDrawing
        textDrawing = []
        guard let box = CanvasMark.box(points) else { return }
        let gesture = CanvasTextGesture.classify(points)
        let units = textUnits.filter { $0.key.hasPrefix(node + "|") }.map(\.value)
        let lines = gesture.map { CanvasTextMark.lines($0, box: box, units: units) } ?? []
        let mark = gesture.flatMap { gesture in lines.isEmpty ? nil : onTextStroke?(node, gesture, lines) }
        textStrokes.append(TextStroke(id: UUID(), node: node, points: points, gesture: mark == nil ? nil : gesture, mark: mark,
                                      fadeFrom: mark == nil ? now : nil))
    }

    package init() {}

    package func target(_ box: CGRect) -> CanvasNodeFrame? { CanvasMark.target(box, nodes: Array(nodes.values)) }

    package func targets(_ points: [CGPoint]) -> [CanvasNodeFrame] { CanvasMark.targets(points: points, nodes: Array(nodes.values)) }

    package var liveNodes: Set<String> { Set(nodes.keys).union(liveAliases) }

    func add(_ point: CGPoint) { drawing.append(point) }

    func finish(now: Date = Date()) {
        let points = drawing
        drawing = []
        guard let box = CanvasMark.box(points) else { return }
        let made: [UUID]
        if let onStrokePoints {
            made = onStrokePoints(points, box)
        } else if let one = onStroke?(box) {
            made = [one]
        } else {
            made = []
        }
        strokes.append(Stroke(id: UUID(), points: points, mark: made.first, marks: made, fadeFrom: made.isEmpty ? now : nil))
    }

    package func rode(_ marks: [UUID], at: Date) {
        let ridden = Set(marks)
        for index in strokes.indices {
            let strokeMarks = strokes[index].marks
            let hit = strokeMarks.isEmpty
                ? strokes[index].mark.map(ridden.contains) == true
                : strokeMarks.contains(where: ridden.contains)
            if hit { strokes[index].fadeFrom = at }
        }
        for index in textStrokes.indices where textStrokes[index].mark.map(ridden.contains) == true { textStrokes[index].fadeFrom = at }
    }

    package func prune(now: Date = Date()) {
        let over: (Date?) -> Bool = { $0.map { now.timeIntervalSince($0) >= CanvasMark.fadeSeconds } ?? false }
        if strokes.contains(where: { over($0.fadeFrom) }) { strokes.removeAll { over($0.fadeFrom) } }
        if textStrokes.contains(where: { over($0.fadeFrom) }) { textStrokes.removeAll { over($0.fadeFrom) } }
    }

    package func reset() {
        on = false
        strokes = []
        drawing = []
        textStrokes = []
        textDrawing = []
        textUnits = [:]
    }

    static func opacity(_ stroke: Stroke, now: Date) -> Double { opacity(from: stroke.fadeFrom, now: now) }

    static func opacity(from: Date?, now: Date) -> Double {
        guard let from else { return 1 }
        let left = CanvasMark.fadeSeconds - now.timeIntervalSince(from)
        return min(1, max(0, left))
    }
}

struct CallCanvasPenLayer: View {
    @Bindable var pen: CallCanvasPenState
    let viewport: CallCanvasViewport

    var body: some View {
        ZStack(alignment: .top) {
            if !pen.strokes.isEmpty || !pen.drawing.isEmpty {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Canvas { graphics, _ in
                        for stroke in pen.strokes {
                            graphics.stroke(path(stroke.points), with: .color(CallPalette.red.opacity(CallCanvasPenState.opacity(stroke, now: context.date))),
                                            style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        }
                        graphics.stroke(path(pen.drawing), with: .color(CallPalette.red), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                }
                .allowsHitTesting(false)
            }
            if pen.on {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        pen.add(viewport.world(value.location))
                    }.onEnded { _ in pen.finish() })
                    .onContinuousHover { phase in
                        if case .active = phase { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
                    }
                penTag
            }
        }
        .accessibilityHidden(!pen.on)
    }

    private func path(_ points: [CGPoint]) -> Path {
        Path { path in
            let view = points.map { CGPoint(x: $0.x * viewport.scale + viewport.pan.width, y: $0.y * viewport.scale + viewport.pan.height) }
            guard let first = view.first else { return }
            path.move(to: first)
            for point in view.dropFirst() { path.addLine(to: point) }
            if view.count == 1 { path.addLine(to: first) }
        }
    }

    private var penTag: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Image(systemName: "pencil.tip").font(.caption2.weight(.bold))
            Text("리드라인 · esc 끝").font(.caption2.weight(.semibold))
        }
        .foregroundStyle(CallPalette.onAccent)
        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
        .background(Capsule().fill(CallPalette.red))
        .padding(.top, CallCanvasTopBarMetrics.clearance)
        .allowsHitTesting(false)
        .accessibilityLabel("리드라인 켜짐")
    }
}
#endif
