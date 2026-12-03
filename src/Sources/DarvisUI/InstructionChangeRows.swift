import SwiftUI
import DarvisCore

package struct InstructionChangeRows: View {
    let changes: [InstructionChange]
    @Environment(\.colorScheme) private var colorScheme
    package init(changes: [InstructionChange]) { self.changes = changes }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Label {
                Text(verbatim: "지시 파일 변경 \(changes.count)개").font(.caption.weight(.medium))
            } icon: {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            if changes.contains(where: { $0.overlapped == true }) {
                Label {
                    Text(verbatim: Self.overlapTitle).font(.caption)
                } icon: {
                    Image(systemName: "square.on.square").font(.caption)
                }
                .foregroundStyle(.darvisSecondary)
                .help(Self.overlapHint)
            }
            ForEach(changes) { InstructionChangeRow(change: $0) }
        }
        .darvisPadding(.compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DarvisTheme.attention(for: colorScheme).opacity(0.07), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
    }

    package static let overlapTitle = "다른 작업과 겹침"
    package static let overlapHint = "이 작업 시작과 끝 사이 변경 · 다른 작업의 변경 포함 가능"

    package static func kindTitle(_ kind: InstructionChange.Kind) -> String {
        switch kind {
        case .created: "새 파일"
        case .modified: "바뀜"
        case .deleted: "지워짐"
        }
    }

    package static func noteTitle(_ note: InstructionChange.Note) -> String {
        switch note {
        case .tooLarge: "크기 초과"
        case .notText: "내용 비교 불가"
        }
    }
}

private struct InstructionChangeRow: View {
    let change: InstructionChange
    @State private var open = true

    var body: some View {
        if let lines = change.lines, !lines.isEmpty {
            DisclosureGroup(isExpanded: $open) {
                InstructionDiffView(lines: lines, hidden: change.hiddenLines ?? 0)
                    .darvisPadding(.top, .tight)
            } label: { header }
            .tint(.secondary)
        } else {
            header
        }
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Image(systemName: symbol).font(.caption).foregroundStyle(.secondary).frame(width: 14)
            Text(verbatim: change.path)
                .font(.caption.monospaced().weight(.medium))
                .lineLimit(1).truncationMode(.middle)
            Text(verbatim: InstructionChangeRows.kindTitle(change.kind)).font(.caption).foregroundStyle(.darvisSecondary)
            if let note = change.note {
                Text(verbatim: InstructionChangeRows.noteTitle(note)).font(.caption).foregroundStyle(.darvisTertiary)
            } else if change.added + change.removed > 0 {
                LineCounts(added: change.added, removed: change.removed)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(change.path) \(InstructionChangeRows.kindTitle(change.kind))")
    }

    private var symbol: String {
        switch change.kind {
        case .created: "doc.badge.plus"
        case .modified: "pencil"
        case .deleted: "trash"
        }
    }
}

private struct InstructionDiffView: View {
    let lines: [InstructionChange.Line]
    let hidden: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: prefix(line.mark) + line.text)
                    .font(.caption)
                    .foregroundStyle(line.mark == .context || line.mark == .gap ? AnyShapeStyle(.darvisSecondary) : AnyShapeStyle(.primary))
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .darvisPadding(.horizontal, .tight).padding(.vertical, 1)  // design-ok:
                    .background(background(line.mark))
            }
            if hidden > 0 {
                Text(verbatim: "+\(hidden)줄 더").font(.caption).foregroundStyle(.darvisTertiary).darvisPadding(.horizontal, .tight).darvisPadding(.top, .hairline)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
        .textSelection(.enabled)
    }

    private func prefix(_ mark: InstructionChange.Line.Mark) -> String {
        switch mark {
        case .added: "+ "
        case .removed: "− "
        case .context: "  "
        case .gap: "⋯"
        }
    }

    private func background(_ mark: InstructionChange.Line.Mark) -> Color {
        switch mark {
        case .added: DarvisTheme.success(for: colorScheme).opacity(0.14)
        case .removed: DarvisTheme.error(for: colorScheme).opacity(0.12)
        case .context, .gap: .clear
        }
    }
}
