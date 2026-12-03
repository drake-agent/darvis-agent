import SwiftUI
import DarvisCore

package struct TaskFollowSection: View {
    let summary: TaskPRFollowSummary
    var decide: (String, Bool) -> Void
    var allowsInteraction = true
    package init(summary: TaskPRFollowSummary, decide: @escaping (String, Bool) -> Void, allowsInteraction: Bool = true) {
        self.summary = summary; self.decide = decide; self.allowsInteraction = allowsInteraction
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "dot.radiowaves.left.and.right").imageScale(.small).foregroundStyle(.darvisSecondary)
                    .accessibilityHidden(true)
                Text(verbatim: summary.title).font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            ForEach(summary.rows.prefix(4)) { row in
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    HStack(spacing: DarvisSpace.tight.value) {
                        Text(row.time, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                            .font(.caption.monospacedDigit()).foregroundStyle(.darvisTertiary)
                        Text(verbatim: rowText(row)).font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(verbatim: row.state).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1)
                    }
                    if row.held && allowsInteraction {
                        DecisionButtons(small: true,
                                        secondary: [DecisionAction("거절") { decide(row.id, false) }],
                                        primary: DecisionAction("보내기") { decide(row.id, true) })
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func rowText(_ row: TaskPRFollowSummary.Row) -> String {
        guard summary.targets.count == 1 else { return row.text }
        let prefix = summary.targets[0].label + " · "
        return row.text.hasPrefix(prefix) ? String(row.text.dropFirst(prefix.count)) : row.text
    }
}
