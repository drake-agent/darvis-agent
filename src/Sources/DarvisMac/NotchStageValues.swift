import SwiftUI
import DarvisUI

enum NotchStage {
    enum ResizeCause {
        case expansion(expanded: Bool)
        case peek
        case breath(breathing: Bool)
    }

    static func topSpacerHeight(minimal: Bool, topClearance: CGFloat, minimalTopClearance: CGFloat) -> CGFloat {
        minimal ? minimalTopClearance : topClearance
    }

    static func headerHeight(minimal: Bool, shellHeight: CGFloat, minimalTopClearance: CGFloat, open: CGFloat = 56) -> CGFloat {
        minimal ? shellHeight - minimalTopClearance : open
    }

    static func headerOpacity(minimal: Bool) -> Double {
        minimal ? 0 : 1
    }

    static func headerAnimation(expanded: Bool, reduced: Bool) -> Animation {
        if reduced { return DarvisNotchMotion.reducedFade }
        return expanded ? DarvisNotchMotion.unfold : DarvisNotchMotion.peek
    }

    static func pageSize(expandedWidth: CGFloat, expandedHeight: CGFloat, headerBottom: CGFloat) -> CGSize {
        CGSize(width: expandedWidth - 64, height: max(0, expandedHeight - headerBottom - 24))
    }

    static func pageOpacity(expanded: Bool) -> Double {
        expanded ? 1 : 0
    }

    static func pageOffset(expanded: Bool, reduced: Bool) -> CGFloat {
        (expanded || reduced) ? 0 : -10
    }

    static func pageAnimation(expanded: Bool, reduced: Bool) -> Animation? {
        if reduced { return DarvisNotchMotion.reducedFade }
        return expanded ? DarvisNotchMotion.stagger(1, reduceMotion: false) : DarvisNotchMotion.contentsOut
    }

    static func pageSwapAnimation(reduced: Bool) -> Animation {
        reduced ? DarvisNotchMotion.reducedFade : DarvisNotchMotion.swapTiming
    }

    static func shellResizeAnimation(_ cause: ResizeCause, reduced: Bool) -> Animation? {
        guard !reduced else { return nil }
        switch cause {
        case .expansion(let expanded):
            return expanded ? DarvisNotchMotion.unfold : DarvisNotchMotion.collapse
        case .peek:
            return DarvisNotchMotion.peek
        case .breath(let breathing):
            return breathing ? DarvisNotchMotion.breatheIn : DarvisNotchMotion.unfold
        }
    }
}
