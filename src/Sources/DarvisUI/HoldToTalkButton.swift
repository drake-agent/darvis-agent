import SwiftUI

struct HoldToTalkButton<Label: View>: View {
    var model: DarvisViewModel
    var answerTarget: QuestionSpeechTarget? = nil
    var onAnswerText: ((String) -> Void)? = nil
    var onPress: (() -> Void)? = nil
    var tapToToggle = false
    @ViewBuilder var label: () -> Label

    var body: some View {
        if tapToToggle {
            Button(action: { onPress?(); toggle() }, label: label)
                .buttonStyle(.darvisPress)
                .accessibilityLabel("말하기")
                .accessibilityValue(model.voiceStatus)
                .accessibilityAction(named: Text("말하기 취소")) { cancel() }
                .accessibilityHint("한 번 누르면 듣기, 다시 누르면 보내기")
        } else {
            Button(action: toggle, label: label)
                .buttonStyle(HoldToTalkStyle(begin: begin, end: end, cancel: cancel, onPress: onPress))
                .accessibilityLabel(answerTarget == nil ? "누른 채 말하기" : "누른 채 말로 답하기")
                .accessibilityValue(model.voiceStatus)
                .accessibilityAction(named: Text(model.isListening ? "말하기 마치기" : "말하기 시작")) { toggle() }
                .accessibilityAction(named: Text("말하기 취소")) { cancel() }
                .accessibilityHint(answerTarget == nil
                    ? "놓으면 요청을 전달합니다. VoiceOver에서는 두 번 탭해 시작하고 다시 두 번 탭해 마칩니다."
                    : "놓으면 답변을 글로 남깁니다. 확인 후 답변 보내기를 눌러 주세요. VoiceOver에서는 두 번 탭해 시작하고 다시 두 번 탭해 마칩니다.")
        }
    }

    private func begin() {
        if let answerTarget, let onAnswerText { model.beginAnswerPushToTalk(answerTarget, onText: onAnswerText) }
        else if answerTarget == nil { model.beginPushToTalk() }
    }
    private func end() {
        if let answerTarget { model.endAnswerPushToTalk(answerTarget) }
        else { model.endPushToTalk() }
    }
    private func cancel() {
        if let answerTarget { model.stopAnswerSpeech(answerTarget) }
        else if model.answerSpeechTarget == nil { model.stopListening() }
    }
    private func toggle() {
        guard model.answerSpeechTarget == answerTarget else { begin(); return }
        if model.isListening { end() }
        else if model.isPreparingSpeech { cancel() }
        else { begin() }
    }
}

private struct HoldToTalkStyle: PrimitiveButtonStyle {
    var begin: () -> Void
    var end: () -> Void
    var cancel: () -> Void
    var onPress: (() -> Void)?
    @GestureState private var pressed = false
    @State private var holding = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let down = pressed || holding
        configuration.label
            .scaleEffect(down && !(systemReduceMotion || forcedReduceMotion) ? 0.94 : 1)
            .opacity(down ? 0.85 : 1)
            #if os(iOS)
            .animation(down ? .easeOut(duration: 0.08) : PhoneMotion.release, value: down)
            #else
            .animation(.easeOut(duration: 0.1), value: down)
            #endif
            .contentShape(Rectangle())
            .focusable()
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressed) { _, state, _ in state = true }
                    .onChanged { _ in
                        guard !holding else { return }
                        holding = true
                        onPress?()
                        begin()
                    }
                    .onEnded { _ in
                        holding = false
                        end()
                    }
            )
            .onChange(of: pressed) { _, value in
                if !value && holding { holding = false; cancel() }
            }
            .onKeyPress(.space, phases: [.down, .up]) { press in
                if press.phase == .down { begin() }
                else { end() }
                return .handled
            }
            .onKeyPress(.escape) { cancel(); return .handled }
            .accessibilityAction { configuration.trigger() }
            .onDisappear {
                guard holding || pressed else { return }
                holding = false
                cancel()
            }
    }
}
