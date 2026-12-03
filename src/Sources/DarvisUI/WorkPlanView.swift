import SwiftUI
import DarvisCore

private enum PlanInk {
    static let primary = DarvisTheme.accentDark
    static let secondary = DarvisNotchStyle.secondaryText
    static let tertiary = DarvisNotchStyle.tertiaryText
    static let field = DarvisTheme.notchSurface
    static let well = DarvisTheme.notchCanvas
    static let open = DarvisTheme.notchSurface
    static let edge = DarvisTheme.fieldEdge
    static let badge = DarvisTheme.surfaceDark
    static let accent = DarvisTheme.accentDark
    static let onAccent = DarvisTheme.accentLight
    static let warning = DarvisTheme.attention(for: .dark)
    static let error = DarvisTheme.error(for: .dark)
}

extension WorkStepKind {
    var shortTitle: String {
        switch self {
        case .readPage: "웹 읽기"
        case .readChromeTab: "Chrome 탭 읽기"
        case .readWindow: "창 읽기"
        case .research: "웹 비교"
        case .draft: "초안"
        case .saveDocument: "저장"
        case .document: "문서 열기"
        case .coding: "코딩"
        case .unsupported: "연결 필요"
        }
    }
    var runningTitle: String {
        switch self {
        case .readPage, .readChromeTab, .readWindow: "읽는 중"
        case .research: "비교하는 중"
        case .draft: "초안 쓰는 중"
        case .saveDocument: "저장하는 중"
        case .document: "문서 여는 중"
        case .coding: "코딩하는 중"
        case .unsupported: "확인 중"
        }
    }
}

enum WorkPlanWording {
    static func kind(_ step: WorkStep) -> String {
        [step.kind.shortTitle, step.kind == .coding ? step.agent?.title : nil].compactMap { $0 }.joined(separator: " · ")
    }
    static func folder(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }
    static func waits(_ dependencies: [Int], _ suffix: String) -> String? {
        dependencies.isEmpty ? nil : dependencies.sorted().map(String.init).joined(separator: "·") + "번 " + suffix
    }
}

