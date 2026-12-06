import SwiftUI
import DarvisCore

public struct DarvisPanelHeader: View {
    @Bindable var model: DarvisViewModel
    let expanded: Bool
    let onExpand: () -> Void
    let onConversation: () -> Void
    let onCollapse: () -> Void
    let onClose: () -> Void
    let onDetach: (() -> Void)?
    let showingOverview: Bool
    let overviewHasWaiting: Bool
    let onToggleOverview: (() -> Void)?
    let onCharacterPress: () -> Void
    let rowHeight: CGFloat
    let titleMaxWidth: CGFloat?

    public init(model: DarvisViewModel, expanded: Bool, onExpand: @escaping () -> Void,
                onConversation: @escaping () -> Void, onCollapse: @escaping () -> Void,
                onClose: @escaping () -> Void, onCharacterPress: @escaping () -> Void = {},
                rowHeight: CGFloat = 56, titleMaxWidth: CGFloat? = nil, onDetach: (() -> Void)? = nil,
                showingOverview: Bool = false, overviewHasWaiting: Bool = false,
                onToggleOverview: (() -> Void)? = nil) {
        self.model = model; self.expanded = expanded; self.onExpand = onExpand
        self.onConversation = onConversation; self.onCollapse = onCollapse; self.onClose = onClose
        self.onCharacterPress = onCharacterPress
        self.onDetach = onDetach
        self.showingOverview = showingOverview
        self.overviewHasWaiting = overviewHasWaiting
        self.onToggleOverview = onToggleOverview
        self.rowHeight = rowHeight; self.titleMaxWidth = titleMaxWidth
    }

    package static let characterCenter = CGPoint(x: 32 + 44 / 2, y: 56 / 2)

    package static func rightWingReservedWidth(hasCall: Bool, recordingThought: Bool) -> CGFloat {
        let buttonCount = 3 + (hasCall ? 1 : 0) + (recordingThought ? 1 : 0)
        let buttonWidth: CGFloat = 34 // design-ok:
        let buttonsSpan = CGFloat(buttonCount) * buttonWidth + CGFloat(max(0, buttonCount - 1)) * DarvisSpace.tight.value
        return DarvisSpace.gutter.value + buttonsSpan + DarvisSpace.tight.value
    }

    @State private var showsMenu = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion

