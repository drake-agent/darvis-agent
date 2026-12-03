#if os(macOS)
import SwiftUI
import DarvisCore

enum CanvasTextPenSpace {
    static let name = "canvasDetailBody"
}

extension View {
    func canvasTextUnit(_ pen: CallCanvasPenState?, node: String, id: String, text: String) -> some View {
        onGeometryChange(for: CanvasTextUnit.self) { CanvasTextUnit(id: id, text: text, frame: $0.frame(in: .named(CanvasTextPenSpace.name))) } action: { unit in
            pen?.textUnits["\(node)|\(id)"] = unit
        }
    }
}

struct CanvasTextPenLayer: View {
    @Bindable var pen: CallCanvasPenState
    let node: String

    private static let style = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)

    var body: some View {
        let strokes = pen.textStrokes.filter { $0.node == node }
        ZStack {
            if !strokes.isEmpty || !pen.textDrawing.isEmpty {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Canvas { graphics, size in
                        for stroke in strokes {
                            let opacity = CallCanvasPenState.opacity(from: stroke.fadeFrom, now: context.date)
                            graphics.stroke(path(stroke.points), with: .color(CallPalette.red.opacity(opacity)), style: Self.style)
                            if let gesture = stroke.gesture, let box = CanvasMark.box(stroke.points) {
                                let word = Text(gesture.word).font(.caption2.weight(.semibold)).foregroundColor(CallPalette.red.opacity(opacity))
                                graphics.draw(word, at: CGPoint(x: size.width - DarvisSpace.compact.value, y: box.minY), anchor: .topTrailing)
                            }
                        }
                        graphics.stroke(path(pen.textDrawing), with: .color(CallPalette.red), style: Self.style)
                    }
                }
                .allowsHitTesting(false)
            }
            if pen.on {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(CanvasTextPenSpace.name)).onChanged { value in
                        pen.addText(value.location)
                    }.onEnded { _ in pen.finishText(on: node) })
                    .onContinuousHover { phase in
                        if case .active = phase { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private func path(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            if points.count == 1 { path.addLine(to: first) }
        }
    }
}

struct CanvasTextPenTag: View {
    var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Image(systemName: "pencil.tip").font(.caption2.weight(.bold))
            Text("줄 \(CanvasTextGesture.strike.word) · 괄호 \(CanvasTextGesture.bracket.word) · 동그라미 \(CanvasTextGesture.loop.word)")
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(CallPalette.onAccent)
        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
        .background(Capsule().fill(CallPalette.red))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("펜 켜짐")
    }
}
#endif
