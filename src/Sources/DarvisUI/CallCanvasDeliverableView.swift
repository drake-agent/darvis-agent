#if os(macOS)
import SwiftUI
import DarvisCore

extension CallWindowState {
    package func setCanvasViewMode(_ mode: CanvasViewMode) {
        guard canvasViewMode != mode else { return }
        canvasViewMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: CanvasViewMode.settingKey)
    }
}

package enum CanvasDeliverableLayout {
    package static let cardWidth: CGFloat = CallCanvasNodeMetrics.nodeWidth
    package static let cardHeight: CGFloat = 112 // design-ok:
    package static let expandedHeight: CGFloat = 256 // design-ok:
    package static let columns = 2

    package struct DeskResult {
        package let frames: [String: CGRect]
        package let aliases: [String: String]
        package let column: CGFloat
        package let columnWidth: CGFloat
        package let bottom: CGFloat
    }

    package static func cardKey(for deliverable: CanvasDeliverable) -> String {
        CanvasGraph.agentID(deliverable.id)
    }

    package static func height(for deliverable: CanvasDeliverable, expandedIDs: Set<UUID> = []) -> CGFloat {
        expandedIDs.contains(deliverable.id) ? expandedHeight : cardHeight
    }

    package static func frames(_ deliverables: [CanvasDeliverable], origin: CGPoint, expandedIDs: Set<UUID> = [])
        -> (frames: [String: CGRect], aliases: [String: String], right: CGFloat, bottom: CGFloat) {
        var frames: [String: CGRect] = [:]
        var aliases: [String: String] = [:]
        var maxRight = origin.x
        var maxBottom = origin.y
        var rowY = origin.y
        var index = 0
        while index < deliverables.count {
            let rowEnd = min(index + columns, deliverables.count)
            var rowHeight = cardHeight
            for i in index..<rowEnd {
                rowHeight = max(rowHeight, height(for: deliverables[i], expandedIDs: expandedIDs))
            }
            for i in index..<rowEnd {
                let item = deliverables[i]
                let col = i - index
                let x = origin.x + CGFloat(col) * (cardWidth + CallCanvasNodeMetrics.columnGap)
                let h = height(for: item, expandedIDs: expandedIDs)
                let rect = CGRect(x: x, y: rowY, width: cardWidth, height: h)
                let rootKey = cardKey(for: item)
                frames[rootKey] = rect
                aliases[rootKey] = rootKey
                for tid in item.taskIDs {
                    let memberKey = CanvasGraph.agentID(tid)
                    frames[memberKey] = rect
                    aliases[memberKey] = rootKey
                }
                maxRight = max(maxRight, rect.maxX)
                maxBottom = max(maxBottom, rect.maxY)
            }
            rowY += rowHeight + CallCanvasNodeMetrics.rowGap
            index = rowEnd
        }
        return (frames, aliases, maxRight, maxBottom)
    }

    package static func deskFrames(cards: [CallCanvasCard], deliverables: [CanvasDeliverable], pages: [LivePage],
                                   compares: [CompareRun], lead: CGFloat = 0, expandedIDs: Set<UUID> = []) -> DeskResult {
        let origin = CGPoint(x: CallCanvasMetrics.origin.x + lead, y: CallCanvasMetrics.origin.y)
        var map: [String: CGRect] = [:]
        for (index, card) in cards.enumerated() {
            map[CanvasGraph.turnID(card)] = CGRect(x: origin.x + CGFloat(index) * CallCanvasMetrics.cardStep, y: origin.y,
                                                   width: CallCanvasMetrics.cardWidth, height: CallCanvasNodeMetrics.turnHeight)
        }
        let column = CanvasLayout.column(cards: cards, showsWork: false, lead: lead)
        let desk = Self.frames(deliverables, origin: CGPoint(x: column, y: origin.y), expandedIDs: expandedIDs)
        map.merge(desk.frames) { _, d in d }
        let deskWidth = deliverables.isEmpty ? 0 : max(0, desk.right - column)
        var blockY = deliverables.isEmpty ? origin.y : desk.bottom + CallCanvasNodeMetrics.rowGap
        for run in compares {
            map[CanvasCompare.questionID(run)] = CGRect(origin: CGPoint(x: column, y: blockY), size: CanvasCompareMetrics.question)
            let answerX = column + CanvasCompareMetrics.question.width + CallCanvasNodeMetrics.columnGap
            for (index, entry) in run.entries.enumerated() {
                let y = blockY + CGFloat(index) * (CanvasCompareMetrics.answer.height + CallCanvasNodeMetrics.rowGap)
                map[CanvasCompare.answerID(entry)] = CGRect(origin: CGPoint(x: answerX, y: y), size: CanvasCompareMetrics.answer)
            }
            blockY += CanvasCompare.blockSize(run).height + CallCanvasNodeMetrics.rowGap * 2
        }
        let columnWidth = max(deskWidth, compares.map { CanvasCompare.blockSize($0).width }.max() ?? 0)
        let pageX = column + (columnWidth == 0 ? 0 : columnWidth + CallCanvasNodeMetrics.columnGap)
        for (index, page) in pages.enumerated() {
            let y = origin.y + CGFloat(index) * (CallCanvasNodeMetrics.pageSize.height + CallCanvasNodeMetrics.rowGap)
            map[CanvasGraph.pageID(page)] = CGRect(origin: CGPoint(x: pageX, y: y), size: CallCanvasNodeMetrics.pageSize)
        }
        return DeskResult(frames: map, aliases: desk.aliases, column: column, columnWidth: columnWidth, bottom: max(desk.bottom, blockY))
    }
}

