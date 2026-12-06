import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ConnectionCapsule: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: DarvisViewModel

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(verbatim: model.connectionLabel)
                .font(.callout.weight(.medium))
                .lineLimit(1)
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
        .darvisGlass(in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        #if os(macOS)
        .help(model.isDemo ? "미리보기" : model.connectionLabel)
        #endif
    }

    private var dotColor: Color {
        if model.guideLook { return DarvisTheme.success(for: colorScheme) }
        if model.isDemo { return DarvisTheme.attention(for: colorScheme) }
        if model.isConnected { return DarvisTheme.success(for: colorScheme) }
        return Color.secondary.opacity(0.55)
    }

    private var accessibilityText: String {
        if model.isDemo {
            return "미리보기. 실제 Mac에 연결하지 않았습니다. \(model.connectionLabel)"
        }
        if model.isConnected {
            return "연결됨. \(model.connectionLabel)"
        }
        return "연결되지 않음. \(model.connectionLabel)"
    }
}

#if os(iOS)
struct PhoneComputerCapsule: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: DarvisViewModel
    var maxWidth: CGFloat = 220

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle().fill(dotColor).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(verbatim: model.connectionLabel).font(.callout.weight(.medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.darvisSecondary)
        }
        .foregroundStyle(.primary)
        .darvisPadding(.horizontal, .roomy)
        .frame(minHeight: 36)
        .darvisGlass(in: Capsule())
        .frame(minHeight: DarvisTarget.minimum)
        .frame(maxWidth: maxWidth)
    }

    private var dotColor: Color {
        if model.guideLook { return DarvisTheme.success(for: colorScheme) }
        if model.isDemo { return DarvisTheme.attention(for: colorScheme) }
        if model.isConnected { return DarvisTheme.success(for: colorScheme) }
        return Color.secondary.opacity(0.55)
    }
}
#endif

struct PreviewBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    var onClear: () -> Void

    var body: some View {
        Button(action: onClear) {
            HStack(spacing: DarvisSpace.tight.value) {
                Text("미리보기")
                    .font(.captionFloor.weight(.medium))
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(DarvisTheme.attention(for: colorScheme))
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .tight)
            .background(DarvisTheme.attention(for: colorScheme).opacity(0.10), in: Capsule())
            .frame(minHeight: DarvisTarget.minimum)
        }
        .buttonStyle(.darvisPress)
        .accessibilityLabel("디자인 미리보기입니다. 실제 작업이 아닙니다.")
        .accessibilityHint("미리보기 종료")
    }
}

struct EmptyConversation: View {
    var model: DarvisViewModel
    var canListen: Bool
    #if os(iOS)
    var onCall: (() -> Void)? = nil
    #endif

    var body: some View {
        if !model.showsDisconnected {
            #if os(iOS)
            VStack(spacing: DarvisSpace.loose.value) {
                DarvisTiltCharacter(model: model, diameter: 96)
                Text("무엇을 도와드릴까요?").font(.title2.weight(.medium))
                if model.reachesMac && !model.isDemo && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: DarvisSpace.compact.value) {
                        starterChip("오늘 일정", icon: "calendar") { model.draft = "오늘 일정 알려 줘"; model.focusComposer() }
                        starterChip("작업 현황", icon: "checklist") { model.draft = "진행 중인 작업 알려 줘"; model.focusComposer() }
                        if let onCall {
                            starterChip("통화", icon: "phone.fill", action: onCall)
                        }
                    }
                    .darvisPadding(.horizontal, .regular)
                }
            }
            #else
            VStack(spacing: DarvisSpace.loose.value) {
                DarvisCharacter(state: model.characterState, diameter: 72, color: DarvisCharacterColor.body(colorHex))
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text("무엇을 도와드릴까요?").font(.title2.weight(.medium))
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    example("이 프로젝트의 구조를 조사해 줘")
                    example("조용한 키보드 검색해서 비교해 줘")
                }
                .darvisPadding(.top, .compact)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #endif
        } else {
            ContentUnavailableView {
                Label("Mac 끊김", systemImage: "laptopcomputer.slash")
                    .symbolRenderingMode(.hierarchical)
            } description: {
                EmptyView()
            } actions: {
                Button { model.openSettings(page: .connections) } label: {
                    Label("Mac 연결하기", systemImage: "laptopcomputer").darvisPadding(.horizontal, .compact)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .tint(DarvisTheme.accent(for: scheme))
                .foregroundStyle(DarvisTheme.onAccent(for: scheme))
            }
        }
    }

    @Environment(\.colorScheme) private var scheme

    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String

    #if os(iOS)
    private func starterChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .darvisPadding(.horizontal, .regular)
                .frame(minHeight: 36)  // design-ok:
                .background(Capsule().fill(DarvisTheme.cardFill(for: scheme)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(DarvisOpacity.edge.value)))
        }
        .buttonStyle(.darvisPress)
    }
    #endif

    private func example(_ prompt: String) -> some View {
        Button { model.draft = prompt } label: {
            Label(prompt, systemImage: "arrow.turn.down.right").font(.callout).foregroundStyle(.darvisSecondary)
                .darvisPadding(.vertical, .compact).darvisPadding(.horizontal, .regular)
                .contentShape(Rectangle())
        }
        .buttonStyle(.darvisPress)
        .accessibilityIdentifier("conversation-suggestion")
    }
}

