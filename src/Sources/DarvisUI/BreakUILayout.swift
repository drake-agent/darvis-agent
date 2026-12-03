import Foundation
import SwiftUI

package enum ApprovalCommandLayout {
    package static let columns = 48
    package static let fullLineBudget = 8

    package static let trailingPipeFixture: String = (1...9)
        .map { "echo step-\($0) | tee /tmp/darvis-approval-\($0).log" }
        .joined(separator: " && ")

    package static func display(_ command: String) -> String { command }

    package static func wrappedRows(_ command: String) -> Int {
        command.split(separator: "\n", omittingEmptySubsequences: false).reduce(into: 0) { total, line in
            total += max(1, (line.count + columns - 1) / columns)
        }
    }

    package static func scrolls(_ command: String) -> Bool { wrappedRows(command) > fullLineBudget }
}

package enum QuestionOptionsLayout {
    package static let visibleRows = 4
    package static let rowHeight: CGFloat = 72

    package static func scrolls(count: Int) -> Bool { count > visibleRows }

    package static func bandHeight(count: Int) -> CGFloat {
        CGFloat(min(max(count, 1), visibleRows)) * rowHeight
    }
}

package enum MissionTableLayout {
    package static let minimumColumnWidth: CGFloat = 84
    package static let siteWidth: CGFloat = 84
    package static let horizontalPadding: CGFloat = 24
    package static let cellGap: CGFloat = 8
    package static let rowInsets: CGFloat = 24

    package static func isWide(containerWidth: CGFloat, columns: Int) -> Bool {
        containerWidth > 1 && columns > 0
            && containerWidth >= CGFloat(columns) * minimumColumnWidth + siteWidth + CGFloat(columns) * cellGap + rowInsets
    }

    package static func stickyWidth(_ width: CGFloat) -> CGFloat { min(140, max(96, width * 0.38)) }

    package static func scrolledWidth(_ width: CGFloat) -> CGFloat {
        max(0, width - stickyWidth(width) - horizontalPadding)
    }

    package static func acceptsWidth(_ new: CGFloat, current: CGFloat) -> Bool {
        floor(new) > 1 && abs(new - current) >= 1
    }

    package static func acceptsHeight(_ new: CGFloat, current: CGFloat) -> Bool { abs(new - current) >= 1 }
}

package struct MissionOfferedWidth: Layout {
    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        if let offered = proposal.width, offered.isFinite, offered > 1 {
            let height = child.sizeThatFits(ProposedViewSize(width: offered, height: proposal.height)).height
            return CGSize(width: offered, height: height)
        }
        return child.sizeThatFits(proposal)
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}