package struct CallCanvasDeliverableCard: View {
    let deliverable: CanvasDeliverable
    var expanded: Bool = false
    var model: DarvisViewModel? = nil
    var onToggleExpand: (() -> Void)? = nil
    var onOpenDetail: (() -> Void)? = nil

    @State private var showsTail = false

    package static func allowsInlineAccept(_ approval: CodexApprovalRequest) -> Bool {
        !approval.diffCut && !approval.acceptsOnlyWholeDraft && approval.irreversible == nil
    }

    private var stageTint: Color {
        switch deliverable.stage {
        case .needsDecision: return CallPalette.corona
        case .drafting: return CallPalette.run
        case .ready, .quietDone: return CallPalette.ok
        }
    }

    private var borderTint: Color {
        if expanded { return CallPalette.corona.opacity(DarvisOpacity.secondary.value) }
        switch deliverable.stage {
        case .needsDecision: return CallPalette.corona
        case .drafting: return CallPalette.run.opacity(DarvisOpacity.secondary.value)
        case .ready, .quietDone: return CallPalette.line
        }
    }

    private var focusTask: TaskRecord? {
        model?.tasks.first { $0.id == deliverable.focusTaskID }
    }

    private var canAct: Bool {
        guard let model else { return false }
        return model.reachesMac && !model.isBusy && !model.isListening
    }

    package var body: some View {
        let targetHeight = expanded ? CanvasDeliverableLayout.expandedHeight : CanvasDeliverableLayout.cardHeight
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            header
            Text(verbatim: deliverable.title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(CallPalette.star)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if expanded {
                expandedBody
            } else {
                Spacer(minLength: 0)
                Text(verbatim: deliverable.summary)
                    .font(.caption)
                    .foregroundStyle(CallPalette.silver)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .darvisPadding(.regular)
        .frame(width: CanvasDeliverableLayout.cardWidth, height: targetHeight, alignment: .topLeading)
        .background(CallPalette.panelOpaque)
        .darvisCorner(.field)
        .overlay(
            RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                .strokeBorder(borderTint, lineWidth: (deliverable.stage == .needsDecision || expanded) ? 1.5 : 1)
        )
        .opacity(deliverable.stage == .quietDone && !expanded ? DarvisOpacity.secondary.value : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(deliverable.stage.label) · \(deliverable.title)")
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle()
                .fill(stageTint)
                .frame(width: 8, height: 8) // design-ok:
                .accessibilityHidden(true)
            Text(verbatim: deliverable.stage.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(stageTint)
                .lineLimit(1)
            if let reason = deliverable.attentionReason, !reason.isEmpty {
                Text(verbatim: "· \(reason)")
                    .font(.caption)
                    .foregroundStyle(CallPalette.corona)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if expanded {
                if let onOpenDetail {
                    Button("자세히") { onOpenDetail() }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(CallPalette.silver)
                }
                if let onToggleExpand {
                    Button("접기") { onToggleExpand() }
                        .buttonStyle(.plain)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(CallPalette.star)
                }
            } else if deliverable.workerCount > 1 {
                Text(verbatim: "\(deliverable.workerCount)단계")
                    .font(.caption2)
                    .foregroundStyle(CallPalette.dim)
                    .lineLimit(1)
            } else if deliverable.outputCount > 0 {
                Text(verbatim: "결과 \(deliverable.outputCount)")
                    .font(.caption2)
                    .foregroundStyle(CallPalette.dim)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var expandedBody: some View {
        if !deliverable.changedPaths.isEmpty || deliverable.changedFiles > 0 {
            HStack(spacing: DarvisSpace.tight.value) {
                if !deliverable.changedPaths.isEmpty {
                    Text(verbatim: deliverable.changedPaths.joined(separator: ", "))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if deliverable.addedLines > 0 || deliverable.removedLines > 0 {
                    Text(verbatim: "+\(deliverable.addedLines) −\(deliverable.removedLines)")
                        .foregroundStyle(CallPalette.ok)
                }
            }
            .font(.caption2)
            .foregroundStyle(CallPalette.dim)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                if showsTail {
                    tailView
                } else {
                    if deliverable.previewLines.isEmpty {
                        Text(verbatim: deliverable.summary)
                            .font(.caption)
                            .foregroundStyle(CallPalette.silver)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(Array(deliverable.previewLines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line)
                                .font(.caption)
                                .foregroundStyle(CallPalette.silver)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    inPlaceActionBar
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if deliverable.steps.count > 1 {
            HStack {
                Button(showsTail ? "미리보기" : "실행 꼬리 \(deliverable.steps.count)") {
                    showsTail.toggle()
                }
                .buttonStyle(.plain)
                .font(.caption2.weight(.medium))
                .foregroundStyle(CallPalette.silver)
                Spacer(minLength: 0)
            }
        }
    }

    private var tailView: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
            ForEach(deliverable.steps) { step in
                HStack(spacing: DarvisSpace.tight.value) {
                    Circle()
                        .fill(step.isWaiting ? CallPalette.corona : step.isFailed ? CallPalette.red : step.isTerminal ? CallPalette.ok : CallPalette.run)
                        .frame(width: 6, height: 6) // design-ok:
                    Text(verbatim: step.title)
                        .font(.caption2)
                        .foregroundStyle(CallPalette.star)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(verbatim: step.statusTitle)
                        .font(.caption2)
                        .foregroundStyle(CallPalette.dim)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private var inPlaceActionBar: some View {
        if let model, let task = focusTask {
            if task.status == .awaitingInput, let request = task.pendingInput,
               let choices = NotchDecisionTray.inlineChoices(for: request) {
                let answering = model.answeringTaskID == task.id
                HStack(spacing: DarvisSpace.tight.value) {
                    ForEach(choices.options.prefix(3), id: \.label) { option in
                        Button {
                            model.answer(task: task, answers: [choices.questionID: option.label])
                        } label: {
                            Text(verbatim: option.label)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(CallPalette.star)
                                .darvisPadding(.horizontal, .compact)
                                .darvisPadding(.vertical, .tight)
                                .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(CallPalette.line))
                                .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
                        }
                        .buttonStyle(.darvisPress)
                        .disabled(!canAct || answering)
                    }
                }
            } else if task.status == .awaitingApproval, let approval = task.pendingApproval, DecisionTray.taskNeedsHuman(task) {
                let deciding = model.decidingTaskID == task.id
                HStack(spacing: DarvisSpace.tight.value) {
                    if Self.allowsInlineAccept(approval) {
                        Button {
                            model.decideApproval(task: task, decision: .accept, wholeDraft: false)
                        } label: {
                            HStack(spacing: DarvisSpace.tight.value) {
                                if deciding { ProgressView().controlSize(.mini).tint(CallPalette.onAccent) }
                                Text("허용")
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(CallPalette.onAccent)
                            .darvisPadding(.horizontal, .compact)
                            .darvisPadding(.vertical, .tight)
                            .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(CallPalette.corona))
                            .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
                        }
                        .buttonStyle(.darvisPress)
                        .disabled(!canAct || deciding)
                    } else if let onOpenDetail {
                        Button(action: onOpenDetail) {
                            Text("자세히")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(CallPalette.onAccent)
                                .darvisPadding(.horizontal, .compact)
                                .darvisPadding(.vertical, .tight)
                                .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(CallPalette.corona))
                                .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
                        }
                        .buttonStyle(.darvisPress)
                    }
                    Button {
                        model.decideApproval(task: task, decision: .decline, wholeDraft: false)
                    } label: {
                        Text("거절")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(CallPalette.silver)
                            .darvisPadding(.horizontal, .compact)
                            .darvisPadding(.vertical, .tight)
                            .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(CallPalette.line))
                            .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
                    }
                    .buttonStyle(.darvisPress)
                    .disabled(!canAct || deciding)
                }
            }
        }
    }
}

struct CallCanvasDecisionHUD: View {
    static let maxWidth: CGFloat = 256 // design-ok:

    let snapshot: DecisionTray.Snapshot
    let onFocusTask: (UUID) -> Void
    let onOpenExternal: (DecisionItem) -> Void

    @State private var expanded = false

    var body: some View {
        if snapshot.hasWaiting {
            VStack(alignment: .trailing, spacing: DarvisSpace.tight.value) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Circle()
                            .fill(CallPalette.corona)
                            .frame(width: 7, height: 7) // design-ok:
                            .accessibilityHidden(true)
                        Text(verbatim: "결재함 · \(snapshot.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(CallPalette.corona)
                        if !expanded, let front = snapshot.front {
                            Text(verbatim: front.deliverableTitle ?? front.title)
                                .font(.caption)
                                .foregroundStyle(CallPalette.star)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 120, alignment: .leading) // design-ok:
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(CallPalette.dim)
                    }
                    .darvisPadding(.horizontal, .regular)
                    .darvisPadding(.vertical, .compact)
                    .background(Capsule().fill(CallPalette.panelOpaque))
                    .overlay(Capsule().strokeBorder(CallPalette.corona.opacity(DarvisOpacity.disabled.value), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("결재함 \(snapshot.count)")

                if expanded {
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        ForEach(snapshot.items.prefix(5)) { item in
                            Button {
                                expanded = false
                                switch item.source {
                                case .taskApproval(let id), .taskInput(let id), .missionPerson(let id):
                                    onFocusTask(id)
                                default:
                                    onOpenExternal(item)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                                    HStack(spacing: DarvisSpace.tight.value) {
                                        Text(verbatim: item.badge)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(CallPalette.corona)
                                        if let deliverable = item.deliverableTitle, !deliverable.isEmpty {
                                            Text(verbatim: deliverable)
                                                .font(.caption2)
                                                .foregroundStyle(CallPalette.run)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    Text(verbatim: item.title)
                                        .font(.caption)
                                        .foregroundStyle(CallPalette.star)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .darvisPadding(.horizontal, .compact)
                                .darvisPadding(.vertical, .tight)
                                .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(CallPalette.line))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .darvisPadding(.compact)
                    .frame(width: Self.maxWidth, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
                    .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line, lineWidth: 1))
                    .transition(.opacity)
                }
            }
        }
    }
}
#endif
