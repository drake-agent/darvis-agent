#if os(macOS)
import SwiftUI
import DarvisCore

package struct CallCanvasAsk: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let target: CanvasDetailTarget
    package let asker: String
    package let subject: String
    package let status: TaskStatus
    package let at: Date
    package let node: Date
    package let nodeID: String

    package var chip: String { "\(asker) 물어요 · \(subject)" }

    package static let shownChips = 2

    package static func isAsking(_ status: TaskStatus) -> Bool { status == .awaitingApproval || status == .awaitingInput }

    package static func asks(cards: [CallCanvasCard], agents: [CallCanvasAgent], tasks: [TaskRecord], compares: [CompareRun] = [],
                             waited: [UUID: Date] = [:]) -> [CallCanvasAsk] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let answers = Dictionary(compares.flatMap { $0.entries.map { ($0.taskID, CanvasCompare.answerID($0)) } }, uniquingKeysWith: { first, _ in first })
        func since(_ record: TaskRecord) -> Date {
            let item = record.status == .awaitingApproval ? record.pendingApproval?.id : record.pendingInput?.id
            return item.flatMap { waited[$0] } ?? record.updatedAt
        }
        var seen = Set<UUID>(), asks: [CallCanvasAsk] = []
        for card in cards where isAsking(card.status) {
            guard let id = card.task, let record = byID[id], isAsking(record.status), seen.insert(id).inserted else { continue }
            asks.append(CallCanvasAsk(id: id, target: .turn(card.id), asker: "Darvis", subject: subject(record), status: record.status,
                                      at: since(record), node: card.at, nodeID: CanvasGraph.turnID(card)))
        }
        for agent in agents where isAsking(agent.status) {
            guard let record = byID[agent.id], isAsking(record.status), seen.insert(agent.id).inserted else { continue }
            asks.append(CallCanvasAsk(id: agent.id, target: .agent(agent.id), asker: agent.worker ?? agent.agent.title,
                                      subject: subject(record), status: record.status, at: since(record), node: agent.at,
                                      nodeID: answers[agent.id] ?? CanvasGraph.agentID(agent.id)))
        }
        return asks.sorted { ($0.at, $0.node, $0.id.uuidString) < ($1.at, $1.node, $1.id.uuidString) }
    }

    package static func record(for target: CanvasDetailTarget, tasks: [TaskRecord]) -> TaskRecord? {
        let record: TaskRecord?
        switch target {
        case .agent(let id): record = tasks.first { $0.id == id }
        case .turn(let id):
            record = tasks.first { task in
                task.kind == .conversation
                    && (task.id == id || task.messages.last(where: { $0.role == .user })?.id == id)
            }
        case .page: record = nil
        }
        return record.flatMap { isAsking($0.status) ? $0 : nil }
    }

    package static func chips(_ asks: [CallCanvasAsk]) -> (shown: [CallCanvasAsk], more: Int) {
        (Array(asks.prefix(shownChips)), max(0, asks.count - shownChips))
    }

    package static func moreText(_ count: Int) -> String { "외 \(count)" }

    package static func subject(_ record: TaskRecord) -> String {
        let title: String?
        switch record.status {
        case .awaitingApproval: title = record.pendingApproval.flatMap { approvalTitle($0, conversation: record.kind == .conversation) }
        case .awaitingInput: title = record.pendingInput.flatMap(questionTitle)
        default: title = nil
        }
        guard let title, !title.isEmpty else { return record.status.title }
        return CallCanvasCard.short(title)
    }

    static func approvalTitle(_ approval: CodexApprovalRequest, conversation: Bool) -> String? {
        if let command = firstLine(approval.command) {
            if conversation, let colon = command.firstIndex(of: ":") {
                let verb = command[..<colon].trimmingCharacters(in: .whitespaces)
                if !verb.isEmpty { return verb }
            }
            return command
        }
        guard let file = approval.files.first?.path, !file.isEmpty else { return nil }
        return (file as NSString).lastPathComponent
    }

    static func questionTitle(_ input: CodexInputRequest) -> String? {
        guard let first = input.questions.first else { return nil }
        return firstLine(first.header) ?? firstLine(first.question)
    }

    private static func firstLine(_ text: String?) -> String? {
        let line = text?.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
        return line?.isEmpty == false ? line : nil
    }
}

extension CanvasDetail {
    package struct Ask: Equatable, Sendable {
        package enum Item: Equatable, Sendable {
            case approval(CodexApprovalRequest)
            case question(CodexInputRequest)
            case none
        }
        package let record: TaskRecord
        package let item: Item
        package let steps: [Step]

        package static func of(_ record: TaskRecord?, turn: Bool) -> Ask? {
            guard let record, CallCanvasAsk.isAsking(record.status) else { return nil }
            let item: Item
            switch record.status {
            case .awaitingApproval: item = record.pendingApproval.map(Item.approval) ?? .none
            default: item = record.pendingInput.map(Item.question) ?? .none
            }
            let steps = turn ? (record.conversationSteps ?? []).map { step in
                Step(text: step.target.isEmpty ? step.verb : "\(step.verb) · \(step.target)",
                     state: step.state == .running ? .running : step.state == .failed ? .failed : .done)
            } : []
            return Ask(record: record, item: item, steps: steps)
        }
    }
}

enum CallCanvasAskMetrics {
    static let face: CGFloat = 28
    static let chipRow: CGFloat = 22
    static func height(asks: Int) -> CGFloat {
        let chips = CGFloat(max(1, min(asks, CallCanvasAsk.shownChips)))
        return CallCanvasNodeMetrics.inset * 2 + face + DarvisSpace.compact.value + chipRow * chips + DarvisSpace.tight.value * (chips - 1)
    }
    static let height: CGFloat = height(asks: CallCanvasAsk.shownChips)
    static let band: CGFloat = height + CallCanvasNodeMetrics.rowGap
    static let dash: [CGFloat] = [5, 4]
}