    public var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            HoldToTalkButton(model: model, onPress: onCharacterPress) {
                Color.clear.frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
            }
            .disabled(!talkEnabled)
            Button(action: onExpand) {
                title.frame(maxWidth: titleMaxWidth ?? .infinity, minHeight: DarvisTarget.minimum, alignment: .leading)
                    .modifier(ClipsBesideCamera(on: titleMaxWidth != nil))
            }
                .buttonStyle(.darvisPress)
                .accessibilityLabel(expanded ? "Darvis 패널" : "Darvis 패널 펼치기")
                .accessibilityValue(status)
                .accessibilityHint(expanded ? "" : "대화와 작업을 펼쳐서 봅니다")
            if titleMaxWidth != nil { Spacer(minLength: 0) }
            if expanded {
                HStack(spacing: DarvisSpace.tight.value) {
                    if model.onCall != nil, !model.callLive { callButton }
                    if model.onThoughtRecord != nil, model.isRecordingThought { thoughtButton }
                    if let onToggleOverview {
                        overviewButton(action: onToggleOverview)
                    } else {
                        historyButton
                    }
                    Button { showsMenu.toggle() } label: {
                        Image(systemName: "ellipsis").darvisFont(.callout, weight: .medium)
                    }
                    .buttonStyle(headerGhostStyle)
                    .accessibilityLabel("패널 메뉴")
                    .help("패널 메뉴 · 설정")
                    .disabled(model.showCodexPrompt || model.isSendingCodexPrompt)
                    .popover(isPresented: $showsMenu, arrowEdge: .bottom) { panelMenu }
                    control("chevron.up", label: "패널 접기", ghost: true, action: onCollapse)
                        .disabled(model.showCodexPrompt || model.isSendingCodexPrompt)
                }
            } else {
                control("chevron.down", label: "Darvis 패널 펼치기", action: onExpand)
            }
            if !expanded { control("xmark", label: "패널 닫기", hint: "실행 중 작업은 계속됨", action: onClose)
                .disabled(model.isSendingCodexPrompt)
            }
        }
        .darvisPadding(.horizontal, .gutter)
        .frame(height: rowHeight)
        .frame(maxWidth: .infinity)
        .tint(DarvisNotchStyle.accent)
        .darvisAnnouncements(model: model)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
            if showsSpeechSpinner || !model.pointingThumbnails.isEmpty {
                ViewThatFits(in: .horizontal) {
                    pointingRow(spinner: showsSpeechSpinner)
                    pointingRow(spinner: false)
                }
            }
            if status.isEmpty {
                if !expanded && talkEnabled {
                    Text("누른 채 말하기").font(.callout).foregroundStyle(.darvisSecondary).lineLimit(1)
                        .accessibilityHidden(true)
                }
            } else {
                HStack(spacing: DarvisSpace.tight.value) {
                    if !expanded, let symbol = tone.symbol {
                        Image(systemName: symbol)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(tone.color)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: status)
                        .foregroundStyle(tone == .neutral ? AnyShapeStyle(.darvisSecondary) : AnyShapeStyle(tone.color))
                        .lineLimit(1)
                        .contentTransition(.identity)
                }
                .font(.callout)
                .id(tone)
                .transition(DarvisNotchMotion.swap(reduceMotion: systemReduceMotion || forcedReduceMotion))
                .animation(DarvisNotchMotion.swapTiming, value: tone)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tone: DarvisStatusTone { model.statusTone }

    private func pointingRow(spinner: Bool) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            if spinner { ProgressView().controlSize(.mini) }
            if !model.pointingThumbnails.isEmpty { PointingThumbnails(attachments: model.pointingThumbnails) }
        }
    }

    private var showsSpeechSpinner: Bool { model.isPreparingSpeech || model.isFinishingSpeech }

    private var talkEnabled: Bool {
        model.reachesMac && model.answerSpeechTarget == nil &&
            (!model.isBusy || model.isPreparingSpeech || model.isFinishingSpeech)
    }

    private var status: String {
        if model.isPreparingSpeech || model.isListening || model.isFinishingSpeech { return model.voiceStatus }
        if let notice = model.pointingNotice { return notice }
        if model.showCodexPrompt { return "보낼 내용 확인 필요" }
        if let error = model.errorMessage { return Self.firstLine(error) }
        if model.showsDisconnected { return "Mac 끊김" }
        if let task = model.lastTask(where: \.showsApproval) {
            return expanded ? "" : "\(task.title) \(StatusWord.awaitingApproval)"
        }
        if let question = model.lastTask(where: { $0.contains(.awaitingInput) })?.pendingInput?.questions.first?.question {
            return question
        }
        if model.taskFlags.contains(where: { $0.contains(.awaitingInput) }) { return StatusWord.awaitingAnswer }
        if let warning = model.restartWarning { return warning }
        if model.isSpeaking { return "답변 읽는 중" }
        if model.responsePhase == .thinking {
            if let task = model.lastTask(where: { !$0.isDisjoint(with: [.running, .queued]) }) {
                if let line = task.missionStatusLine { return line }
                return task.kind == .conversation ? (task.activity.flatMap { $0 == ToolActivity.directAnswer ? nil : $0 } ?? "답변 만드는 중") : task.progress
            }
            return StatusWord.working
        }
        if let id = model.followUpTaskID {
            if let reason = model.followUpUnavailableReason(id) { return Self.firstLine(reason) }
            return "\(model.selectedFollowUpTask?.title ?? "선택한 작업")에 이어서"
        }
        if let task = model.lastTask(where: { !$0.contains(.terminal) }) { return task.missionStatusLine ?? task.progress }
        if let task = model.tasks.last, !(task.status == .completed && task.id == model.settledDoneTaskID) {
            if task.status == .completed { return expanded ? "" : task.title }
            if task.status == .failed, let error = task.error, !error.isEmpty { return Self.firstLine(error) }
            return task.progress
        }
        return ""
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.trimmingCharacters(in: .whitespaces)
    }

    private func overviewButton(action: @escaping () -> Void) -> some View {
        let waiting = overviewHasWaiting || model.hasPendingDecision
        let hasSignal = waiting || model.unseenResultTaskID != nil
        return Button(action: action) {
            Image(systemName: showingOverview ? "bubble.left" : "square.stack")
                .darvisFont(.callout, weight: .medium)
        }
        .buttonStyle(headerGhostStyle)
        .overlay(alignment: .topTrailing) {
            if !showingOverview && hasSignal {
                Circle()
                    .fill(waiting ? DarvisTheme.attention(for: .dark) : DarvisNotchStyle.accent)
                    .frame(width: 6, height: 6) // design-ok:
                    .offset(x: -5, y: 6) // design-ok:
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .disabled(model.showCodexPrompt || model.isSendingCodexPrompt)
        .accessibilityLabel(showingOverview ? "대화" : "현황 · 기록")
        .accessibilityValue(waiting ? "확인할 일 있음" : model.unseenResultTaskID != nil ? "새 결과" : "")
        .help(showingOverview ? "대화로 돌아가기" : "현황 · 기록")
        .onAppear { if expanded { model.markResultsSeen() } }
        .onChange(of: model.unseenResultTaskID) { _, id in if id != nil && expanded { model.markResultsSeen() } }
    }

    private var callButton: some View {
        Button { (model.onNotchCall ?? model.onCall)?() } label: {
            Image(systemName: "phone").darvisFont(.callout, weight: .medium)
        }
        .buttonStyle(headerGhostStyle)
        .disabled(model.isDemo)
        .accessibilityLabel("통화")
        .accessibilityHint("노치에서 통화를 시작합니다")
        .help("노치에서 통화")
    }

    private var thoughtButton: some View {
        Button { model.onThoughtRecord?() } label: {
            Image(systemName: model.isRecordingThought ? "stop.circle.fill" : "record.circle")
                .darvisFont(.callout, weight: .medium)
                .foregroundStyle(model.isRecordingThought ? AnyShapeStyle(DarvisTheme.error(for: .dark)) : AnyShapeStyle(.primary))
        }
        .buttonStyle(headerGhostStyle)
        .accessibilityLabel(model.isRecordingThought ? "생각 녹음 멈추고 정리" : "생각 녹음")
        .help(model.isRecordingThought ? "녹음 멈추고 메모 정리" : "생각 녹음")
    }

    private var historyButton: some View {
        Button { model.showExternalAgentSessions = false; model.showTaskPicker.toggle() } label: {
            Image(systemName: "square.stack").darvisFont(.callout, weight: .medium)
        }
        .buttonStyle(headerGhostStyle)
        .overlay(alignment: .topTrailing) {
            if model.unseenResultTaskID != nil || model.hasPendingDecision {
                Circle().fill(model.hasPendingDecision ? DarvisTheme.attention(for: .dark) : DarvisNotchStyle.accent)
                    .frame(width: 6, height: 6) // design-ok:
                    .offset(x: -5, y: 6) // design-ok:
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel("기록")
        .accessibilityValue(model.hasPendingDecision ? "확인할 일 있음" : model.unseenResultTaskID != nil ? "새 결과" : "")
        .help("기록")
        .disabled(model.showCodexPrompt || model.isSendingCodexPrompt)
        .popover(isPresented: $model.showTaskPicker, arrowEdge: .bottom) {
            DarvisHistoryPicker(model: model).environment(\.colorScheme, .dark)
        }
        .onAppear { if expanded { model.markResultsSeen() } }
        .onChange(of: model.unseenResultTaskID) { _, id in if id != nil && expanded { model.markResultsSeen() } }
    }

    private var panelMenu: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
            Button { showsMenu = false; model.openSettings() } label: {
                Label("설정…", systemImage: "gearshape")
            }
            if let onDetach {
                Button { showsMenu = false; onDetach() } label: {
                    Label("창으로 떼어내기", systemImage: "macwindow.on.rectangle")
                }.disabled(model.isSendingCodexPrompt).help("머리줄을 아래로 끌어도 떼어낼 수 있음")
            }
            Divider().darvisPadding(.vertical, .tight)
            if model.onCall != nil {
                Button { showsMenu = false; model.onCall?() } label: {
                    Label("통화", systemImage: "phone")
                }.disabled(model.isDemo).help("통화 (⌃⌥C)")
            }
            if model.onThoughtRecord != nil, !model.isRecordingThought {
                Button { showsMenu = false; model.onThoughtRecord?() } label: {
                    Label("생각 녹음", systemImage: "record.circle")
                }
            }
            Button { showsMenu = false; model.openWorkPlan() } label: {
                Label("작업 묶음", systemImage: "list.bullet.rectangle")
            }.disabled(!model.canChangeComputer || model.isDemo)
            if model.onThoughtRecord != nil {
                Button { showsMenu = false; model.openMemos() } label: {
                    Label("메모", systemImage: "note.text")
                }
            }
            Divider().darvisPadding(.vertical, .tight)
            Button { showsMenu = false; onClose() } label: {
                Label("패널 닫기", systemImage: "xmark")
            }
        }
        .buttonStyle(DarvisMenuActionStyle())
        .darvisPadding(.compact)
        .frame(width: 200)
        .darvisCanvas()
        .environment(\.colorScheme, .dark)
    }

    private var headerGhostStyle: DarvisIconButtonStyle {
        .darvisIcon(size: DarvisTarget.compactMac, hitWidth: 34, hitHeight: DarvisTarget.minimum) // design-ok:
    }

    @ViewBuilder
    private func control(_ symbol: String, label: String, hint: String = "", ghost: Bool = false, action: @escaping () -> Void) -> some View {
        if ghost {
            Button(action: action) {
                Image(systemName: symbol).darvisFont(.callout, weight: .medium)
            }
            .buttonStyle(headerGhostStyle)
            .accessibilityLabel(label).accessibilityHint(hint).help(label)
        } else {
            Button(action: action) {
                Image(systemName: symbol).font(.body.weight(.medium))
            }
            .buttonStyle(.darvisIcon(size: DarvisTarget.compactMac, hitWidth: DarvisTarget.minimum, hitHeight: DarvisTarget.minimum))
            .accessibilityLabel(label).accessibilityHint(hint).help(label)
        }
    }
}

private extension DarvisStatusTone {
    var symbol: String? {
        switch self {
        case .neutral: return nil
        case .attention: return "exclamationmark.circle.fill"
        case .error: return "xmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .attention: return DarvisTheme.attention(for: .dark)
        case .error: return DarvisTheme.error(for: .dark)
        case .success: return DarvisTheme.success(for: .dark)
        }
    }
}

private struct ClipsBesideCamera: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.clipped() } else { content }
    }
}
