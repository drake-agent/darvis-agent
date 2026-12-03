import SwiftUI
import DarvisCore

package struct DarvisApprovalAlert: View {
    @Bindable var model: DarvisViewModel
    let onOpen: () -> Void

    package init(model: DarvisViewModel, onOpen: @escaping () -> Void) {
        self.model = model; self.onOpen = onOpen
    }

    package static func pendingTask(in model: DarvisViewModel) -> TaskRecord? {
        model.lastTask(where: \.showsApproval)
    }

    package var body: some View {
        if let task = Self.pendingTask(in: model), let approval = task.pendingApproval {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Circle().fill(DarvisTheme.attention(for: .dark)).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(verbatim: task.title).font(.callout).foregroundStyle(.darvisSecondary).lineLimit(2)
                    Spacer()
                    Button("패널에서 보기", action: onOpen).buttonStyle(.darvisPress).font(.callout)
                }
                CodexApprovalForm(request: approval, conversation: task.kind == .conversation, agent: task.kind.codingAgent,
                                  isEnabled: model.reachesMac && !model.isListening,
                                  isSubmitting: model.decidingTaskID == task.id,
                                  onDecision: { model.decideApproval(task: task, decision: $0, wholeDraft: true) })
                    .id(approval.id)
            }
            .padding(DarvisTheme.horizontalPadding)
            .frame(width: 420, alignment: .leading)
            .background(DarvisTheme.notchCanvas, in: RoundedRectangle(cornerRadius: NotchCurve.lowerCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: NotchCurve.lowerCorner, style: .continuous)
                .strokeBorder(DarvisTheme.fieldEdge, lineWidth: 1))
            .tint(DarvisNotchStyle.accent)
            .environment(\.colorScheme, .dark)
            .environment(\.darvisNotch, true)
        }
    }
}
