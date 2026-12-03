import SwiftUI
import DarvisCore

package struct CodexQuestionForm: View {
    let model: DarvisViewModel
    let taskID: UUID
    let request: CodexInputRequest
    let isEnabled: Bool
    let isSubmitting: Bool
    let onAnswer: ([String: String]) -> Void
    @State private var stepper: QuestionStepper
    @State private var voiceNotes: [String: String] = [:]
    @State private var synced: QuestionFormDraft
    @State private var validationError: String?
    @Environment(\.colorScheme) private var colorScheme

    package init(model: DarvisViewModel, taskID: UUID, request: CodexInputRequest, isEnabled: Bool, isSubmitting: Bool,
                 onAnswer: @escaping ([String: String]) -> Void, stepper: QuestionStepper = .init()) {
        self.model = model; self.taskID = taskID; self.request = request
        self.isEnabled = isEnabled; self.isSubmitting = isSubmitting; self.onAnswer = onAnswer
        let kept = Self.openingDraft(model: model, taskID: taskID, inputID: request.id)
        _stepper = State(initialValue: kept?.stepper ?? stepper)
        _voiceNotes = State(initialValue: kept?.voiceNotes ?? [:])
        _synced = State(initialValue: kept ?? .init(stepper: stepper, voiceNotes: [:]))
    }

    #if os(iOS)
    package static let keepsDraft = true
    #else
    package static let keepsDraft = false
    #endif

    package static func openingDraft(model: DarvisViewModel, taskID: UUID, inputID: UUID, keeps: Bool = keepsDraft) -> QuestionFormDraft? {
        keeps ? model.questionDraft(taskID: taskID, inputID: inputID) : nil
    }

    @discardableResult
    package static func saveDraft(_ draft: QuestionFormDraft, since base: QuestionFormDraft, model: DarvisViewModel,
                                  taskID: UUID, inputID: UUID, keeps: Bool = keepsDraft) -> QuestionFormDraft? {
        guard keeps else { return nil }
        let merged = draft.merged(since: base, onto: model.questionDraft(taskID: taskID, inputID: inputID))
        model.keepQuestionDraft(merged, taskID: taskID, inputID: inputID)
        return merged
    }

    package static func refreshedDraft(_ draft: QuestionFormDraft, model: DarvisViewModel, taskID: UUID, inputID: UUID,
                                       keeps: Bool = keepsDraft) -> QuestionFormDraft? {
        guard keeps, let kept = model.questionDraft(taskID: taskID, inputID: inputID) else { return nil }
        return draft.refreshed(from: kept)
    }

    package static func draftBeforeSend(_ draft: QuestionFormDraft, since base: QuestionFormDraft, model: DarvisViewModel,
                                        taskID: UUID, inputID: UUID, keeps: Bool = keepsDraft) -> (draft: QuestionFormDraft, asShown: Bool) {
        guard let kept = saveDraft(draft, since: base, model: model, taskID: taskID, inputID: inputID, keeps: keeps) else { return (draft, true) }
        return (kept, kept.stepper.draft == draft.stepper.draft)
    }

    private func keepDraft() {
        let mine = QuestionFormDraft(stepper: stepper, voiceNotes: voiceNotes)
        guard let kept = Self.saveDraft(mine, since: synced, model: model, taskID: taskID, inputID: request.id) else { return }
        show(kept)
    }

    private func latestToSend() -> QuestionStepper? {
        let mine = QuestionFormDraft(stepper: stepper, voiceNotes: voiceNotes)
        let latest = Self.draftBeforeSend(mine, since: synced, model: model, taskID: taskID, inputID: request.id)
        if latest.draft != mine { show(latest.draft) }
        return latest.asShown ? latest.draft.stepper : nil
    }

    private func refreshDraft() {
        let mine = QuestionFormDraft(stepper: stepper, voiceNotes: voiceNotes)
        guard let kept = Self.refreshedDraft(mine, model: model, taskID: taskID, inputID: request.id) else { return }
        show(kept)
    }

    private func show(_ kept: QuestionFormDraft) {
        synced = kept
        if stepper != kept.stepper { stepper = kept.stepper }
        if voiceNotes != kept.voiceNotes { voiceNotes = kept.voiceNotes }
    }

    private var accent: Color { DarvisTheme.accent(for: colorScheme) }
    private var micOpen: Bool {
        guard let target = model.answerSpeechTarget else { return false }
        return target.taskID == taskID && target.inputID == request.id
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisTheme.sectionSpacing) {
            Divider().darvisPadding(.top, .tight)
            if QuestionStepper.isStepped(request) {
                if stepper.reviewing {
                    summarySection
                } else if request.questions.indices.contains(stepper.step) {
                    let question = request.questions[stepper.step]
                    questionSection(question, caption: stepCaption(question))
                    stepButtons(question)
                }
            } else {
                ForEach(request.questions) { question in
                    questionSection(question, caption: question.id == request.questions.first?.id ? optionalNote : nil)
                }
                validationLabel
                sendButton {
                    guard let latest = latestToSend() else { return }
                    do {
                        try request.validate(answers: latest.draft.answers)
                        validationError = nil
                        onAnswer(latest.draft.answers)
                    } catch { validationError = error.localizedDescription }
                }
            }
        }
        .onAppear { refreshDraft() }
        .onChange(of: stepper) { _, _ in keepDraft() }
        .onChange(of: voiceNotes) { _, _ in keepDraft() }
        .onChange(of: validationError) { _, error in
            if let error { DarvisAnnouncer.announce(error, priority: .high) }
        }
    }

    private func stepCaption(_ question: CodexInputQuestion) -> String {
        let position = "\(stepper.step + 1)/\(request.questions.count)"
        return [position, question.header.isEmpty ? nil : question.header, optionalNote].compactMap { $0 }.joined(separator: " · ")
    }

    private var optionalNote: String? { request.isBlocking ? nil : "답은 선택" }

    private func questionSection(_ question: CodexInputQuestion, caption: String?) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if let caption {
                Text(verbatim: caption).font(.caption).foregroundStyle(.darvisSecondary)
            }
            Text(verbatim: question.question)
                .font(DarvisTheme.decisionHeading).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            optionsSection(question)
            if question.allowsFreeText {
                answerField(question)
            } else {
                voiceAnswerControl(question)
            }
        }
    }

    private func stepButtons(_ question: CodexInputQuestion) -> some View {
        let last = stepper.step == request.questions.count - 1
        return HStack(spacing: DarvisSpace.regular.value) {
            if stepper.step > 0 {
                Button { stepper.back(); validationError = nil } label: {
                    Text("이전").font(.body.weight(.medium)).frame(minWidth: 96, minHeight: 48)
                        .background(DarvisTheme.fieldFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(DarvisTheme.fieldEdge, lineWidth: 0.5))
                        .contentShape(Capsule())
                }
                .buttonStyle(.darvisPress)
                .disabled(micOpen)
            }
            Button { stepper.next(request); validationError = nil } label: {
                Text(last ? "답변 확인" : "다음").font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 48).contentShape(Capsule())
            }
            .darvisPrimaryAction()
            .disabled(micOpen || !stepper.stepIsAnswered(question))
        }
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("답변 확인").font(DarvisTheme.decisionHeading).accessibilityAddTraits(.isHeader)
            ForEach(Array(request.questions.enumerated()), id: \.element.id) { index, question in
                HStack(alignment: .center, spacing: DarvisSpace.regular.value) {
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        Text(verbatim: question.header.isEmpty ? question.question : question.header)
                            .font(.caption).foregroundStyle(.darvisSecondary)
                        Text(verbatim: stepper.draft.answers[question.id] ?? "")
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    Button { stepper.edit(index); validationError = nil } label: {
                        Text("수정").font(.callout.weight(.medium)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.darvisPress).foregroundStyle(accent)
                    .disabled(micOpen)
                    .accessibilityLabel("\(question.header.isEmpty ? question.question : question.header) 수정")
                }
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                .darvisFieldSurface()
            }
            validationLabel
            sendButton {
                guard let latest = latestToSend() else { return }
                if let answers = latest.submission(request) {
                    validationError = nil
                    onAnswer(answers)
                } else {
                    do { try request.validate(answers: latest.draft.answers); validationError = nil }
                    catch { validationError = error.localizedDescription }
                }
            }
        }
    }

    @ViewBuilder private var validationLabel: some View {
        if let validationError {
            Label { Text(verbatim: validationError) } icon: { Image(systemName: "exclamationmark.circle") }
                .font(.caption).foregroundStyle(DarvisTheme.error(for: colorScheme))
                .symbolRenderingMode(.hierarchical)
        }
    }

    private func sendButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DarvisSpace.compact.value) {
                if isSubmitting { ProgressView().controlSize(.small) }
                Text(isSubmitting ? "답변 보내는 중" : "답변 보내기").font(.body.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Capsule())
        }
        .darvisPrimaryAction()
        .disabled(!isEnabled || isSubmitting)
    }

    private func answerField(_ question: CodexInputQuestion) -> some View {
        let target = QuestionSpeechTarget(taskID: taskID, inputID: request.id, questionID: question.id)
        let active = model.answerSpeechTarget == target
        let custom = question.options.isEmpty || stepper.draft.customQuestions.contains(question.id)
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            #if os(iOS)
            replyChips(question)
            #endif
            HStack(alignment: .center, spacing: DarvisSpace.compact.value) {
                TextField(question.options.isEmpty ? "답" : "다른 답 쓰기", text: Binding(
                    get: { custom ? (stepper.draft.answers[question.id] ?? "") : "" },
                    set: { text in
                        if text.isEmpty, !question.options.isEmpty {
                            stepper.draft.customQuestions.remove(question.id)
                            stepper.draft.answers[question.id] = nil
                        } else {
                            stepper.draft.customQuestions.insert(question.id)
                            stepper.draft.answers[question.id] = text
                        }
                        voiceNotes[question.id] = nil
                        validationError = nil
                    }), axis: .vertical)
                    .font(.body).textFieldStyle(.plain).lineLimit(1...6)
                    .accessibilityLabel("\(question.question) 직접 입력")
                    .disabled(!isEnabled)
                HoldToTalkButton(model: model, answerTarget: target, onAnswerText: { text in
                    guard let spoken = request.questions.first(where: { $0.id == target.questionID }) else { return }
                    voiceNotes[spoken.id] = stepper.draft.applySpeech(text, to: spoken)
                    validationError = nil
                }) {
                    Image(systemName: active && model.isListening ? "waveform" : "mic")
                        .font(.body.weight(.medium))
                        .foregroundStyle(active && model.isListening ? accent : Color.secondary)
                        .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                        .contentShape(Rectangle())
                }
                .disabled(!isEnabled && !active)
                .accessibilityLabel("누른 채 말로 답하기")
                .help("누른 채 말로 답하기")
            }
            .darvisPadding(.leading, .regular)
            .frame(minHeight: DarvisTarget.minimum)
            .darvisFieldSurface()
            if active {
                Text(model.voiceStatus).font(.caption).foregroundStyle(.darvisSecondary)
                    .accessibilityAddTraits(.updatesFrequently)
                if !model.speechText.isEmpty {
                    Text(verbatim: model.speechText).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("음성 답변 취소") { model.stopAnswerSpeech(target) }
                    .font(.callout).frame(minHeight: 44).buttonStyle(.darvisPress)
            } else if let note = voiceNotes[question.id] {
                Text(verbatim: note)
                    .font(.caption).foregroundStyle(.darvisSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    #if os(iOS)
    @ViewBuilder private func replyChips(_ question: CodexInputQuestion) -> some View {
        let replies = QuestionReplyChips.replies(for: question)
        if !replies.isEmpty {
            HStack(spacing: DarvisSpace.compact.value) {
                ForEach(replies, id: \.self) { reply in
                    Button {
                        stepper.draft.applyReply(reply, to: question)
                        voiceNotes[question.id] = nil
                        validationError = nil
                    } label: {
                        Text(verbatim: reply).font(.callout.weight(.medium)).lineLimit(1)
                            .darvisPadding(.horizontal, .regular)
                            .frame(minWidth: DarvisTarget.minimum, minHeight: DarvisTarget.minimum)
                            .background(DarvisTheme.fieldFill, in: Capsule())
                            .overlay(Capsule().strokeBorder(DarvisTheme.fieldEdge, lineWidth: 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.darvisPress)
                    .disabled(!isEnabled)
                    .accessibilityLabel("\(reply) 답 넣기")
                }
            }
        }
    }
    #endif

    private func voiceAnswerControl(_ question: CodexInputQuestion) -> some View {
        let target = QuestionSpeechTarget(taskID: taskID, inputID: request.id, questionID: question.id)
        let active = model.answerSpeechTarget == target
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HoldToTalkButton(model: model, answerTarget: target, onAnswerText: { text in
                guard let spoken = request.questions.first(where: { $0.id == target.questionID }) else { return }
                voiceNotes[spoken.id] = stepper.draft.applySpeech(text, to: spoken)
                validationError = nil
            }) {
                HStack(spacing: DarvisSpace.regular.value) {
                    Image(systemName: active && model.isListening ? "waveform" : "mic")
                        .font(.callout.weight(.medium)).frame(width: 28)
                    Text("누른 채 말로 답하기").font(.callout.weight(.medium))
                    Spacer(minLength: 0)
                }
                .darvisPadding(.horizontal, .regular).frame(minHeight: 48)
            }
            .darvisFieldSurface()
            .foregroundStyle(active && model.isListening ? accent : Color.primary)
            .disabled(!isEnabled && !active)
            if active {
                Text(model.voiceStatus).font(.caption).foregroundStyle(.darvisSecondary)
                    .accessibilityAddTraits(.updatesFrequently)
                if !model.speechText.isEmpty {
                    Text(verbatim: model.speechText).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("음성 답변 취소") { model.stopAnswerSpeech(target) }
                    .font(.callout).frame(minHeight: 44).buttonStyle(.darvisPress)
            } else if let note = voiceNotes[question.id] {
                Text(verbatim: note)
                    .font(.caption).foregroundStyle(.darvisSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func optionsSection(_ question: CodexInputQuestion) -> some View {
        let count = question.options.count
        if QuestionOptionsLayout.scrolls(count: count) {
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    ForEach(question.options, id: \.label) { option in
                        optionButton(option, question: question)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: QuestionOptionsLayout.bandHeight(count: count))
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        } else {
            ForEach(question.options, id: \.label) { option in
                optionButton(option, question: question)
            }
        }
    }

    private func optionButton(_ option: CodexInputOption, question: CodexInputQuestion) -> some View {
        let selected = stepper.draft.answers[question.id] == option.label && !stepper.draft.customQuestions.contains(question.id)
        return Button {
            stepper.draft.answers[question.id] = option.label
            stepper.draft.customQuestions.remove(question.id)
            voiceNotes[question.id] = nil
            validationError = nil
        } label: {
            HStack(spacing: DarvisSpace.regular.value) {
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    Text(verbatim: option.label).font(.body.weight(.medium)).foregroundStyle(.primary)
                    if !option.description.isEmpty {
                        Text(verbatim: option.description).font(.caption).foregroundStyle(.darvisSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? accent : Color.secondary)
                    .accessibilityHidden(true)
            }
            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .regular)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .darvisSelectionSurface(selected: selected)
            .contentShape(RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius))
        }
        .buttonStyle(.darvisPress)
        .disabled(!isEnabled)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
