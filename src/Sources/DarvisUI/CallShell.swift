#if os(macOS)
import SwiftUI
import DarvisCore

struct MorphShape: Shape {
    var rect: CGRect
    var top: CGFloat
    var bottom: CGFloat
    func path(in _: CGRect) -> Path {
        UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom,
                               topTrailingRadius: top, style: .continuous).path(in: rect)
    }
}

package struct CallFaceFrame: Equatable {
    package var center: CGPoint
    package var diameter: CGFloat
}

package struct CallFaceFrameKey: PreferenceKey {
    package static let defaultValue: CallFaceFrame? = nil
    package static func reduce(value: inout CallFaceFrame?, nextValue: () -> CallFaceFrame?) { value = nextValue() ?? value }
}

package enum CallShellMetrics {
    package static let margin: CGFloat = 28
    package static let radius: CGFloat = 24
    package static let space = "callShell"
    package static let notchRadius: CGFloat = 10
}

package struct CallShell<Content: View>: View {

    @Bindable var call: CallWindowState
    let faceState: DarvisCharacterState
    let color: DarvisRGB
    let content: Content

    package init(call: CallWindowState, faceState: DarvisCharacterState, color: DarvisRGB, @ViewBuilder content: () -> Content) {
        self.call = call; self.faceState = faceState; self.color = color; self.content = content()
    }

    package var body: some View {
        GeometryReader { geometry in
            let card = CGRect(x: CallShellMetrics.margin, y: call.cardTop, width: max(0, geometry.size.width - 2 * CallShellMetrics.margin),
                              height: max(0, geometry.size.height - call.cardTop - CallShellMetrics.margin))
            let p = min(1, max(0, call.morph))
            let start = call.notchRect == .zero ? CGRect(x: card.midX - 100, y: 0, width: 200, height: 32) : call.notchRect
            let frame = Self.mix(start, card, p)
            let top = CallShellMetrics.radius * p, bottom = CallShellMetrics.notchRadius + (CallShellMetrics.radius - CallShellMetrics.notchRadius) * p
            let shape = MorphShape(rect: frame, top: top, bottom: bottom)
            ZStack(alignment: .topLeading) {
                if call.layout == .bubble {
                    if !call.drawsOffscreen { CallGlassBlur().mask(shape) }
                    shape.fill(CallPalette.space.opacity(0.62))
                } else {
                    shape.fill(CallPalette.space)
                }
                content
                    .frame(width: card.width, height: card.height)
                    .padding(.leading, card.minX).padding(.top, card.minY)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .opacity(Self.contentOpacity(p))
                    .mask(shape)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .overlayPreferenceValue(CallFaceFrameKey.self) { target in
                if p < 1, let target {
                    flyingFace(target: target, start: start, p: p)
                }
            }
        }
        .coordinateSpace(name: CallShellMetrics.space)
        .environment(\.colorScheme, call.lightScene ? .light : .dark)
    }

    private func flyingFace(target: CallFaceFrame, start: CGRect, p: Double) -> some View {
        let from = call.notchFaceRect == .zero
            ? CGRect(x: start.minX + 22, y: start.midY - 10, width: 20, height: 20) : call.notchFaceRect
        let e = Self.ease(p)
        let diameter = from.width + (target.diameter - from.width) * e
        let center = CGPoint(x: from.midX + (target.center.x - from.midX) * e, y: from.midY + (target.center.y - from.midY) * e)
        return DarvisCharacter(state: faceState, diameter: diameter, color: color, animates: false, canvasDiameter: 230)
            .position(center)
            .allowsHitTesting(false)
    }

    package static func mix(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        let e = ease(t)
        return CGRect(x: a.minX + (b.minX - a.minX) * e, y: a.minY + (b.minY - a.minY) * e,
                      width: a.width + (b.width - a.width) * e, height: a.height + (b.height - a.height) * e)
    }

    package static func contentOpacity(_ p: Double) -> Double { min(1, max(0, (p - 0.6) / 0.4)) }

    package static func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        let smooth = t * t * t * (t * (6 * t - 15) + 10)
        return smooth + 0.04 * sin(.pi * t) * t
    }
}
#endif
