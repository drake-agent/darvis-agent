import SwiftUI
import DarvisCore

struct AutoContinueRow: View {
    var model: DarvisViewModel
    var task: TaskRecord
    var allowsInteraction: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var cancelling: Bool { model.cancellingAutoContinueID == task.id }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DarvisSpace.regular.value) { waitLine; Spacer(minLength: 0); cancelButton }
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) { waitLine; cancelButton }
        }
        .accessibilityElement(children: .contain)
    }

    private var waitLine: some View {
        Label {
            Text(verbatim: AutoContinue.line(task))
                .font(.callout.weight(.medium))
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .foregroundStyle(DarvisTheme.statusColor(.queued, for: colorScheme))
        .accessibilityLabel(AutoContinue.line(task) + " · 같은 세션")
    }

    private var cancelButton: some View {
        Button { model.cancelAutoContinue(task: task) } label: {
            HStack(spacing: DarvisSpace.compact.value) {
                if cancelling { ProgressView().controlSize(.small) }
                Text(AutoContinue.cancelTitle).font(.callout)
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.darvisPress)
        .disabled(!allowsInteraction || cancelling || !model.supportsAutoContinue)
        .accessibilityHint("저절로 이어 하지 않음 · 이어 하기는 남음")
    }
}

struct AutoContinueEndedLine: View {
    var task: TaskRecord

    var body: some View {
        if let failure = task.autoContinueFailure {
            Text(verbatim: AutoContinue.failureLine(failure)).font(.caption).foregroundStyle(.darvisSecondary)
        } else if task.autoContinueCancelled == true {
            Text(verbatim: AutoContinue.cancelledLine).font(.caption).foregroundStyle(.darvisSecondary)
        }
    }
}