struct NotchEmptyState: View {
    var model: DarvisViewModel
    var showsStarterChips: Bool = false

    var body: some View {
        Group {
            if !model.showsDisconnected {
                VStack(spacing: DarvisSpace.tight.value) {
                    ContentUnavailableView {
                        Text("무엇을 도와드릴까요?")
                    }
                    if showsStarterChips && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        NotchStarterChipsRow(model: model)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Mac 끊김", systemImage: "laptopcomputer.slash")
                } description: {
                    EmptyView()
                } actions: {
                    Button("연결 설정 열기") { model.openSettings(page: .connections) }
                        .buttonStyle(.bordered).controlSize(.large)
                }
            }
        }
        .symbolRenderingMode(.hierarchical)
        .darvisPadding(.vertical, .roomy)
        .frame(maxWidth: .infinity)
    }
}

package struct TaskCard: View {
    @Environment(\.darvisNotch) private var notch
    @Environment(\.darvisBriefExpanded) private var briefExpanded
    var model: DarvisViewModel
    var task: TaskRecord
    var marksPreview: Bool
    var isPreview: Bool
    var isAnswering: Bool
    var allowsInteraction: Bool
    var onCancel: () -> Void
    var onAnswer: ([String: String]) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detailsOpen = false
    @State private var confirmingUndo = false
    #if os(iOS)
    @State private var showsTaskDetail = false
    @AppStorage(PhonePrefs.workDetailsKey) private var phoneWorkDetails = false
    @AppStorage(PhonePrefs.answerSourceKey) private var phoneAnswerSource = false
    #endif

    private var showsWorkDetails: Bool {
        #if os(iOS)
        notch || phoneWorkDetails
        #else
        true
        #endif
    }

    private var showsWorkReceipt: Bool {
        #if os(macOS)
        !isPreview && WorkReceiptView.shows(task)
        #else
        false
        #endif
    }

    private var progressTask: TaskRecord {
        guard showsWorkReceipt else { return task }
        var copy = task
        copy.crossReview = nil
        return copy
    }

    private var showsAnswerSource: Bool {
        #if os(iOS)
        notch || phoneAnswerSource
        #else
        true
        #endif
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            if !isPlainAnswer { header }
            if showsWorkReceipt, let receipt = task.workReceipt { WorkReceiptView(task: task, receipt: receipt) }
            if task.kind.isCodingAgent, !task.status.isTerminal || task.steps?.isEmpty == false || task.agentPlan?.isEmpty == false
                || AgentLiveCard.showsInstructionChanges(task) || task.teamRun != nil {
                AgentLiveCard(task: task, showsStateWord: task.status == .running && !model.isStopping(task) && !task.isAwaitingAccept)
            }
            if task.kind == .codex, let follow = model.prFollows[task.id] {
                TaskFollowSection(summary: follow, decide: model.decidePRFollow, allowsInteraction: allowsInteraction)
            }
            if [.codex, .claude].contains(task.kind), task.steerNotes?.isEmpty == false || SteerBox.takesInput(task, model: model) {
                SteerBox(model: model, task: task, allowsInteraction: allowsInteraction)
            }
            if task.kind.isCodingAgent, let brief = task.brief, !briefInDetails {
                AgentBriefDisclosure(brief: brief, attachments: task.attachments ?? [], expanded: briefExpanded)
            }
            #if os(iOS)
            if !showsWorkDetails, [.queued, .running, .cancelling].contains(task.status), !task.kind.isCodingAgent, !hasAnswerText {
                TypingDots().darvisPadding(.vertical, .hairline)
                    .transition(.opacity)
            }
            #endif
            if Self.showsProgressRow(progressTask, showsWorkDetails: showsWorkDetails) {
                HStack(spacing: DarvisSpace.compact.value) {
                    if task.status == .running || task.status == .cancelling {
                        ProgressView()
                            .controlSize(.small)
                    }
                    if task.kind == .conversation, !task.status.isTerminal, let chip = task.activity, chip != ToolActivity.directAnswer {
                        ActivityChip(text: chip)
                    }
                    if !AgentOutcome.shownProgress(progressTask).isEmpty {
                        Text(verbatim: AgentOutcome.shownProgress(progressTask))
                            .font(.caption)
                            .foregroundStyle(.darvisSecondary)
                            .lineLimit(3)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(task.progress.isEmpty ? task.status.title : task.progress)
            }
            if task.status == .awaitingInput, let input = task.pendingInput {
                CodexQuestionForm(model: model, taskID: task.id, request: input, isEnabled: allowsInteraction, isSubmitting: isAnswering, onAnswer: onAnswer)
                    #if os(iOS)
                    .phoneAttentionEntrance(input.id.uuidString)
                    #endif
                    .id(input.id)
                    .background(alignment: .top) { decisionAnchor }
            }
            if task.status == .awaitingApproval, let approval = task.pendingApproval {
                CodexApprovalForm(request: approval, conversation: task.kind == .conversation, isEnabled: allowsInteraction,
                                  isSubmitting: model.decidingTaskID == task.id,
                                  onDecision: { model.decideApproval(task: task, decision: $0, wholeDraft: true) })
                    #if os(iOS)
                    .phoneAttentionEntrance(approval.id.uuidString)
                    #endif
                    .id(approval.id)
                    .background(alignment: .top) { decisionAnchor }
            }
            if task.status == .running, task.pendingApproval == nil, let last = task.approvalHistory?.last {
                ApprovalOutcomeLine(exchange: last)
            }
            if showsWorkDetails, let history = task.approvalHistory, !history.isEmpty {
                DisclosureGroup("실행 확인 기록 \(history.count)건") {
                    ForEach(history) { exchange in
                        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                            Text(verbatim: (exchange.automatic == true ? "자동 · " : "") + exchange.submission.decision.title).font(.callout.weight(.medium))
                            if let note = exchange.note { Text(verbatim: note).font(.caption).foregroundStyle(.darvisSecondary) }
                            Text(exchange.lapsed == true ? ApprovalOutcomeLine.notSent : exchange.sentAt == nil ? "전달 확인 필요" : "전달됨")
                                .font(.caption).foregroundStyle(.darvisSecondary)
                            ApprovalDetails(request: exchange.approval, conversation: task.kind == .conversation)
                        }.darvisPadding(.vertical, .compact)
                    }
                }.font(.callout).tint(.secondary)
            }
            if showsWorkDetails, let history = task.inputHistory, !history.isEmpty {
                DisclosureGroup("답변 기록 \(history.count)건") {
                    ForEach(history) { exchange in
                        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                            Text(exchange.sentAt == nil ? "전달 확인 필요" : "작업에 보냄")
                                .font(.caption).foregroundStyle(.darvisSecondary)
                            ForEach(exchange.question.questions) { question in
                                Text(verbatim: question.question).font(.caption).foregroundStyle(.darvisSecondary)
                                Text(verbatim: exchange.submission.answers[question.id] ?? "")
                                    .font(.callout).textSelection(.enabled)
                            }
                        }.darvisPadding(.vertical, .compact)
                    }
                }.font(.callout).tint(.secondary)
            }
            if let result = task.result, !result.isEmpty {
                if let summary = task.codexSummary, task.status == .completed {
                    CodexAnswerReceipt(summary: summary, original: result)
                } else {
                    AnswerText(result)
                        .equatable()
                        .font(answerFont(result))
                        .lineSpacing(DarvisLeading.prose.value)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .modifier(PhoneStreamingAnswer(key: task.id, updatedAt: task.updatedAt, text: result))
                }
            } else if let fallback = task.messages.last(where: { $0.role == .assistant }), task.result == nil || task.result?.isEmpty == true {
                AnswerText(fallback.text)
                    .equatable()
                    .font(answerFont(fallback.text))
                    .lineSpacing(DarvisLeading.prose.value)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(PhoneStreamingAnswer(key: task.id, updatedAt: task.updatedAt, text: fallback.text))
            }
            #if os(macOS)
            if task.status.isTerminal, let outputs = task.outputs, !outputs.isEmpty { TaskOutputStrip(outputs: outputs) }
            #endif
            if task.kind == .conversation, task.status.isTerminal {
                let extracted = ConversationStateChip.extract(from: task.conversationSteps)
                if !extracted.chips.isEmpty {
                    ConversationStateChipStrip(chips: extracted.chips, overflow: extracted.overflow)
                }
            }
            if task.kind == .conversation, task.status == .completed, let source = task.answeredBy, showsAnswerSource && !isPlainAnswer || source.billsAPIKey {
                HStack(spacing: DarvisSpace.compact.value) {
                    Label(source.label, systemImage: source.isStandIn ? "arrow.triangle.branch" : source.billsAPIKey ? "key.fill" : "text.bubble")
                        .font(.caption)
                        .foregroundStyle(source.isStandIn ? AnyShapeStyle(DarvisTheme.attention(for: colorScheme)) : AnyShapeStyle(.darvisSecondary))
                    if source.billsAPIKey { BillingBadge() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(source.billsAPIKey ? "\(source.label), \(ConversationEngineText.billing)" : source.label)
            }
            if let error = task.error, !error.isEmpty {
                Text(verbatim: error)
                    .font(.callout)
                    .foregroundStyle(DarvisTheme.error(for: colorScheme))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if task.kind == .conversation, task.status == .failed, let provider = ConversationEngine.keyFailureProvider(in: error) {
                    KeyFailureAction(model: model, provider: provider)
                }
            }
            if let action = task.browserAction, let destination = try? action.destinationURL() {
                BrowserReceipt(action: action, destination: destination,
                               canOpen: task.status == .completed && !marksPreview,
                               sourceName: researchParent?.research?.candidates.first(where: { $0.page?.sourceURL == destination })?.name)
                    .opensNothing(isPreview)
            }
            if let page = task.page {
                PageReceipt(page: page, canOpen: task.status == .completed && !marksPreview).opensNothing(isPreview)
            }
            if let research = task.research {
                ResearchReceipt(report: research, canOpen: task.status.isTerminal && !marksPreview).opensNothing(isPreview)
            }
            #if os(iOS)
            if model.showsPRCards(task) { PhonePRCards(model: model, task: task) }
            if hasAnswerText {
                let answer = DarvisViewModel.chatAnswer(task)
                if answer.contains(".t-") {
                    PhoneDasksChatCards(answer: answer, finishedTurn: task.status.isTerminal ? task.id : nil)
                }
            }
            if model.showsMacStatusCard(task) { PhoneMacStatusCards(model: model, key: task.id) }
            #endif
            if task.agentConversation == true, task.status == .failed {
                Button { model.retryAgentConversation(task.id) } label: {
                    Label("새 대화로 다시 보내기", systemImage: "arrow.clockwise").frame(minHeight: DarvisTarget.minimum)
                }
                .buttonStyle(.darvisPress)
                .disabled(!allowsInteraction || !model.isConnected || !model.canChangeFollowUpTarget || !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if showsWorkDetails, !isPlainAnswer {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DarvisSpace.roomy.value) { taskActions; Spacer(minLength: 0); detailsToggle }
                    VStack(alignment: .leading, spacing: 0) { taskActions; detailsToggle }
                }
                .font(.callout)
                if detailsShown {
                    VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                        if briefInDetails, let brief = task.brief {
                            AgentBriefDisclosure(brief: brief, attachments: task.attachments ?? [], expanded: true)
                        }
                        taskDetails
                    }
                    .transition(.opacity)
                }
            }
            if showsWorkDetails && (showsFollowUp || task.kind == .codex && task.threadID != nil || showsTerminal) {
                if model.openedCodexTaskID == task.id {
                    Text("Mac 코딩 앱으로 보냄").font(.caption).foregroundStyle(.darvisSecondary)
                }
                if showsTerminal, model.openedTerminalTaskID == task.id {
                    Text("터미널로 보냄").font(.caption).foregroundStyle(.darvisSecondary)
                } else if showsTerminal, let reason = model.terminalUnavailableReason(task) {
                    Text(verbatim: reason).font(.caption).foregroundStyle(.darvisSecondary)
                }
            }
            if showsWorkDetails, let line = undoLine {
                Text(verbatim: line).font(.caption).foregroundStyle(.darvisSecondary)
            }
            if task.kind == .codex, task.status == .unknown, !model.waitsToContinue(task) {
                if task.canCheckRecovery {
                    Button { model.recover(task: task) } label: {
                        HStack(spacing: DarvisSpace.compact.value) {
                            if model.recoveringTaskID == task.id { ProgressView().controlSize(.small) }
                            Text(model.recoveringTaskID == task.id ? "기록 확인 중…" : "작업 상태 확인")
                                .font(.callout.weight(.medium))
                        }.frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.darvisGlass(Capsule()))
                    .disabled(!allowsInteraction || model.recoveringTaskID != nil)
                    .accessibilityHint("저장된 기록만 확인 · 새 작업 없음")
                } else {
                    Text("실행 번호 없음 · Codex 앱에서 확인")
                        .font(.caption).foregroundStyle(.darvisSecondary)
                }
            }
            if model.waitsToContinue(task) {
                AutoContinueRow(model: model, task: task, allowsInteraction: allowsInteraction)
            } else if model.autoContinueEnded(task) {
                AutoContinueEndedLine(task: task)
            }
            if model.offersContinue(task) {
                ContinueRunRow(model: model, task: task, allowsInteraction: allowsInteraction)
            }
            if let checked = task.recoveryCheckedAt {
                Text("기록 확인 \(checked.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.darvisSecondary)
            }
        }
        .padding(.vertical, DarvisTheme.sectionSpacing)
        .foregroundStyle(notch ? Color.white : Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if !notch { Divider() }
        }
        .fixedSize(horizontal: false, vertical: true)
        #if os(iOS)
        .animation(reduceMotion ? PhoneMotion.fade : PhoneMotion.rise, value: hasAnswerText)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(cardAccessibilityLabel)
        #if os(iOS)
        .modifier(PhoneTaskDetailTap(model: model, task: task, isOpen: $showsTaskDetail))
        #endif
    }

    private var isPlainAnswer: Bool {
        #if os(macOS)
        notch && task.kind == .conversation && task.status == .completed && task.error == nil
        #else
        false
        #endif
    }

    private var briefInDetails: Bool { showsWorkDetails && task.status.isTerminal && task.brief != nil }

    private var detailsShown: Bool { detailsOpen || (briefExpanded && briefInDetails) }

    private var detailsToggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { detailsOpen.toggle() }
        } label: {
            HStack(spacing: DarvisSpace.tight.value) {
                Text("자세히")
                Image(systemName: detailsShown ? "chevron.up" : "chevron.down").font(.caption2.weight(.semibold))
            }
            .fixedSize().frame(minHeight: DarvisTarget.minimum)
        }
        .buttonStyle(.darvisPress).foregroundStyle(.darvisSecondary)
        .accessibilityLabel(detailsShown ? "자세히 접기" : "자세히 보기")
        .accessibilityHint("실행 정보와 지시서")
    }

    private func answerFont(_ text: String) -> Font {
        notch && Self.isShortAnswer(text) ? .title3.weight(.medium) : .body
    }

    package static func isShortAnswer(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 40 && !trimmed.contains(where: \.isNewline)
    }

    private var hasAnswerText: Bool {
        !(task.result ?? "").isEmpty || task.messages.contains { $0.role == .assistant && !$0.text.isEmpty }
    }

    @ViewBuilder private var taskActions: some View {
        if showsFollowUp {
            Button { _ = model.selectFollowUpTask(task.id) } label: {
                Label(task.agentConversation == true ? "이어서 묻기" : "이어서 지시", systemImage: "arrow.turn.up.right")
                    .fixedSize().frame(minHeight: DarvisTarget.minimum)
            }
            .buttonStyle(.darvisPress)
            .disabled(!allowsInteraction || !model.canChangeFollowUpTarget)
            .accessibilityHint("아래 입력창의 전송 대상을 이 작업으로 바꿉니다. 선택만으로 전송하지 않습니다")
        }
        if task.kind == .codex, task.threadID != nil {
            Button { model.openCodexThread(task: task) } label: {
                Label(model.openingCodexTaskID == task.id ? "열기 전달 중…" : "작업 앱에서 보기", systemImage: "arrow.up.right")
                    .fixedSize().frame(minHeight: DarvisTarget.minimum)
            }
            .buttonStyle(.darvisPress).foregroundStyle(.darvisSecondary)
            .disabled(!allowsInteraction || model.openingCodexTaskID != nil)
            .accessibilityLabel("Mac의 코딩 작업 앱에서 보기")
        }
        if showsTerminal {
            let reason = model.terminalUnavailableReason(task)
            Button { model.openInTerminal(task: task) } label: {
                Label(model.openingTerminalTaskID == task.id ? "여는 중…" : "터미널에서 열기", systemImage: "terminal")
                    .fixedSize().frame(minHeight: DarvisTarget.minimum)
            }
            .buttonStyle(.darvisPress).foregroundStyle(.darvisSecondary)
            .disabled(!allowsInteraction || reason != nil || model.openingTerminalTaskID != nil)
            .help(reason ?? "같은 폴더 · 같은 세션")
            .accessibilityLabel("터미널에서 이어 하기")
            .accessibilityHint(reason ?? "같은 폴더 · 같은 세션")
        }
        if showsUndo {
            Button { confirmingUndo = true } label: {
                Label(model.undoingTaskID == task.id ? RestorePoint.Copy.working : RestorePoint.Copy.action, systemImage: "arrow.uturn.backward")
                    .fixedSize().frame(minHeight: DarvisTarget.minimum)
            }
            .buttonStyle(.darvisPress).foregroundStyle(.darvisSecondary)
            .disabled(!allowsInteraction || model.undoingTaskID != nil)
            .help(RestorePoint.Copy.confirmDetail)
            .accessibilityHint(RestorePoint.Copy.confirmDetail)
            .confirmationDialog(RestorePoint.Copy.confirm, isPresented: $confirmingUndo, titleVisibility: .visible) {
                Button(RestorePoint.Copy.action, role: .destructive) { model.undoRun(task: task) }
                Button(RestorePoint.Copy.cancel, role: .cancel) {}
            } message: {
                Text(verbatim: RestorePoint.Copy.confirmDetail)
            }
        }
    }

    private var showsUndo: Bool {
        #if os(macOS)
        RestorePoint.offersUndo(task) && !isPreview
        #else
        false
        #endif
    }

    private var undoLine: String? {
        #if os(macOS)
        switch task.restorePoint?.undo?.state {
        case .done?: return RestorePoint.Copy.done
        case .started?: return model.undoingTaskID == task.id ? nil : RestorePoint.Copy.stopped
        case nil: return showsUndo ? model.undoRefusals[task.id] : nil
        }
        #else
        nil
        #endif
    }

    private var showsTerminal: Bool {
        #if os(macOS)
        task.kind.isCodingAgent && task.threadID != nil && !isPreview
        #else
        false
        #endif
    }

    private var decisionAnchor: some View {
        Color.clear.frame(height: 1).id(DarvisConversationView.decisionAnchor(task.id))
    }

    private var headerTitle: String {
        switch task.kind {
        case .browser: return task.status == .completed ? "브라우저에 보냄" : "브라우저 열기"
        case .readPage: return task.status == .completed ? "페이지 읽음" : "페이지 읽기"
        case .readChromeTab: return task.status == .completed ? "Chrome 탭 읽음" : "Chrome 탭 읽기"
        case .research:
            if task.parentTaskID != nil { return task.status == .completed ? "이어서 알아봄" : "이어서 알아보는 중" }
            return task.status == .completed ? "후보 비교 완료" : "검색·비교"
        default:
            if !notch, task.kind.isCodingAgent { return task.kind.agentTitle }
            if !notch, task.kind == .conversation { return task.status.isTerminal ? "답" : "답하는 중" }
            return task.title
        }
    }

    private var taskDetails: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            targetRow
            if task.status == .completed, !task.progress.isEmpty {
                Text(verbatim: task.progress).font(.callout).foregroundStyle(.darvisSecondary)
            }
            Group {
                if let path = task.projectPath { Text(verbatim: path).font(.caption2).textSelection(.enabled) }
                if let run = task.provider?.detailLine { Text(verbatim: run).font(.caption2).textSelection(.enabled) }
                Text(verbatim: task.prompt).font(.callout).textSelection(.enabled)
                if let parent = researchParent {
                    Text("이전 질문: \(parent.prompt)").font(.caption).textSelection(.enabled)
                }
            }
            #if os(macOS)
            if TraceRecorder.shared.isEnabled, !isPreview {
                TraceTimelineDisclosure(taskID: task.id, updatedAt: task.updatedAt)
            }
            #endif
        }
    }

    private var researchParent: TaskRecord? {
        guard [.research, .browser].contains(task.kind), let parentID = task.parentTaskID else { return nil }
        guard let parent = model.task(id: parentID), parent.kind == .research else { return nil }
        return parent
    }

    @ViewBuilder private var headerText: some View {
        if notch, let pictures = task.attachments, !pictures.isEmpty {
            MarkedText(text: task.prompt, attachments: pictures)
        } else {
            Text(verbatim: headerTitle).textSelection(.enabled)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.regular.value) {
            headerText
                .font(task.status == .completed ? .callout : .headline)
                .foregroundStyle(task.status == .completed ? AnyShapeStyle(.darvisSecondary) : AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            let stopping = model.isStopping(task)
            if task.status != .running || stopping || task.isAwaitingAccept {
                let waits = model.waitsToContinue(task)
                Text(verbatim: stopping ? AgentStop.stoppingText
                     : task.kind == .browser && task.status == .completed ? "전달됨" : waits ? StatusWord.waiting : task.statusTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(stopping ? AnyShapeStyle(.darvisSecondary)
                                     : AnyShapeStyle(DarvisTheme.statusColor(waits ? .queued : task.status, for: colorScheme)))
                    .fixedSize()
                    .contentTransition(.opacity)
            }
            if !task.status.isTerminal {
                Button(action: onCancel) {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.semibold))
                        .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                }
                .buttonStyle(.darvisGlass(Circle()))
                .disabled(!allowsInteraction || stopping)
                .opacity(stopping ? 0.4 : 1)
                .accessibilityLabel(stopping ? "\(StatusWord.stopping) · \(task.title)" : "멈추기 · \(task.title)")
            }
        }
    }

    private var targetRow: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Image(systemName: "laptopcomputer")
                .accessibilityHidden(true)
            Text(verbatim: displayTaskTarget)
            if marksPreview {
                Text("예시")
                    .fontWeight(.medium)
                    .foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
        }
        .font(.caption)
        .foregroundStyle(.darvisSecondary)
        .accessibilityLabel(
            marksPreview ? "예시 실행 대상 \(displayTaskTarget)" : "실행 대상 \(displayTaskTarget)"
        )
    }

    private var displayTaskTarget: String {
        if task.agentConversation == true { return "\(task.kind.agent.shortName) · 대화" }
        return task.kind == .browser ? "Mac · \(task.target)" : Self.displayTarget(task.target)
    }

    static func displayTarget(_ target: String) -> String {
        switch target {
        case "Codex": return "코딩 작업"
        case "Claude Code": return "코딩 작업 · Claude"
        default: return target
        }
    }

    package static func showsProgressRow(_ task: TaskRecord) -> Bool {
        if task.status == .completed {
            return task.agentOutcome == .failed || task.crossReview != nil || (task.keepGoing?.stopped?.shownLine != nil && !task.progress.isEmpty)
        }
        return !task.status.isTerminal || !task.progress.isEmpty
    }

    package static func showsProgressRow(_ task: TaskRecord, showsWorkDetails: Bool) -> Bool {
        guard showsWorkDetails else {
            if task.progress.contains(TaskStore.restartQuestionPrefix) { return true }
            return task.kind.isCodingAgent && task.status == .completed && showsProgressRow(task)
        }
        return showsProgressRow(task) && !(task.kind.isCodingAgent && !task.status.isTerminal) && hasProgressLine(task)
    }

    private static func hasProgressLine(_ task: TaskRecord) -> Bool {
        !task.progress.isEmpty || task.status == .running || task.status == .cancelling
            || (task.kind == .conversation && !task.status.isTerminal && task.activity.map { $0 != ToolActivity.directAnswer } == true)
    }

    private var showsFollowUp: Bool {
        task.canFollowUp && model.followUpUnavailableReason(task.id) == nil
    }

    private var cardAccessibilityLabel: String {
        let kind = DarvisTheme.kindTitle(task.kind)
        let demo = marksPreview ? "예시. " : ""
        return "\(demo)\(kind). \(task.title). \(model.waitsToContinue(task) ? AutoContinue.line(task) : task.statusTitle)"
    }

}