struct CallCanvasMyNode: View {
    let asks: [CallCanvasAsk]
    let initial: String
    var onOpen: ((CanvasDetailTarget) -> Void)?

    var body: some View {
        let chips = CallCanvasAsk.chips(asks)
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(initial).font(.caption.weight(.bold)).foregroundStyle(CallPalette.onAccent)
                    .frame(width: CallCanvasAskMetrics.face, height: CallCanvasAskMetrics.face)
                    .background(Circle().fill(CallPalette.corona))
                    .accessibilityHidden(true)
                Text("나").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star)
                Spacer(minLength: 0)
                if chips.more > 0 {
                    Text(CallCanvasAsk.moreText(chips.more)).font(.caption2.weight(.semibold)).foregroundStyle(CallPalette.corona)
                }
            }
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(chips.shown) { ask in
                    Button { onOpen?(ask.target) } label: {
                        Text(ask.chip).font(.caption2.weight(.semibold)).foregroundStyle(CallPalette.corona).lineLimit(1)
                            .darvisPadding(.horizontal, .compact)
                            .frame(height: CallCanvasAskMetrics.chipRow)
                            .background(Capsule().fill(CallPalette.corona.opacity(0.14)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(ask.chip)
                }
            }
        }
        .darvisPadding(.regular)
        .frame(width: CallCanvasNodeMetrics.nodeWidth, height: CallCanvasAskMetrics.height(asks: asks.count), alignment: .topLeading)
        .background(CallPalette.panelOpaque)
        .darvisCorner(.field)
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.corona))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("나")
    }

    static var userInitial: String {
        NSFullUserName().trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "나"
    }
}

package enum CallCanvasAskPlace {
    package static var height: CGFloat { CallCanvasAskMetrics.height }
    package static var origin: CGPoint { CallCanvasMetrics.origin }

    package static func node(_ asks: [CallCanvasAsk], origin: CGPoint) -> CGPoint {
        CGPoint(x: origin.x, y: origin.y - CallCanvasNodeMetrics.rowGap - CallCanvasAskMetrics.height(asks: asks.count))
    }
}

struct CallCanvasAskLines: View {
    let asks: [CallCanvasAsk]
    let at: CGPoint
    let frames: [String: CGRect]

    var body: some View {
        Path { path in
            let from = CGPoint(x: at.x + CallCanvasNodeMetrics.nodeWidth / 2, y: at.y + CallCanvasAskMetrics.height(asks: asks.count))
            for ask in asks {
                guard let frame = frames[ask.nodeID] else { continue }
                let to = CGPoint(x: frame.midX, y: frame.minY)
                let bend = abs(to.y - from.y) / 2
                path.move(to: from)
                path.addCurve(to: to, control1: CGPoint(x: from.x, y: from.y + bend), control2: CGPoint(x: to.x, y: to.y - bend))
            }
        }
        .stroke(CallPalette.corona.opacity(0.8),
                style: StrokeStyle(lineWidth: CallCanvasNodeMetrics.edgeWidth, lineCap: .round, dash: CallCanvasAskMetrics.dash))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CallCanvasApprovalKeys: View {
    let model: DarvisViewModel
    let shown: ShownApproval?

    var body: some View {
        if let task = Self.task(shown, in: model.tasks), let approval = task.pendingApproval {
            ZStack {
                key(1) { model.decideApproval(task: task, decision: .accept) }
                if CallApproval.offersStanding(approval) { key(2) { model.decideApproval(task: task, decision: .acceptForSession) } }
                key(3) { model.decideApproval(task: task, decision: .decline) }
            }
            .buttonStyle(.plain)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
            .disabled(model.decidingTaskID != nil)
        }
    }

    static func task(_ shown: ShownApproval?, in tasks: [TaskRecord]) -> TaskRecord? {
        guard let shown else { return nil }
        return tasks.first { $0.id == shown.taskID && ShownApproval(pendingOf: $0) == shown }
    }

    private func key(_ number: Int, action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [])
    }
}

struct CallCanvasAskForm: View {
    let model: DarvisViewModel
    let ask: CanvasDetail.Ask

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            switch ask.item {
            case .approval(let approval):
                CodexApprovalForm(request: approval, conversation: ask.record.kind == .conversation, agent: ask.record.kind.codingAgent,
                                  isEnabled: model.decidingTaskID == nil, isSubmitting: model.decidingTaskID == ask.record.id,
                                  onDecision: { model.decideApproval(task: ask.record, decision: $0, wholeDraft: true) })
                    .id(approval.id)
            case .question(let input):
                CodexQuestionForm(model: model, taskID: ask.record.id, request: input, isEnabled: !model.isBusy,
                                  isSubmitting: model.answeringTaskID == ask.record.id,
                                  onAnswer: { model.answer(task: ask.record, answers: $0) })
                    .id(input.id)
            case .none:
                Text(ask.record.status.title).font(.callout).foregroundStyle(CallPalette.corona)
            }
            if !ask.steps.isEmpty {
                Text("단계").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.dim)
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    ForEach(Array(ask.steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                            Text(CallCanvasAgentNode.mark(step.state)).foregroundStyle(CallCanvasAgentNode.tint(step.state))
                            Text(step.text).foregroundStyle(step.state == .running ? CallPalette.star : CallPalette.silver)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(.caption, design: .monospaced))
            }
        }
    }
}
#endif