package struct WorkPlanScreen: View {
    @Bindable var model: DarvisViewModel
    @State private var expandedStep: Int?
    @Environment(\.darvisNotch) private var notch
    package init(model: DarvisViewModel, expandedStep: Int? = nil) {
        self.model = model
        _expandedStep = State(initialValue: expandedStep)
    }
    private var busy: Bool { model.isPreparingWorkPlan || model.isSendingWorkPlan }
    private var inset: CGFloat { notch ? DarvisTheme.notchInset : DarvisTheme.horizontalPadding }
    private static let runnable: [WorkStepKind] = [.readPage, .draft, .coding, .saveDocument, .document]
    private static let rare: [WorkStepKind] = [.readChromeTab, .readWindow, .research]

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            goal
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    if let plan = model.workPlanDraft {
                        ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in
                            if expandedStep == step.id { editor(index, step, plan) } else { row(step) }
                        }
                        Button {
                            let id = (model.workPlanDraft?.steps.map(\.id).max() ?? 0) + 1
                            model.workPlanDraft?.steps.append(.init(id: id, title: "새 단계", kind: .draft, instruction: ""))
                            expandedStep = id
                        } label: {
                            Text("+ 단계 추가").font(.callout).foregroundStyle(PlanInk.tertiary)
                                .frame(maxWidth: .infinity, minHeight: DarvisTarget.minimum)
                                .overlay(RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius).strokeBorder(PlanInk.edge, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(busy || plan.steps.count >= WorkPlan.maximumSteps)
                    }
                }.padding(.horizontal, inset).darvisPadding(.bottom, .compact)
            }
            footer
        }
        .foregroundStyle(PlanInk.primary)
        .tint(PlanInk.accent)
        .background(notch ? Color.clear : DarvisTheme.notchCanvas)
        .environment(\.colorScheme, .dark)
        .interactiveDismissDisabled(model.isSendingWorkPlan)
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Button { model.closeWorkPlan() } label: {
                Image(systemName: "chevron.left").font(.body.weight(.semibold)).foregroundStyle(PlanInk.secondary)
                    .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("대화로 돌아가기").disabled(model.isSendingWorkPlan)
            Text("작업 묶음").font(.headline.weight(.medium))
            Spacer(minLength: 8)
        }
        .padding(.leading, inset - 12).padding(.trailing, inset).padding(.top, notch ? 0 : DarvisSpace.regular.value)
    }

    private var goal: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                TextField("", text: $model.workPlanGoal, prompt: Text("끝내고 싶은 일").foregroundStyle(PlanInk.tertiary),
                          axis: .vertical)
                    .textFieldStyle(.plain).font(.callout).lineLimit(1...3)
                    .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .regular)
                    .frame(minHeight: DarvisTarget.minimum, alignment: .leading)
                    .background(PlanInk.field, in: RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius))
                    .overlay(RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius).strokeBorder(PlanInk.edge))
                    .disabled(busy)
                    .accessibilityLabel("끝내고 싶은 일")
                Button { model.prepareWorkPlan() } label: {
                    Text(model.workPlanDraft == nil ? "나누기" : "다시 나누기").font(.callout)
                        .frame(width: 96, height: DarvisTarget.minimum)
                        .background(PlanInk.field, in: RoundedRectangle(cornerRadius: DarvisRadius.field.value))
                        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value).strokeBorder(PlanInk.edge))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy || !model.isConnected || model.workPlanGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if model.isPreparingWorkPlan {
                HStack(spacing: DarvisSpace.compact.value) {
                    ProgressView().controlSize(.small)
                    Text("단계 나누는 중…").font(.callout).foregroundStyle(PlanInk.secondary)
                }.frame(minHeight: 28)
            } else if model.workPlanDraft == nil {
                Button("직접 작성") {
                    model.workPlanDraft = WorkPlan(goal: model.workPlanGoal, steps: [.init(id: 1, title: "초안 작성", kind: .draft, instruction: model.workPlanGoal)])
                    expandedStep = 1
                }
                .buttonStyle(.plain).font(.callout).foregroundStyle(PlanInk.secondary)
                .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle()).disabled(busy)
            }
            if let error = model.workPlanError {
                Text(verbatim: error).font(.callout).foregroundStyle(PlanInk.error).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, inset).darvisPadding(.top, .tight).darvisPadding(.bottom, .regular)
    }

    private func row(_ step: WorkStep) -> some View {
        Button { withAnimation(.easeOut(duration: 0.18)) { expandedStep = step.id } } label: {
            HStack(spacing: DarvisSpace.regular.value) {
                badge(step.id, selected: false)
                Text(verbatim: step.title).font(.callout).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(caption(step)).font(.caption).lineLimit(1)
                    .foregroundStyle(step.kind == .unsupported ? PlanInk.warning : PlanInk.tertiary)
            }
            .darvisPadding(.horizontal, .regular).frame(height: DarvisTarget.minimum)
            .background(PlanInk.field, in: RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(step.id)단계 \(step.title), \(caption(step))")
        .accessibilityHint("눌러서 고치기")
    }

    private func caption(_ step: WorkStep) -> String {
        [WorkPlanWording.kind(step), WorkPlanWording.waits(step.dependencies, "끝나면")].compactMap { $0 }.joined(separator: " · ")
    }

    private func badge(_ id: Int, selected: Bool) -> some View {
        Text("\(id)").font(.caption.weight(selected ? .medium : .regular)).monospacedDigit()
            .foregroundStyle(selected ? PlanInk.onAccent : PlanInk.secondary)
            .frame(width: 22, height: 22)
            .background(selected ? PlanInk.accent : PlanInk.badge, in: Circle())
            .accessibilityHidden(true)
    }

    private func editor(_ index: Int, _ step: WorkStep, _ plan: WorkPlan) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack(spacing: DarvisSpace.regular.value) {
                badge(step.id, selected: true)
                TextField("", text: field(index, \.title), prompt: Text("단계 이름").foregroundStyle(PlanInk.tertiary))
                    .textFieldStyle(.plain).font(.callout).accessibilityLabel("단계 이름")
                if let waits = WorkPlanWording.waits(step.dependencies, "끝나면") {
                    Text(waits).font(.caption).foregroundStyle(PlanInk.tertiary).lineLimit(1)
                }
                Button { withAnimation(.easeOut(duration: 0.18)) { expandedStep = nil } } label: {
                    Image(systemName: "chevron.up").font(.caption.weight(.semibold)).foregroundStyle(PlanInk.tertiary)
                        .frame(minWidth: DarvisTarget.minimum, minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("접기")
            }
            ViewThatFits(in: .horizontal) {
                kindChips(index, step)
                ScrollView(.horizontal, showsIndicators: false) { kindChips(index, step) }
            }
            TextField("", text: field(index, \.instruction),
                      prompt: Text(step.kind == .readPage ? "공개 https 주소" : "할 일").foregroundStyle(PlanInk.tertiary), axis: .vertical)
                .textFieldStyle(.plain).font(.callout).foregroundStyle(PlanInk.secondary).lineLimit(2...5)
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                .background(PlanInk.well, in: RoundedRectangle(cornerRadius: DarvisRadius.control.value))
                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value).strokeBorder(PlanInk.edge))
                .accessibilityLabel("할 일")
            if step.kind == .unsupported {
                Text("실행 안 됨 · 앱 연결 확인").font(.caption).foregroundStyle(PlanInk.warning)
            }
            if step.kind == .coding { codingFields(index, step) }
            HStack(spacing: DarvisSpace.compact.value) {
                let others = plan.steps.filter { $0.id != step.id }
                if !others.isEmpty {
                    Text("기다릴 단계").font(.caption).foregroundStyle(PlanInk.tertiary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: DarvisSpace.compact.value) {
                            ForEach(others) { other in
                                let on = step.dependencies.contains(other.id)
                                Button { toggleDependency(index, other.id) } label: {
                                    HStack(spacing: DarvisSpace.tight.value) {
                                        Text("\(other.id)").monospacedDigit()
                                        if on { Image(systemName: "checkmark") }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(on ? PlanInk.primary : PlanInk.tertiary)
                                    .darvisPadding(.horizontal, .regular).frame(minWidth: 36, minHeight: 28)
                                    .background { PlanChipShape(fill: on ? PlanInk.edge : .clear, edge: on ? .clear : PlanInk.edge) }
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(other.id)단계 \(other.title) 끝날 때까지 기다리기")
                                .accessibilityValue(on ? "켜짐" : "꺼짐")
                            }
                        }
                    }
                } else { Spacer(minLength: 0) }
                Button("빼기") {
                    withAnimation(.easeOut(duration: 0.18)) {
                        model.workPlanDraft?.steps.removeAll { $0.id == step.id }
                        for other in model.workPlanDraft?.steps.indices ?? 0..<0 { model.workPlanDraft?.steps[other].dependencies.removeAll { $0 == step.id } }
                        expandedStep = nil
                    }
                }
                .buttonStyle(.plain).font(.caption).foregroundStyle(PlanInk.tertiary)
                .frame(minWidth: DarvisTarget.minimum, minHeight: 32).contentShape(Rectangle())
                .accessibilityLabel("\(step.id)단계 빼기")
            }
        }
        .darvisPadding(.horizontal, .regular).darvisPadding(.top, .regular).darvisPadding(.bottom, .regular)
        .background(PlanInk.open, in: RoundedRectangle(cornerRadius: DarvisRadius.field.value))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value).strokeBorder(PlanInk.edge))
        .disabled(busy)
    }

    private func kindChips(_ index: Int, _ step: WorkStep) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            ForEach(Self.runnable, id: \.self) { kind in
                chip(kind == .readPage ? "읽기" : kind.shortTitle, selected: step.kind == kind) { setKind(index, kind) }
            }
            Menu {
                ForEach(Self.rare, id: \.self) { kind in
                    Button { setKind(index, kind) } label: {
                        Label(kind.title, systemImage: step.kind == kind ? "checkmark" : "circle")
                    }
                }
            } label: {
                chipLabel(Self.rare.contains(step.kind) ? step.kind.shortTitle : "더보기", selected: Self.rare.contains(step.kind), menu: true)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            if step.kind == .unsupported { chipLabel(step.kind.shortTitle, selected: true, warning: true) }
        }
    }

    private func codingFields(_ index: Int, _ step: WorkStep) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text("에이전트").font(.caption).foregroundStyle(PlanInk.tertiary)
                ForEach(CodingAgent.allCases) { agent in
                    chip(agent.title, selected: step.agent == agent) {
                        guard model.workPlanDraft?.steps.indices.contains(index) == true else { return }
                        model.workPlanDraft?.steps[index].agent = agent
                    }
                    .accessibilityLabel("\(agent.title)로 실행")
                }
            }
            let folder = model.projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if folder.isEmpty {
                Text("프로젝트 폴더 없음 · 입력창에서 폴더 고르기").font(.caption).foregroundStyle(PlanInk.warning)
            } else {
                Text("폴더: " + WorkPlanWording.folder(folder)).font(.caption).foregroundStyle(PlanInk.tertiary)
                    .lineLimit(1).truncationMode(.middle).help(folder)
            }
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(title, selected: selected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chipLabel(_ title: String, selected: Bool, warning: Bool = false, menu: Bool = false) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Text(title)
            if menu { Image(systemName: "chevron.down").imageScale(.small) }
        }
        .font(.caption.weight(selected ? .medium : .regular))
        .foregroundStyle(warning ? PlanInk.onAccent : selected ? PlanInk.onAccent : PlanInk.secondary)
        .darvisPadding(.horizontal, .regular).frame(height: 30)
        .background { PlanChipShape(fill: warning ? PlanInk.warning : selected ? PlanInk.accent : .clear,
                                    edge: selected || warning ? .clear : PlanInk.edge) }
        .contentShape(Capsule())
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: DarvisSpace.tight.value) {
            if let plan = model.workPlanDraft {
                Button { model.startWorkPlan() } label: {
                    Text(model.isSendingWorkPlan ? "시작 확인 중…" : "\(plan.steps.count)단계 시작")
                        .font(.body.weight(.medium)).foregroundStyle(PlanInk.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(PlanInk.accent.opacity(busy || !model.isConnected || plan.steps.isEmpty ? DarvisOpacity.disabled.value : 1), in: RoundedRectangle(cornerRadius: DarvisRadius.card.value))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(busy || !model.isConnected || plan.steps.isEmpty)
            }
            if model.workPlanSuggested && (model.workPlanDraft != nil || model.workPlanError != nil) {
                Button("대화로 답") { model.answerWorkPlanInConversation() }
                    .buttonStyle(.plain).font(.callout).foregroundStyle(PlanInk.secondary)
                    .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                    .disabled(model.isSendingWorkPlan)
            }
        }
        .padding(.horizontal, inset).darvisPadding(.top, .compact).padding(.bottom, notch ? DarvisSpace.regular.value : DarvisSpace.loose.value)
    }

    private func setKind(_ index: Int, _ kind: WorkStepKind) {
        guard model.workPlanDraft?.steps.indices.contains(index) == true else { return }
        model.workPlanDraft?.steps[index].kind = kind
        if kind == .coding { if model.workPlanDraft?.steps[index].agent == nil { model.workPlanDraft?.steps[index].agent = model.workPlanCodingAgent } }
        else { model.workPlanDraft?.steps[index].agent = nil }
    }
    private func toggleDependency(_ index: Int, _ id: Int) {
        guard var draft = model.workPlanDraft, draft.steps.indices.contains(index) else { return }
        if draft.steps[index].dependencies.contains(id) { draft.steps[index].dependencies.removeAll { $0 == id } }
        else { draft.steps[index].dependencies.append(id) }
        model.workPlanDraft = draft
    }
    private func field(_ index: Int, _ key: WritableKeyPath<WorkStep, String>) -> Binding<String> {
        Binding(get: { model.workPlanDraft?.steps[safe: index]?[keyPath: key] ?? "" }, set: {
            guard model.workPlanDraft?.steps.indices.contains(index) == true else { return }
            model.workPlanDraft?.steps[index][keyPath: key] = $0
        })
    }
}

