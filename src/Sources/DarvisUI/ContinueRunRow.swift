import SwiftUI
import DarvisCore

struct ContinueRunRow: View {
    var model: DarvisViewModel
    var task: TaskRecord
    var allowsInteraction: Bool
    @State private var answer = ""

    private var asksAnswer: Bool { ContinueRun.restartQuestion(in: task.progress) != nil }
    private var isContinuing: Bool { model.continuingTaskID == task.id }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if asksAnswer {
                TextField("답", text: $answer, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!allowsInteraction || isContinuing)
                    .onSubmit(send)
                    .accessibilityLabel("재시작 전 질문의 답")
            }
            Button(action: send) {
                HStack(spacing: DarvisSpace.compact.value) {
                    if isContinuing { ProgressView().controlSize(.small) }
                    Text(isContinuing ? "보내는 중…" : asksAnswer && !trimmed.isEmpty ? "답하고 이어 하기" : "이어 하기")
                        .font(.callout.weight(.medium))
                }.frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.darvisGlass(Capsule()))
            .disabled(!allowsInteraction || model.continuingTaskID != nil)
            .accessibilityHint(task.kind == .codex && task.status == .unknown
                ? "저장된 기록 확인 뒤 같은 세션에서 이어 하기" : "같은 세션에서 이어 하기 · 허용은 다시 물음")
        }
    }

    private var trimmed: String { answer.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        guard allowsInteraction, model.continuingTaskID == nil else { return }
        model.continueRun(task: task, answer: trimmed)
    }
}
