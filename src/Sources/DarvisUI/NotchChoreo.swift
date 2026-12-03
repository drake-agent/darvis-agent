import SwiftUI

package enum NotchChoreo {
    package enum Stage: String, Equatable, Sendable {
        case rest
        case press
    }

    package static let sinkRatio: CGFloat = 0.25
    package static let pressGrow: CGFloat = 0.04
    package static let blurRadius: CGFloat = 8
    package static let blurredOpacity: Double = 0.15
    package static let blurEdge: CGFloat = 0.15

    package struct Look: Equatable, Sendable {
        package let blur: CGFloat
        package let opacity: Double
        package static let sharp = Look(blur: 0, opacity: 1)
    }

    package static func blurAmount(_ progress: CGFloat) -> CGFloat {
        guard progress.isFinite, progress > 0, progress < 1 else { return 0 }
        return min(1, sin(.pi * progress) / sin(.pi * blurEdge))
    }

    package static func look(_ progress: CGFloat) -> Look {
        let amount = blurAmount(progress)
        return Look(blur: blurRadius * amount, opacity: 1 - (1 - blurredOpacity) * Double(amount))
    }

    package static func pageOpacity(_ progress: CGFloat) -> Double {
        guard !progress.isNaN else { return 0 }
        return Double(min(max(progress, 0), 1)) * look(progress).opacity
    }

    package static func size(folded: CGSize, open: CGSize, progress: CGFloat) -> CGSize {
        let p = progress.isFinite ? max(progress, 0) : 0
        return CGSize(width: folded.width + (open.width - folded.width) * p, height: folded.height + (open.height - folded.height) * p)
    }

    package static func pressed(_ size: CGSize) -> CGSize {
        CGSize(width: (size.width * (1 + pressGrow)).rounded(), height: (size.height * (1 + sinkRatio)).rounded())
    }

    package static func pressAnimation(pressed: Bool) -> Animation {
        pressed ? .easeOut(duration: 0.09) : .spring(duration: 0.2, bounce: 0.1)
    }
}
