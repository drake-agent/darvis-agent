import SwiftUI
import DarvisCore

struct CodexTaskTargetControl: View {
    @Bindable var model: DarvisViewModel
    var compact = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Button { model.showExternalAgentSessions = false; model.showTaskPicker.toggle() } label: {
                HStack(spacing: DarvisSpace.regular.value) {
                    Image(systemName: newRequestSelected ? "plus" : "arrow.turn.up.right")
                        .foregroundStyle(DarvisTheme.accent(for: colorScheme)).frame(width: 24)
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        Text(title).font(.callout.weight(.medium)).lineLimit(compact ? 1 : 2)
                        if let project = model.composerContextTask?.projectPath {
                            Text(verbatim: project).font(.callout).foregroundStyle(.darvisSecondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: model.showTaskPicker ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold)).frame(width: 24)
                }
                .padding(.horizontal, DarvisTheme.pairSpacing).darvisPadding(.vertical, .compact)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.darvisPress)
            .disabled(!model.canChangeFollowUpTarget && !model.isDemo)
            .accessibilityLabel("이어갈 대화·작업 선택. \(title)")
            .accessibilityValue((autoPicked ? "자동 · " : "") + (model.showTaskPicker ? "펼침" : "접힘"))
            .accessibilityHint(externalSession ? "파일 작업은 새 대화로" : "")
            .help(externalSession ? "파일 작업은 새 대화로" : "")

            if let id = model.followUpTaskID, let reason = model.followUpUnavailableReason(id) {
                Text(verbatim: reason).font(.caption).foregroundStyle(.darvisSecondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, DarvisTheme.pairSpacing)
            }
        }
        .popover(isPresented: $model.showTaskPicker, arrowEdge: .bottom) {
            DarvisHistoryPicker(model: model)
                .presentationCompactAdaptation(.sheet)
                .presentationDetents([.medium, .large])
        }
        .onChange(of: model.canChangeFollowUpTarget) { _, canChange in
            if !canChange && !model.isDemo && !model.isConnectingAgentSession { model.showTaskPicker = false }
        }
    }

    private var title: String {
        if model.continuesRecentConversation {
            if let task = model.composerContextTask, task.agentConversation == true {
                return "\(task.kind.agent.shortName) · 이어서 대화"
            }
            return model.composerContextTask?.title ?? "대화"
        }
        guard model.followUpTaskID != nil else { return "새 대화" }
        return model.composerContextTask?.title ?? "작업 없음 · 다른 대화 선택"
    }

    private var autoPicked: Bool {
        model.continuesRecentConversation && model.composerContextTask?.agentConversation != true
    }

    private var externalSession: Bool { model.composerContextTask?.externalAgentSession != nil }

    private var newRequestSelected: Bool { model.followUpTaskID == nil && !model.continuesRecentConversation }
}