#if os(iOS)
private struct PhoneTaskDetailTap: ViewModifier {
    let model: DarvisViewModel
    let task: TaskRecord
    @Binding var isOpen: Bool

    func body(content: Content) -> some View {
        if model.opensTaskDetail(task) {
            content
                .contentShape(Rectangle())
                .onTapGesture { isOpen = true }
                .accessibilityAction(named: Text("상세 보기")) { isOpen = true }
                .sheet(isPresented: $isOpen) {
                    PhoneCodingTaskDetail(model: model, task: task, confirmsOnOpen: model.previewTaskDetail?.confirms == true,
                                          onClose: { isOpen = false })
                        .phoneTheme()
                }
                .onAppear { if model.previewTaskDetail?.id == task.id { isOpen = true } }
                .onChange(of: isOpen) { _, open in if open { PhoneKeyboard.dismiss() } }
        } else {
            content
        }
    }
}
#endif

private extension View {
    @ViewBuilder func opensNothing(_ on: Bool) -> some View {
        if on { environment(\.openURL, OpenURLAction { _ in .handled }) } else { self }
    }
}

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
                            .strokeBorder(workEdge ? DarvisTheme.work.opacity(DarvisOpacity.secondary.value) : Color.primary.opacity(inputFocused ? 0.22 : 0), lineWidth: 1)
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
                .frame(width: 40, height: 40)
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
            Color.clear.frame(width: 1, height: DarvisTarget.minimum).accessibilityElement().accessibilityLabel("처리 중")
        } else {
            ProgressView().controlSize(.small).frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum).accessibilityLabel("처리 중")
        }
    }

    private var sendButton: some View {
        Button(action: sendTapped) {
            Image(systemName: "arrow.up")
                .font(.body.weight(.bold))
                .frame(width: notch ? DarvisTarget.minimum : 24, height: notch ? DarvisTarget.minimum : 24)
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
                .frame(width: 36, height: 36)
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

package struct ActivityChip: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme
    package init(text: String) { self.text = text }

    package var body: some View {
        Text(verbatim: text)
            .font(.captionFloor.weight(.medium))
            .foregroundStyle(DarvisTheme.accent(for: colorScheme))
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .tight)
            .background(DarvisTheme.accent(for: colorScheme).opacity(0.14), in: Capsule())
            .fixedSize()
            .accessibilityLabel("지금 하는 일: \(text)")
    }
}

extension TaskCard {
    package init(model: DarvisViewModel, task: TaskRecord) {
        self.init(model: model, task: task, marksPreview: model.showsPreviewMarks, isPreview: model.isDemo,
                  isAnswering: model.answeringTaskID == task.id, allowsInteraction: model.reachesMac && !model.isBusy && !model.isListening,
                  onCancel: { model.cancel(task: task) }, onAnswer: { model.answer(task: task, answers: $0) })
    }
}

extension Font {
    static var captionFloor: Font {
        #if os(macOS)
        .callout
        #else
        .caption
        #endif
    }
}
