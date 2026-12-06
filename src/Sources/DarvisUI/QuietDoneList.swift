import SwiftUI
import DarvisCore

struct NotchQuietDoneRow: View {
    let quiet: [TaskRecord]
    let seen: Int
    let onOpen: (UUID) -> Void
    @State private var open = false

    static let height: CGFloat = 28
    static let rowHeight: CGFloat = 28
    static let visibleRows = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: {
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: "checkmark.circle")
                        .font(.caption)
                    Text(verbatim: Attention.quietRow(quiet.count))
                        .font(.caption.monospacedDigit())
                    if seen > 0 {
                        Text(verbatim: "· " + Attention.seenRow(seen))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(.white.opacity(0.6))
                .frame(height: Self.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value))
            .accessibilityLabel(Attention.quietRow(quiet.count) + (seen > 0 ? ", " + Attention.seenRow(seen) : ""))
            .accessibilityHint(open ? "목록 닫기" : "목록 열기")
            if open {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(quiet, id: \.id) { task in
                            Button { onOpen(task.id) } label: { row(task) }
                                .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value))
                        }
                    }
                }
                .frame(height: CGFloat(min(quiet.count, Self.visibleRows)) * Self.rowHeight)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, DarvisTheme.notchInset)
    }

    private func row(_ task: TaskRecord) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            if let agent = task.kind.codingAgent { AgentGlyph(agent: agent) }
            Text(verbatim: ShortTitle.text(task.title, limit: ResultCard.titleLimit))
                .font(.caption)
                .foregroundStyle(.white)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text(verbatim: task.kind.agentTitle)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
            if let judged = task.attention?.judgedAt {
                Text(judged, format: .dateTime.hour().minute())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