private struct PlanChipShape: View {
    var fill: Color
    var edge: Color
    var body: some View {
        GeometryReader { proxy in
            let shape = Capsule(style: .circular)
            shape.fill(fill).overlay(shape.inset(by: 0.5).stroke(edge, lineWidth: 1))
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private struct WorkStepSpinner: View {
    var reduced: Bool
    @State private var spinning = false
    var body: some View {
        Circle().trim(from: 0, to: 0.75)
            .stroke(style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            .frame(width: 15, height: 15)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(reduced ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = !reduced }
            .onChange(of: reduced) { _, value in spinning = !value }
    }
}

package struct WorkPlanCard: View {
    let task: TaskRecord
    @Bindable var model: DarvisViewModel
    @State private var openResults: Set<Int> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    @Environment(\.colorScheme) private var colorScheme
    package init(task: TaskRecord, model: DarvisViewModel) { self.task = task; self.model = model }
    private var attention: Color { DarvisTheme.attention(for: colorScheme) }
    package var body: some View {
        if let state = task.workPlan {
            VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
                HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.regular.value) {
                    Text(verbatim: state.plan.goal).font(.headline).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityValue("진행 \(state.completedCount) / \(state.plan.steps.count). \(state.progress)")
                }
                if let folder = state.plan.projectPath {
                    Text("코딩 폴더: " + WorkPlanWording.folder(folder)).font(.caption).foregroundStyle(.darvisSecondary)
                        .lineLimit(1).truncationMode(.middle).help(folder)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(state.plan.steps.enumerated()), id: \.element.id) { index, step in
                        if let result = state.results.first(where: { $0.id == step.id }) {
                            if index > 0 { Divider() }
                            stepRow(step, result)
                        }
                    }
                }
                if let error = task.error { Text(verbatim: error).font(.callout).foregroundStyle(.darvisSecondary) }
                if let approval = task.pendingApproval, task.status == .awaitingApproval {
                    CodexApprovalForm(request: approval, conversation: true,
                                      isEnabled: model.reachesMac && !model.isBusy,
                                      isSubmitting: model.decidingTaskID == task.id,
                                      onDecision: { model.decideApproval(task: task, decision: $0, wholeDraft: true) })
                        .id(DarvisConversationView.decisionAnchor(task.id))
                }
                if !task.status.isTerminal {
                    HStack {
                        Spacer()
                        Button(role: .destructive) { model.cancel(task: task) } label: {
                            Text("멈추기").font(.callout).foregroundStyle(.darvisSecondary)
                                .darvisPadding(.horizontal, .roomy).frame(height: 36)
                                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value).strokeBorder(DarvisTheme.fieldEdge))
                                .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("작업 묶음 멈추기")
                        .disabled(!model.reachesMac || task.status == .cancelling)
                    }
                }
                if [.failed, .cancelled, .unknown].contains(task.status) {
                    Button(model.recoveringTaskID == task.id ? "확인 중…" : "이어하기") { model.resumeWorkPlan(task: task) }
                        .help("남은 단계만 다시 · 고친 파일은 그대로 · 앱 조작은 다시 확인")
                        .accessibilityHint("남은 단계만 다시 · 고친 파일은 그대로 · 앱 조작은 다시 확인")
                        .frame(minHeight: DarvisTarget.minimum).disabled(!model.reachesMac || model.recoveringTaskID != nil)
                }
            }
            .darvisPadding(.roomy)
            .background(DarvisTheme.fieldFill, in: RoundedRectangle(cornerRadius: DarvisRadius.card.value))
            .darvisPadding(.vertical, .compact)
        }
    }

