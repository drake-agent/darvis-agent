import SwiftUI

package enum NotchGoo {
    package static let dragThreshold: CGFloat = 8
    package static let anchorRadius: CGFloat = 11
    package static let blobRadius: CGFloat = 18
    package static let maxStretch: CGFloat = 240
    package static let neckMin: CGFloat = 3

    package static func startsDrag(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) > dragThreshold
    }

    package static func blobCenter(anchor: CGPoint, cursor: CGPoint) -> CGPoint {
        let dx = cursor.x - anchor.x, dy = cursor.y - anchor.y
        let distance = hypot(dx, dy)
        guard distance > maxStretch else { return cursor }
        let scale = maxStretch / distance
        return CGPoint(x: anchor.x + dx * scale, y: anchor.y + dy * scale)
    }

    package static func neckHalfWidth(distance: CGFloat) -> CGFloat {
        let t = min(1, max(0, distance / maxStretch))
        let eased = 1 - (1 - t) * (1 - t)
        return anchorRadius - (anchorRadius - neckMin) * eased
    }

    package static func path(anchor: CGPoint, blob: CGPoint) -> Path {
        let blobCircle = Path(ellipseIn: CGRect(x: blob.x - blobRadius, y: blob.y - blobRadius, width: 2 * blobRadius, height: 2 * blobRadius))
        let dx = blob.x - anchor.x, dy = blob.y - anchor.y
        let distance = hypot(dx, dy)
        guard distance > 0.5 else { return blobCircle }
        let along = CGPoint(x: dx / distance, y: dy / distance)
        let across = CGPoint(x: -along.y, y: along.x)
        func at(_ base: CGPoint, _ forward: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: base.x + along.x * forward + across.x * side, y: base.y + along.y * forward + across.y * side)
        }
        let control = max(0, (8 * neckHalfWidth(distance: distance) - anchorRadius - blobRadius) / 6)
        var neck = Path()
        neck.move(to: at(anchor, 0, anchorRadius))
        neck.addCurve(to: at(blob, 0, blobRadius), control1: at(anchor, distance * 0.35, control), control2: at(anchor, distance * 0.65, control))
        neck.addLine(to: at(blob, 0, -blobRadius))
        neck.addCurve(to: at(anchor, 0, -anchorRadius), control1: at(anchor, distance * 0.65, -control), control2: at(anchor, distance * 0.35, -control))
        neck.closeSubpath()
        let anchorCircle = Path(ellipseIn: CGRect(x: anchor.x - anchorRadius, y: anchor.y - anchorRadius,
                                                  width: 2 * anchorRadius, height: 2 * anchorRadius))
        return blobCircle.union(neck).union(anchorCircle)
    }

    package static func point(anchor: CGPoint, blob: CGPoint) -> DarvisCharacterPoint {
        let distance = hypot(blob.x - anchor.x, blob.y - anchor.y)
        return DarvisCharacterPoint(angle: atan2(anchor.y - blob.y, anchor.x - blob.x), amount: Double(min(1, distance / maxStretch)))
    }

    package static func releaseSpring(reduceMotion: Bool) -> (response: Double, dampingFraction: Double)? {
        reduceMotion ? nil : (0.45, 0.55)
    }

    package static func releaseAnimation(reduceMotion: Bool) -> Animation? {
        releaseSpring(reduceMotion: reduceMotion).map { .spring(response: $0.response, dampingFraction: $0.dampingFraction) }
    }

    package static func settleSeconds(reduceMotion: Bool) -> Double { reduceMotion ? 0 : 0.7 }
}

package struct NotchGooShape: Shape {
    var anchor: CGPoint
    var offset: CGSize

    package init(anchor: CGPoint, blob: CGPoint) {
        self.anchor = anchor
        offset = CGSize(width: blob.x - anchor.x, height: blob.y - anchor.y)
    }

    package var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(offset.width, offset.height) }
        set { offset = CGSize(width: newValue.first, height: newValue.second) }
    }

    package func path(in rect: CGRect) -> Path {
        NotchGoo.path(anchor: anchor, blob: CGPoint(x: anchor.x + offset.width, y: anchor.y + offset.height))
    }
}

package struct NotchGooView: View {
    let anchor: CGPoint
    let blob: CGPoint
    let color: DarvisRGB
    let reduceMotion: Bool
    var still = false

    package init(anchor: CGPoint, blob: CGPoint, color: DarvisRGB, reduceMotion: Bool, still: Bool = false) {
        self.anchor = anchor; self.blob = blob; self.color = color; self.reduceMotion = reduceMotion; self.still = still
    }

    package var body: some View {
        ZStack(alignment: .topLeading) {
            NotchGooShape(anchor: anchor, blob: blob)
                .fill(Color(red: color.red, green: color.green, blue: color.blue))
            face.position(blob)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var face: some View {
        let point = reduceMotion ? nil : NotchGoo.point(anchor: anchor, blob: blob)
        let diameter = 2 * NotchGoo.blobRadius
        if still {
            DarvisCharacterFace(pose: DarvisCharacterMotion.frame(from: .resting(.idle), to: .idle, elapsed: 2, time: 2),
                                time: 2, color: color, twinkle: false, point: point)
                .frame(width: diameter * DarvisCharacterFace.padding, height: diameter * DarvisCharacterFace.padding)
        } else {
            DarvisCharacter(state: .idle, diameter: diameter, color: color, animates: !reduceMotion, point: point)
        }
    }
}
