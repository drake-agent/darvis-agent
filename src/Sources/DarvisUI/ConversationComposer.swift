import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension ComposerBar {
    fileprivate var sendHint: LocalizedStringKey { model.isDemo ? "미리보기에서는 실행하지 않습니다" : "연결된 Mac에 지시를 보냅니다" }
}

struct ComposerBar: View {
    @FocusState private var inputFocused: Bool
    @State private var draftSelection: TextSelection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.darvisNotch) private var notch
    @Environment(\.darvisLongComposer) private var longComposer
    @Bindable var model: DarvisViewModel
    var canSend: Bool
    var canListen: Bool
    var shownTaskID: UUID? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var controlColor: Color { .primary }
    #if os(iOS)
    @AppStorage(PhonePrefs.workDetailsKey) private var phoneWorkDetails = false
    #endif

    private var showsTargetLine: Bool {
        #if os(iOS)
        showsTarget && phoneWorkDetails
        #else
        showsTarget
        #endif
    }

    private var showsTarget: Bool {
        model.followUpTaskID != nil || model.continuesRecentConversation || !model.followUpTaskChoices.isEmpty
    }

    var body: some View {
        Group {
            if notch {
                let composerShape = RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                let borderColor: Color = model.composerMode == .work
                    ? DarvisTheme.work.opacity(DarvisOpacity.secondary.value)
                    : .white.opacity(DarvisOpacity.edge.value)
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    voiceFeedback
                    if let context = model.notchFollowUpLineTask(shownTaskID: shownTaskID) { followUpLine(context) }
                    HStack(alignment: .bottom, spacing: DarvisSpace.tight.value) {
                        draftField
                            .darvisPadding(.leading, .compact)
                            .frame(maxWidth: .infinity, minHeight: DarvisTarget.minimum, alignment: .leading)
                        if model.isBusy { busyIndicator }
                        notchSendButton
                            .buttonStyle(.darvisPress)
                            .foregroundStyle(canSend ? DarvisTheme.notchCanvas : Color.primary)
                            .disabled(!canSend)
                    }
                    #if os(macOS)
                    Rectangle()
                        .fill(.white.opacity(DarvisOpacity.wash.value))
                        .frame(height: 1) // design-ok:
                        .darvisPadding(.horizontal, .tight)
                    HStack(spacing: DarvisSpace.compact.value) {
                        if model.composerMode == .work {
                            workTarget
                        } else if model.showsConversationEnginePicker {
                            ConversationEngineChip(model: model)
                        }
                        Spacer(minLength: 0)
                        ComposerModeSwitch(model: model)
                    }
                    .darvisPadding(.horizontal, .tight)
                    .darvisPadding(.top, .hairline)
                    #else
                    if model.showsConversationEnginePicker { ConversationEngineChip(model: model).darvisPadding(.horizontal, .tight) }
                    #endif
                }
                .darvisPadding(.horizontal, .compact)
                .darvisPadding(.vertical, .compact)
                .background(DarvisTheme.notchSurface, in: composerShape)
                .overlay(composerShape.strokeBorder(borderColor, lineWidth: 1).allowsHitTesting(false))
                .composerEffects(listening: listeningGlow, working: model.isBusy && beamShowsWork, cornerRadius: DarvisRadius.card.value)
            } else {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    if showsTargetLine { CodexTaskTargetControl(model: model) }
                    #if os(iOS)
                    if model.showsConversationEnginePicker || !model.isDemo {
                        HStack(spacing: DarvisSpace.compact.value) {
                            if model.showsConversationEnginePicker && model.composerMode == .chat {
                                ConversationEngineChip(model: model)
                            }
                            Spacer(minLength: 0)
                            ComposerModeSwitch(model: model)
                        }
                    }
                    #else
                    if model.showsConversationEnginePicker { ConversationEngineChip(model: model) }
                    #endif
                    voiceFeedback
                    HStack(alignment: .center, spacing: DarvisSpace.compact.value) {
                        #if os(iOS)
                        Group {
                            if inputFocused { keyboardDown.transition(phoneSwap) } else { microphone.transition(phoneSwap) }
                        }
                        #else
                        microphone
                        #endif
                        draftField
                        if model.isBusy { busyIndicator }
                        #if os(iOS)
                        phoneSendButton
                        #else
                        sendButton
                            .darvisPrimaryAction(shape: .circle).controlSize(.large)
                            .disabled(!canSend)
                        #endif
                    }
                    .darvisPadding(.compact)
                    .darvisGlass(in: RoundedRectangle(cornerRadius: Self.composerRadius, style: .continuous))
                    #if os(iOS)
                    .overlay {
                        let workEdge = model.composerMode == .work
                        RoundedRectangle(cornerRadius: Self.composerRadius, style: .continuous)
                            .strokeBorder(workEdge ? DarvisTheme.work.opacity(DarvisOpacity.secondary.value) : Color.primary.opacity(inputFocused ? 0.22 : 0), lineWidth: 1) // design-ok:
                            .allowsHitTesting(false)
                    }
                    .animation(PhoneMotion.release, value: inputFocused)
                    #endif
                    .composerEffects(listening: listeningGlow, working: model.isBusy && beamShowsWork, cornerRadius: Self.composerRadius)
                }
            }
        }
        .onChange(of: model.showTaskPicker) { wasOpen, isOpen in
            if wasOpen && !isOpen { inputFocused = true }
        }
        .onChange(of: model.showCodexPrompt) { wasOpen, isOpen in
            if wasOpen && !isOpen { inputFocused = true }
        }
        .onChange(of: model.composerSelectAllRequestID) { _, _ in
            inputFocused = true
            Task { @MainActor in
                draftSelection = TextSelection(range: model.draft.startIndex..<model.draft.endIndex)
            }
        }
        .onChange(of: model.composerFocusRequestID) { _, _ in
            _ = model.consumeComposerFocus()
            inputFocused = true
        }
        .onAppear {
            if model.consumeComposerFocus() { inputFocused = true }
        }
        .onChange(of: model.draft) { old, new in
            if old.isEmpty && !new.isEmpty && !model.isListening && !model.isBusy && !model.isFinishingSpeech { inputFocused = true }
        }
    }

    @ViewBuilder private var voiceFeedback: some View {
        if (model.isListening || model.isBusy) && model.answerSpeechTarget == nil {
            Text(model.voiceStatus)
                .font(.caption)
                .foregroundStyle(model.isListening ? Color.primary : Color.secondary)
                .padding(.horizontal, notch ? DarvisSpace.tight.value : DarvisSpace.regular.value)
                .accessibilityAddTraits(.updatesFrequently)
        }
        if model.isListening && model.answerSpeechTarget == nil && !model.speechText.isEmpty {
            Text(verbatim: model.speechText)
                .font(.caption).foregroundStyle(.darvisSecondary).lineLimit(3)
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityHidden(model.isDictating)
        }
    }

    @ViewBuilder private var draftField: some View {
        if longComposer { longDraftField } else { lineDraftField }
    }

    private var longDraftField: some View {
        Text(verbatim: model.draft + "\n").font(.body)
            .frame(maxWidth: .infinity, minHeight: DarvisTarget.minimum, alignment: .topLeading)
            .opacity(0).accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                if model.draft.isEmpty {
                    Text(verbatim: composerPlaceholder).font(.body)
                        .foregroundStyle(DarvisNotchStyle.secondaryText)
                        .darvisPadding(.leading, .tight)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay {
                TextEditor(text: $model.draft)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($inputFocused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) || press.modifiers.contains(.option) || Self.composing { return .ignored }
                        sendTapped()
                        return .handled
                    }
                    .accessibilityLabel("메시지")
                    .accessibilityHint("Return 보내기 · Shift Return 줄바꿈")
                    .accessibilityValue(model.draft)
            }
            .frame(maxHeight: DarvisTarget.minimum * 6)
            .fixedSize(horizontal: false, vertical: true)
            .darvisPadding(.vertical, .tight)
    }

    private var lineDraftField: some View {
        TextField("", text: $model.draft, selection: $draftSelection, axis: .vertical)
            .modifier(DraftPlaceholder(text: model.draft.isEmpty ? composerPlaceholder : nil))
            .focused($inputFocused)
            .textFieldStyle(.plain).font(.body)
            .lineLimit(1...(notch ? 5 : 6))
            .submitLabel(.send)
            .onSubmit { sendTapped() }
            #if os(iOS)
            .textInputAutocapitalization(.sentences)
            #endif
            .accessibilityLabel("메시지")
            .accessibilityHint("보낼 지시 내용")
            .accessibilityValue(model.draft)
    }

    private func followUpLine(_ task: TaskRecord) -> some View {
        let reason = model.followUpTaskID.flatMap { model.followUpUnavailableReason($0) }
        return HStack(spacing: DarvisSpace.compact.value) {
            Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.darvisSecondary)
            VStack(alignment: .leading, spacing: 1) {  // design-ok:
                Text(verbatim: "이어서 · \(task.title)").font(.caption).lineLimit(1)
                if let note = reason {
                    Text(verbatim: note).font(.caption2).foregroundStyle(.darvisSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Button { _ = model.startNewConversation() } label: {
                Image(systemName: "xmark").font(.caption2.weight(.semibold))
                    .frame(width: Self.clearTarget, height: Self.clearTarget).contentShape(Rectangle())
            }.buttonStyle(.darvisPress).foregroundStyle(.darvisSecondary)
                .disabled(!model.canChangeFollowUpTarget)
                .accessibilityLabel("이어가기 해제 · 새 대화로 보내기")
        }
        .darvisPadding(.horizontal, .tight)
        .accessibilityElement(children: .contain)
    }

    private var microphone: some View {
        HoldToTalkButton(model: model) {
            Image(systemName: model.isListening && model.answerSpeechTarget == nil ? "waveform" : "mic")
                .font(.body.weight(.semibold))
                .foregroundStyle(model.isListening && model.answerSpeechTarget == nil ? DarvisTheme.accent(for: colorScheme) : controlColor)
                .symbolEffect(.variableColor.iterative, isActive: model.isListening && model.answerSpeechTarget == nil)
                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
        }
        .help("누른 채 말하기")
        .disabled(!canListen)
        .accessibilityAddTraits(model.isListening && model.answerSpeechTarget == nil ? .isSelected : [])
    }

    #if os(iOS)
    private var keyboardDown: some View {
        Button { inputFocused = false } label: {
            Image(systemName: "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(controlColor)
                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.darvisPress)
        .accessibilityLabel("키보드 내리기")
    }
    #endif

    #if os(iOS)
    private var phoneSwap: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.7).combined(with: .opacity)
    }
    #endif

    private var listeningGlow: Bool { model.isListening && model.answerSpeechTarget == nil }

    private static let composerRadius: CGFloat = 24

    #if os(iOS)
    private static let clearTarget: CGFloat = 44
    #else
    private static let clearTarget: CGFloat = 28
    #endif

    private var notchSendButton: some View {
        Button(action: sendTapped) {
            Image(systemName: "arrow.up").font(.body.weight(.bold))
                .frame(width: DarvisSpace.page.value, height: DarvisSpace.page.value)
                .background(canSend ? DarvisTheme.accent(for: colorScheme) : Color.clear, in: Circle())
                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
            .contentShape(Circle())
        }
        .accessibilityLabel("보내기")
        .accessibilityHint(sendHint)
        #if os(macOS)
        .keyboardShortcut(.return, modifiers: [.command])
        #endif
    }

    private var beamShowsWork: Bool { !reduceMotion }

    @ViewBuilder private var busyIndicator: some View {
        if beamShowsWork {
            Color.clear.frame(width: 1, height: DarvisTarget.minimum).accessibilityElement().accessibilityLabel("처리 중") // design-ok:
        } else {
            ProgressView().controlSize(.small).frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum).accessibilityLabel("처리 중")
        }
    }

    private var sendButton: some View {
        Button(action: sendTapped) {
            Image(systemName: "arrow.up")
                .font(.body.weight(.bold))
                .frame(width: notch ? DarvisTarget.minimum : DarvisSpace.section.value, height: notch ? DarvisTarget.minimum : DarvisSpace.section.value)
                .contentShape(Circle())
        }
        .accessibilityLabel("보내기")
        .accessibilityHint(sendHint)
        #if os(macOS)
        .keyboardShortcut(.return, modifiers: [.command])
        #endif
    }

    #if os(iOS)
    private var phoneSendButton: some View {
        let ready = canSend
        let fill = ready ? DarvisTheme.phoneSwitch(for: colorScheme) : Color.primary.opacity(DarvisOpacity.edge.value)
        let arrow = ready ? DarvisTheme.onAccent(for: colorScheme) : Color.secondary
        return Button(action: sendTapped) {
            Image(systemName: "arrow.up")
                .font(.callout.weight(.semibold))
                .foregroundStyle(arrow)
                .frame(width: 36, height: 36) // design-ok:
                .background(Circle().fill(fill))
                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                .contentShape(Circle())
        }
        .buttonStyle(.darvisPress)
        .disabled(!ready)
        .animation(.easeOut(duration: 0.15), value: ready)
        .accessibilityLabel("보내기")
        .accessibilityHint(sendHint)
    }
    #endif

    private var composerPlaceholder: String {
        if model.isListening && model.answerSpeechTarget == nil {
            return model.speechText.isEmpty ? "듣는 중…" : model.speechText
        }
        if let task = model.selectedFollowUpTask {
            if task.kind == .research { return "질문 또는 ‘\((task.research?.candidates.count ?? 0) > 1 ? 2 : 1)번 열어 줘’" }
            return task.kind == .conversation ? "이 대화에 이어서 말하기" : "선택한 작업에 이어서 지시"
        }
        if model.composerMode == .work {
            let words = "\(model.workAgentTitle) 작업 지시"
            return longComposer ? "\(words) · ⇧↩ 줄바꿈" : words
        }
        if model.taskFlags.contains(where: { $0.contains(.hasInput) }) { return "새로 쓰기" }
        if longComposer { return "길게 쓰기 · ⇧↩ 줄바꿈" }
        return "말하기 또는 입력"
    }

    #if os(macOS)
    private var workTarget: some View {
        let folder = model.projectPath.isEmpty ? "작업 폴더 필요" : URL(fileURLWithPath: model.projectPath).lastPathComponent
        return Label {
            Text(verbatim: "\(model.workAgentTitle) · \(folder)").font(.captionFloor.weight(.medium)).lineLimit(1)
        } icon: {
            Image(systemName: "hammer").font(.caption2.weight(.semibold))
        }
        .foregroundStyle(DarvisNotchStyle.secondaryText)
        .darvisPadding(.horizontal, .compact)
        .frame(minHeight: DarvisSpace.section.value + DarvisSpace.tight.value)
        .background(Capsule().fill(Color.white.opacity(DarvisOpacity.edge.value)))
        .help(model.projectPath)
        .accessibilityLabel("work 대상: \(model.workAgentTitle), 폴더 \(folder)")
    }
    #endif

    private static var composing: Bool {
        #if os(macOS)
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
        #else
        false
        #endif
    }

    private func sendTapped() {
        guard canSend else { return }
        model.send()
    }
}