    @ViewBuilder private func stepRow(_ step: WorkStep, _ result: WorkStepResult) -> some View {
        let open = openResults.contains(step.id)
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.regular.value) {
                symbol(result.status).frame(width: 18, height: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(verbatim: step.title).font(.callout)
                    subtitle(step, result)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityValue(result.status.title)
                if !result.output.isEmpty {
                    Button {
                        if open { openResults.remove(step.id) } else { openResults.insert(step.id) }
                    } label: {
                        Text(open ? "결과 접기" : "결과 보기").font(.caption).foregroundStyle(.darvisSecondary)
                            .frame(minHeight: DarvisTarget.minimum).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(open ? "\(step.title) 결과 접기" : "\(step.title) 결과 보기")
                }
            }
            .frame(minHeight: DarvisTarget.minimum)
            .opacity(result.status == .queued ? 0.55 : 1)
            if open { Text(verbatim: result.output).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            if let error = result.error { Text(verbatim: error).font(.callout).foregroundStyle(.darvisSecondary).textSelection(.enabled) }
            if let check = result.draftCheck {
                if open {
                    Text("검사: " + check.requirements.summary + " · 수정 \(check.repairs)회"
                         + (check.groundingPassed.map { $0 ? " · 근거 대조 완료" : " · 화면 근거 확인 필요" } ?? ""))
                        .font(.caption).foregroundStyle(.darvisSecondary)
                } else if check.groundingPassed == false {
                    Text("화면 근거 확인 필요").font(.caption).foregroundStyle(attention)
                }
            }
            if let evidence = result.screenEvidence {
                DisclosureGroup("읽은 화면과 근거 · \(evidence.viewports)개 화면") {
                    Text(evidence.complete ? evidence.scopeDescription : "미완료: " + (evidence.issue ?? "확인 필요")).font(.caption)
                    ForEach(evidence.regions) { region in
                        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                            Text("[\(region.id)] 화면 \(region.viewport)").font(.caption).foregroundStyle(.darvisSecondary)
                            Text(verbatim: region.text).font(.callout).textSelection(.enabled)
                            #if os(macOS)
                            if evidence.frames.indices.contains(region.viewport - 1), FileManager.default.fileExists(atPath: evidence.frames[region.viewport - 1].path) {
                                Link("근거 열기", destination: URL(fileURLWithPath: evidence.frames[region.viewport - 1].path))
                            }
                            #endif
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.caption).darvisPadding(.vertical, .compact).contentShape(Rectangle())
            }
            if let artifact = result.artifact {
                Text("저장 파일: " + artifact.path).font(.caption).foregroundStyle(.darvisSecondary).textSelection(.enabled)
            }
        }
        .darvisPadding(.vertical, .tight)
    }

    @ViewBuilder private func subtitle(_ step: WorkStep, _ result: WorkStepResult) -> some View {
        switch result.status {
        case .running:
            if let started = result.startedAt {
                (Text([step.kind == .coding ? step.agent?.title : nil, step.kind.runningTitle].compactMap { $0 }.joined(separator: " · ") + " · ") + Text(started, style: .timer)).font(.caption).foregroundStyle(.darvisSecondary).monospacedDigit()
            } else { Text(step.kind.runningTitle).font(.caption).foregroundStyle(.darvisSecondary) }
        case .queued:
            Text(WorkPlanWording.waits(step.dependencies, "다음") ?? WorkPlanWording.kind(step)).font(.caption).foregroundStyle(.darvisSecondary)
        case .completed:
            EmptyView()
        case .failed, .blocked, .unknown, .cancelled:
            Text(result.status.title).font(.caption).foregroundStyle(.darvisSecondary)
        }
    }

    @ViewBuilder private func symbol(_ status: WorkStepStatus) -> some View {
        switch status {
        case .queued: Image(systemName: "circle").foregroundStyle(.darvisTertiary)
        case .running: WorkStepSpinner(reduced: reduceMotion || forcedReduceMotion).foregroundStyle(.primary)
        case .completed: Image(systemName: "checkmark.circle").foregroundStyle(.primary)
        case .failed, .blocked, .unknown: Image(systemName: "exclamationmark.circle").foregroundStyle(attention)
        case .cancelled: Image(systemName: "stop.circle").foregroundStyle(.darvisSecondary)
        }
    }

}
