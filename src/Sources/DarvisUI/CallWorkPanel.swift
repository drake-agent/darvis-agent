#if os(macOS)
import SwiftUI
import AppKit
import DarvisCore

extension CallLayout {
    package static func layout(for task: TaskRecord?) -> CallLayout {
        guard let task, task.kind == .conversation,
              !(task.conversationSteps ?? []).isEmpty || task.conversationPlan != nil else { return .call }
        let acted = (task.conversationSteps ?? []).contains { $0.usesScreen }
        return !task.status.isTerminal && acted ? .column : .work
    }

    package static func approvalLatchHolds(task: UUID, approval: UUID, listed: TaskRecord?) -> Bool {
        guard let listed, listed.id == task else { return false }
        return listed.status == .awaitingApproval && listed.pendingApproval?.id == approval
    }

    package static func showsFrame(for task: TaskRecord?) -> Bool {
        guard let task else { return false }
        return layout(for: task) == .column && task.status != .awaitingApproval
    }
}

package struct CallWorkPanel: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    @State private var handoffSource: CallJob?
    @State private var handoffText = ""
    @State private var handoffID = UUID()
    @Environment(\.callWorkInlineApproval) private var inlineApproval

    package init(model: DarvisViewModel, call: CallWindowState) { self.model = model; self.call = call }

    package static func showsApprovalCard(_ task: TaskRecord, inline: Bool) -> Bool {
        inline && task.status == .awaitingApproval && task.pendingApproval != nil
    }

    private var task: TaskRecord? {
        Self.turn(in: model.tasks, since: call.since, screenFirst: call.lite && call.layout == .column)
    }

    package static func turn(in tasks: [TaskRecord], since: Date, screenFirst: Bool = false) -> TaskRecord? {
        if screenFirst, let screen = CallLiteLadder.screenTurn(in: tasks, since: since) { return screen }
        return tasks.last { $0.kind == .conversation && $0.createdAt >= since
            && (!($0.conversationSteps ?? []).isEmpty || $0.conversationPlan != nil) }
    }

    package var body: some View {
        VStack(spacing: 0) {
            if let task {
                header(task).layoutPriority(1)
                Rectangle().fill(CallPalette.line).frame(height: 1)
                if let plan = task.conversationPlan, !plan.steps.isEmpty {
                    todo(plan)
                    Rectangle().fill(CallPalette.line).frame(height: 1)
                }
                log(task)
                    .frame(minHeight: 0, maxHeight: .infinity)
                    .layoutPriority(-1)
                if Self.showsApprovalCard(task, inline: inlineApproval), let approval = task.pendingApproval {
                    approvalCard(task, approval)
                        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(2)
                }
            } else {
                Spacer()
            }
            if !model.callJobs.jobs.isEmpty {
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    ForEach(model.callJobs.jobs) { job in
                        HStack(spacing: DarvisSpace.compact.value) {
                            Text("\(job.id)번").foregroundStyle(CallPalette.silver)
                            if let assignment = job.botAssignment {
                                Text(assignment.displayName).foregroundStyle(CallPalette.silver)
                                    .help(assignment.selectionReason)
                            }
                            Text(job.state.title).foregroundStyle(CallPalette.dim)
                            Text(job.summary ?? job.text)
                                .foregroundStyle(CallPalette.star)
                                .lineLimit(1)
                            if job.state == .done {
                                Button(job.lane == .coding ? "조사 맡기기" : "코딩 맡기기") {
                                    handoffText = ""
                                    handoffID = UUID()
                                    handoffSource = job
                                }
                                .buttonStyle(DasksPillButton(primary: false, small: true))
                            }
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .darvisPadding(.horizontal, .roomy)
                .darvisPadding(.vertical, .compact)
            }
            Rectangle().fill(CallPalette.line).frame(height: 1)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(CallPalette.panel)
        .popover(item: $handoffSource, arrowEdge: .leading) { source in
            VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
                Text("\(source.id)번 결과로 다른 담당에게 맡기기").font(.headline)
                Text(source.summary ?? source.text).lineLimit(3).foregroundStyle(.darvisSecondary)
                TextEditor(text: $handoffText).frame(minWidth: 420, minHeight: 120)
                    .accessibilityLabel("다른 담당에게 보낼 말")
                DecisionButtons(
                    links: [DecisionAction("닫기", shortcut: .cancelAction) { handoffSource = nil }],
                    primary: DecisionAction("맡기기", isEnabled: !handoffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        if model.requestSpecialist(from: source.id, opening: source.openingID,
                            to: source.lane == .coding ? .research : .coding, text: handoffText, requestID: handoffID) != nil {
                            handoffSource = nil
                        }
                    })
            }.darvisPadding(.loose).darvisCanvas().environment(\.colorScheme, .dark)
        }
    }

    private func header(_ task: TaskRecord) -> some View {
        let plan = task.conversationPlan
        let started = task.createdAt
        let end = task.status.isTerminal ? task.updatedAt : call.now()
        let elapsed = max(0, Int(end.timeIntervalSince(started)))
        let fraction = task.status == .completed ? 1 : (plan?.fraction ?? 0.1)
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(plan?.title ?? "화면 작업").font(.title3.weight(.medium)).foregroundStyle(CallPalette.star).lineLimit(1)
            HStack(spacing: DarvisSpace.regular.value) {
                if let line = plan?.progressLine, !line.isEmpty {
                    Text(task.status == .completed && plan?.done != plan?.steps.count ? line + " · 끝" : line)
                    Text("·")
                }
                Text(ElapsedClock.text(TimeInterval(elapsed))).monospacedDigit()
                    .help(task.answeredBy.map { AnswerSource.title($0.model) } ?? ModelPreferences.current.conversation.title)
            }
            .font(.callout).foregroundStyle(CallPalette.dim)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(CallPalette.star.opacity(0.08))
                    Capsule().fill(task.status == .completed ? CallPalette.ok : CallPalette.accent)
                        .frame(width: geometry.size.width * min(1, max(0.04, fraction)))
                }
            }
            .frame(height: 3).darvisPadding(.top, .compact)
        }
        .darvisPadding(.horizontal, .loose).darvisPadding(.top, .roomy).darvisPadding(.bottom, .regular)
        .accessibilityElement(children: .combine)
    }

    private func todo(_ plan: ConversationPlan) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(Array(ConversationPlan.shown(plan.steps, running: task.map { !$0.status.isTerminal } ?? false).enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                    Group {
                        switch item.status {
                        case .completed: Image(systemName: "checkmark").foregroundStyle(CallPalette.ok)
                        case .inProgress: Image(systemName: "circle.lefthalf.filled").foregroundStyle(CallPalette.run)
                        case .pending: Image(systemName: "circle").foregroundStyle(CallPalette.faint)
                        }
                    }
                    .frame(width: 14)
                    Text(item.text)
                        .foregroundStyle(item.status == .inProgress ? CallPalette.star : item.status == .completed ? CallPalette.dim : CallPalette.faint)
                        .lineLimit(1)
                }
                .font(.body)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.status == .completed ? StatusWord.done : item.status == .inProgress ? StatusWord.working : "남음"): \(item.text)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .darvisPadding(.horizontal, .loose).darvisPadding(.vertical, .regular)
    }

    @ViewBuilder private func log(_ task: TaskRecord) -> some View {
        let lines = VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if (task.conversationSteps ?? []).isEmpty, let say = task.result.flatMap({ AgentNarration.leading($0, count: 2, limit: 160) }) {
                Text(say).font(.body).foregroundStyle(CallPalette.silver)
            }
            ForEach(task.conversationSteps ?? []) { step in
                logLine(step).id(step.id)
            }
            if task.status == .completed, let result = task.result {
                resultCard(task, result).id("result")
            }
            Color.clear.frame(height: 1).id("bottom")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .darvisPadding(.horizontal, .loose).darvisPadding(.vertical, .regular)
        if call.drawsOffscreen {
            lines.frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottom).clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView { lines }.frame(minHeight: 0, maxHeight: .infinity)
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: task.conversationSteps?.count ?? 0) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: task.status) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private func logLine(_ step: ConversationStep) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Group {
                    switch step.state {
                    case .running: Image(systemName: "circle.lefthalf.filled").foregroundStyle(CallPalette.run)
                    case .done: Text("●").foregroundStyle(CallPalette.ok)
                    case .failed: Text("●").foregroundStyle(CallPalette.red)
                    }
                }
                .font(.callout)
                Text(step.target.isEmpty ? step.verb : "\(step.verb) · \(step.target)").foregroundStyle(CallPalette.star).lineLimit(1)
            }
            if let result = step.result, !result.isEmpty {
                Text(result).foregroundStyle(CallPalette.dim).lineLimit(2)
                    .darvisPadding(.leading, .regular)
                    .overlay(alignment: .leading) { Rectangle().fill(CallPalette.line).frame(width: 1) }
                    .darvisPadding(.leading, .tight)
            }
            if let data = step.thumbnail, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 150, maxHeight: 90)
                    .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).strokeBorder(CallPalette.line))
                    .darvisPadding(.leading, .loose).darvisPadding(.top, .tight)
                    .accessibilityLabel("Darvis가 본 화면")
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func approvalCard(_ task: TaskRecord, _ approval: CodexApprovalRequest) -> some View {
        let standing = CallApproval.offersStanding(approval)
        let app = approval.command.flatMap { CallWorkPanel.appName(in: $0) }
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(approval.command ?? "이 동작을 할까요?").font(.body).foregroundStyle(CallPalette.star).lineLimit(3)
            if let context = Self.approvalContext(approval) {
                Text(context).font(.callout).foregroundStyle(CallPalette.dim).lineLimit(1).darvisPadding(.bottom, .tight)
            }
            DecisionButtons(
                links: standing ? [DecisionAction(app.map { "이 작업 동안 \($0) 계속 허용" } ?? "이 작업 동안 계속 허용",
                                                  accessibilityLabel: "2번: " + (app.map { "이 작업 동안 \($0)의 이 버튼은 계속 허용" } ?? "이 작업 동안 같은 동작은 계속 허용"),
                                                  shortcut: Self.numberKey(2)) {
                    model.decideApproval(task: task, decision: .acceptForSession)
                }] : [],
                secondary: [DecisionAction("거절", accessibilityLabel: "3번: 거절", shortcut: Self.numberKey(3)) {
                    model.decideApproval(task: task, decision: .decline)
                }],
                primary: DecisionAction("허용", accessibilityLabel: "1번: 이번 한 번 허용", shortcut: Self.numberKey(1)) {
                    model.decideApproval(task: task, decision: .accept)
                })
            Text(SpokenApprovalGate.actionClass(approval) != nil ? SpokenApprovalGate.actionWordLine
                 : standing ? "말로 \u{201C}응 해줘\u{201D}·\u{201C}두 번째\u{201D}·\u{201C}아니 메모장에\u{201D} 해도 돼요 · 1분 동안 답이 없으면 하지 않아요"
                 : SpokenApprovalGate.bareYesLine + " · \u{201C}아니 메모장에\u{201D}도 가능")
                .font(.callout).foregroundStyle(CallPalette.dim).darvisPadding(.top, .tight)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.corona.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.corona.opacity(0.55)))
        .disabled(model.decidingTaskID != nil)
    }

    package static let defaultApprovalReason = "Darvis 대화에서 요청한 동작이에요." // copy:prompt

    package static func approvalContext(_ approval: CodexApprovalRequest) -> String? {
        var parts: [String] = []
        if let cwd = approval.cwd, !cwd.isEmpty, cwd != CallApproval.screenTarget { parts.append("대상 \(cwd)") }
        if let reason = approval.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty, reason != defaultApprovalReason {
            parts.append(reason)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    package static func appName(in command: String) -> String? {
        guard command.hasPrefix("앱 버튼 누르기:") else { return nil }
        let rest = command.dropFirst("앱 버튼 누르기:".count).trimmingCharacters(in: .whitespaces)
        return rest.components(separatedBy: " · ").first.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func numberKey(_ number: Int) -> KeyboardShortcut {
        KeyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [])
    }

    private func resultCard(_ task: TaskRecord, _ result: String) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("✓ \(task.conversationPlan?.title ?? StatusWord.done)").font(.body.weight(.medium)).foregroundStyle(CallPalette.star)
            Text(result).font(.callout).foregroundStyle(CallPalette.silver).lineLimit(6)
            HStack(spacing: DarvisSpace.compact.value) {
                Button {
                    Pasteboard.copy(result)
                } label: {
                    Text("답 복사").font(.callout).foregroundStyle(CallPalette.star)
                        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).strokeBorder(CallPalette.line))
                }
                .buttonStyle(.plain)
            }
            .darvisPadding(.top, .hairline)
        }
        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.ok.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.ok.opacity(0.45)))
    }

    private var footer: some View {
        HStack(spacing: DarvisSpace.roomy.value) {
            hint("esc", "멈춤")
            hint("⌃⌥S", "전부 멈춤")
            Spacer(minLength: 0)
        }
        .font(.callout).foregroundStyle(CallPalette.dim)
        .darvisPadding(.horizontal, .loose).darvisPadding(.vertical, .regular)
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Text(key).foregroundStyle(CallPalette.silver).darvisPadding(.horizontal, .tight)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value).fill(CallPalette.star.opacity(0.08)))
            Text(text)
        }
    }
}

private struct CallWorkInlineApprovalKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var callWorkInlineApproval: Bool {
        get { self[CallWorkInlineApprovalKey.self] }
        set { self[CallWorkInlineApprovalKey.self] = newValue }
    }
}

package struct CallScreenFrameView: View {
    package init() {}
    package var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                .strokeBorder(CallPalette.run.opacity(0.55), lineWidth: 2)
            HStack(spacing: DarvisSpace.compact.value) {
                Text("Darvis가 화면 쓰는 중 · 마우스를 움직이면 멈춤")
                Text("esc").darvisPadding(.horizontal, .compact).background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(CallPalette.star.opacity(0.12)))
            }
            .font(.callout).foregroundStyle(CallPalette.star)
            .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .compact)
            .background(Capsule().fill(CallPalette.panel))
            .overlay(Capsule().strokeBorder(CallPalette.run.opacity(0.5)))
            .darvisPadding(.top, .regular)
        }
        .allowsHitTesting(false)
        .accessibilityLabel("Darvis가 화면 쓰는 중, 마우스나 esc로 멈춤")
    }
}
#endif
