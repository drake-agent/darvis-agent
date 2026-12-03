import SwiftUI
import DarvisCore

public struct CodexPromptSheet: View {
    @FocusState private var editorFocused: Bool
    @Bindable var model: DarvisViewModel
    @State private var parts: (mine: String, reference: String)?
    @State private var includesReference = true
    @Environment(\.colorScheme) private var colorScheme
    public init(model: DarvisViewModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(model.promptJobTitle)에 보낼 내용").font(.title2.weight(.medium)).darvisPadding(.bottom, .compact)
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisTheme.sectionSpacing) {
                    target
                    if model.isPreparingCodexPrompt {
                        ProgressView("다듬는 중")
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else if let draft = model.codexDraft {
                        if let current = parts {
                            twoParts(current)
                        } else {
                            DisclosureGroup {
                                Text(verbatim: draft.original).font(.body).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } label: { Text("내가 말한 내용").frame(minHeight: 44) }
                            if let note = draft.note { Text(verbatim: note).font(.caption).foregroundStyle(.darvisSecondary) }
                            TextEditor(text: $model.codexPromptText)
                                .focused($editorFocused)
                                .scrollContentBackground(.hidden)
                                .font(.body).frame(minHeight: 120).darvisPadding(.compact)
                                .darvisFieldSurface()
                                .accessibilityLabel("\(model.promptJobTitle)에 전달할 프롬프트")
                                .disabled(model.isSendingCodexPrompt)
                                .help(modelNote)
                        }
                    }
                    if let error = model.errorMessage { Text(verbatim: error).font(.callout).foregroundStyle(DarvisTheme.error(for: colorScheme)) }
                }.darvisPadding(.vertical, .regular)
            }
            #if os(macOS)
            HStack(spacing: DarvisSpace.compact.value) { Spacer(minLength: 0); cancelButton.fixedSize(); sendButton.fixedSize() }
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DarvisSpace.regular.value) { cancelButton; sendButton }
                VStack(spacing: DarvisSpace.compact.value) { sendButton; cancelButton }
            }
            #endif
        }
        .padding(DarvisTheme.horizontalPadding)
        #if os(macOS)
        .frame(minWidth: 320, idealWidth: 440, minHeight: 420, idealHeight: 560)
        .onExitCommand { model.cancelCodexDraft() }
        #endif
        .darvisCanvas()
        .interactiveDismissDisabled(model.isSendingCodexPrompt)
        .onAppear { splitDraft(); editorFocused = model.codexDraft != nil }
        .onChange(of: model.isPreparingCodexPrompt) { _, preparing in
            if !preparing { splitDraft(); editorFocused = true }
        }
        .onDisappear { model.cancelCodexDraft() }
    }

    private var target: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("보낼 곳").foregroundStyle(.darvisSecondary)
                Text(verbatim: "\(model.promptAgentTitle) · " + (model.codexDraftRestartsForMode ? "새 대화 · 모드가 달라 새로 시작"
                    : model.codexDraftParentTitle.map { "\($0)에 이어서" } ?? "새 요청"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            GridRow {
                Text("폴더").foregroundStyle(.darvisSecondary)
                Text(verbatim: model.codexDraftProject).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle).help(model.codexDraftProject)
            }
            GridRow(alignment: .center) {
                Text("모드").foregroundStyle(.darvisSecondary)
                Picker("모드", selection: $model.codexPromptMode) {
                    ForEach(AgentMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .disabled(model.isSendingCodexPrompt)
            }
            GridRow {
                Text("권한").foregroundStyle(.darvisSecondary)
                Text(Self.permission(model.promptAgentKind, mode: model.codexPromptMode))
                    .fixedSize(horizontal: false, vertical: true)
                    .help(Self.permissionNote(model.promptAgentKind, mode: model.codexPromptMode) ?? "")
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
        .darvisFieldSurface()
    }

    static func permission(_ kind: TaskKind, mode: AgentMode) -> String {
        switch (mode, kind) {
        case (.plan, _): "읽기 전용 · 파일을 바꾸지 않아요"
        case (.review, .claude): "읽기 전용 · 파일만 읽기"
        case (.review, _): "읽기 전용 · 변경 내역을 보고 파일을 바꾸지 않아요"
        case (.build, _): "명령 실행·파일 바꾸기 전에 물어봐요"
        }
    }

    private var modelNote: String { model.codexDraft?.model.map { "다듬은 모델: \($0)" } ?? "" }

    static func permissionNote(_ kind: TaskKind, mode: AgentMode) -> String? {
        mode == .review && kind == .claude ? "git 변경 내역은 Codex 리뷰에서" : nil
    }

    @ViewBuilder private func twoParts(_ current: (mine: String, reference: String)) -> some View {
        let mine = Binding(get: { parts?.mine ?? "" }, set: { parts?.mine = $0; compose() })
        let reference = Binding(get: { parts?.reference ?? "" }, set: { parts?.reference = $0; compose() })
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("내 말").font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
            TextEditor(text: mine)
                .focused($editorFocused)
                .scrollContentBackground(.hidden)
                .font(.body).frame(minHeight: 80).darvisPadding(.compact)
                .darvisFieldSurface()
                .accessibilityLabel("\(model.promptJobTitle)에 전달할 내 말")
                .disabled(model.isSendingCodexPrompt)
        }
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("로컬 모델이 더한 참고 정리").font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
            TextEditor(text: reference)
                .scrollContentBackground(.hidden)
                .font(.body).frame(minHeight: 120).darvisPadding(.compact)
                .darvisFieldSurface()
                .opacity(includesReference ? 1 : 0.4)
                .accessibilityLabel("로컬 모델이 더한 참고 정리")
                .disabled(model.isSendingCodexPrompt || !includesReference)
                .help(modelNote)
            Toggle("참고 정리도 함께 보내기", isOn: $includesReference)
                .font(.callout)
                .onChange(of: includesReference) { _, _ in compose() }
                .disabled(model.isSendingCodexPrompt)
            Button("한 칸으로 합치기") { parts = nil }
                .font(.caption).buttonStyle(.plain).foregroundStyle(.darvisSecondary)
                .disabled(model.isSendingCodexPrompt)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func splitDraft() {
        guard let draft = model.codexDraft, !model.isPreparingCodexPrompt,
              let split = CodexPromptParts.split(model.codexPromptText, original: draft.original) else { parts = nil; return }
        parts = (split.original, split.reference)
        includesReference = true
    }

    private func compose() {
        guard let parts else { return }
        let reference = parts.reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !parts.mine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { model.codexPromptText = ""; return }
        model.codexPromptText = includesReference && !reference.isEmpty
            ? CodexPromptParts.joined(original: parts.mine, reference: parts.reference)
            : parts.mine
    }

    private var cancelButton: some View {
                Button { model.cancelCodexDraft() } label: {
                    Text("돌아가기").darvisPadding(.horizontal, .loose).frame(maxWidth: .infinity, minHeight: 48)
                        .background(DarvisTheme.fieldFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(DarvisTheme.fieldEdge, lineWidth: 0.5))
                        .contentShape(Capsule())
                }.buttonStyle(.darvisPress).disabled(model.isSendingCodexPrompt)
    }

    private var sendButton: some View {
                Button { model.sendPreparedCodex() } label: {
                    HStack {
                        if model.isSendingCodexPrompt { ProgressView().controlSize(.small) }
                        Text(model.isDemo ? "미리보기 · 보내기 꺼짐" : model.isSendingCodexPrompt ? "전달 중…" : "\(model.promptAgentTitle)에 보내기")
                    }.darvisPadding(.horizontal, .loose).frame(maxWidth: .infinity, minHeight: 48)
                }
                .darvisPrimaryAction()
                .disabled(!model.reachesMac || model.isBusy || model.codexDraft == nil || model.codexPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #if os(macOS)
                .keyboardShortcut(.return, modifiers: [.command])
        #endif
    }
}

struct CodexAnswerReceipt: View {
    let summary: CodexSummary
    let original: String

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisTheme.sectionSpacing) {
            if summary.state == .ready, let text = summary.text {
                AnswerText(text).font(.body).lineSpacing(DarvisLeading.prose.value)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let note = summary.note { Text(verbatim: note).font(.caption).foregroundStyle(.darvisSecondary) }
                DisclosureGroup {
                    AnswerText(original).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text("작업 답변 원문").font(.callout).frame(minHeight: 44)
                        .help(summary.model.map { "요약 모델: \($0)" } ?? "")
                }
            } else {
                AnswerText(original).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if summary.state == .preparing {
                    ProgressView("요약하는 중").font(.caption)
                } else if let note = summary.note {
                    Text(verbatim: note).font(.caption).foregroundStyle(.darvisSecondary)
                }
            }
        }
    }
}
