import SwiftUI
import DarvisCore

package struct WorkReceiptView: View {
    let task: TaskRecord
    let receipt: WorkReceipt
    @State private var filesOpen: Bool
    @State private var stepsOpen: Bool
    @Environment(\.colorScheme) private var colorScheme

    package init(task: TaskRecord, receipt: WorkReceipt, filesOpen: Bool = false, stepsOpen: Bool = false) {
        self.task = task; self.receipt = receipt
        _filesOpen = State(initialValue: filesOpen); _stepsOpen = State(initialValue: stepsOpen)
    }

    package static func shows(_ task: TaskRecord) -> Bool {
        WorkReceipt.qualifies(task) && task.status.isTerminal && task.workReceipt != nil
    }

    package static func outcomeLine(_ task: TaskRecord) -> String {
        [WorkReceipt.outcome(task).word, CrossReview.shownLine(task)].compactMap { $0 }.joined(separator: " · ")
    }

    package struct FileRow: Equatable {
        package let path: String
        package let preRun: Bool
        package init(path: String, preRun: Bool) { self.path = path; self.preRun = preRun }
    }

    package static func fileRows(_ receipt: WorkReceipt) -> [FileRow] {
        (receipt.paths ?? []).map { FileRow(path: $0, preRun: false) } + (receipt.preRun ?? []).map { FileRow(path: $0, preRun: true) }
    }

    package var body: some View {
        let steps = task.stepLog ?? []
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: outcomeSymbol).foregroundStyle(outcomeColor)
                Text(verbatim: Self.outcomeLine(task)).font(.callout.weight(.medium))
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            DisclosureGroup(isExpanded: $filesOpen) {
                files.darvisPadding(.leading, .compact)
            } label: {
                HStack(spacing: DarvisSpace.tight.value) {
                    Text(verbatim: "바뀐 파일 \(receipt.count)개 ·")
                    LineCounts(added: receipt.added, removed: receipt.removed)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(receipt.filesLine)
            }
            DisclosureGroup(isExpanded: $stepsOpen) {
                stepList(steps).darvisPadding(.leading, .compact)
            } label: {
                Text(verbatim: WorkReceipt.stepsLine(steps.count))
            }
        }
        .font(.caption)
        .tint(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var files: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            if let reason = receipt.reason {
                Text(verbatim: reason).foregroundStyle(.darvisSecondary)
            }
            ForEach(Self.fileRows(receipt), id: \.path) { row in
                HStack(spacing: DarvisSpace.compact.value) {
                    Text(verbatim: row.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(row.preRun ? AnyShapeStyle(.darvisSecondary) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if row.preRun { Text(verbatim: WorkReceipt.preRunMark).foregroundStyle(.darvisSecondary) }
                    Spacer(minLength: 0)
                }
            }
            if receipt.count > (receipt.paths?.count ?? 0), receipt.reason == nil {
                Text(verbatim: WorkReceipt.morePaths(receipt.count - (receipt.paths?.count ?? 0))).foregroundStyle(.darvisSecondary)
            }
        }
        .darvisPadding(.vertical, .tight)
    }

    @ViewBuilder private func stepList(_ steps: [AgentStep]) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            if steps.isEmpty { Text(verbatim: WorkReceipt.noSteps).foregroundStyle(.darvisSecondary) }
            ForEach(steps) { step in
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: step.state == .failed ? "xmark.circle" : Self.symbol(step.kind))
                        .foregroundStyle(step.state == .failed ? DarvisTheme.error(for: colorScheme) : DarvisTheme.accent(for: colorScheme))
                        .frame(width: 14)
                    Text(verbatim: step.detail.isEmpty ? step.tool : step.detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.darvisSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if let added = step.added, added + (step.removed ?? 0) > 0 { LineCounts(added: added, removed: step.removed ?? 0) }
                }
            }
        }
        .darvisPadding(.vertical, .tight)
    }

    package static func symbol(_ kind: AgentStep.Kind) -> String {
        switch kind {
        case .read: return "doc.text"
        case .search: return "magnifyingglass"
        case .edit: return "pencil"
        case .write: return "doc.badge.plus"
        case .run: return "terminal"
        case .web: return "globe"
        case .other: return "gearshape"
        }
    }

    private var outcomeSymbol: String {
        switch WorkReceipt.outcome(task) {
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .unreported: return "questionmark.circle"
        }
    }

    private var outcomeColor: Color {
        switch WorkReceipt.outcome(task) {
        case .succeeded: return DarvisTheme.success(for: colorScheme)
        case .failed: return DarvisTheme.error(for: colorScheme)
        case .unreported: return DarvisTheme.attention(for: colorScheme)
        }
    }
}
