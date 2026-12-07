import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
                        }.frame(maxWidth: .infinity, minHeight: 48) // design-ok:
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
        Color.clear.frame(height: 1).id(DarvisConversationView.decisionAnchor(task.id)) // design-ok:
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
                .opacity(stopping ? 0.4 : 1) // design-ok:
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

extension TaskCard {
    package init(model: DarvisViewModel, task: TaskRecord) {
        self.init(model: model, task: task, marksPreview: model.showsPreviewMarks, isPreview: model.isDemo,
                  isAnswering: model.answeringTaskID == task.id, allowsInteraction: model.reachesMac && !model.isBusy && !model.isListening,
                  onCancel: { model.cancel(task: task) }, onAnswer: { model.answer(task: task, answers: $0) })
    }
}
