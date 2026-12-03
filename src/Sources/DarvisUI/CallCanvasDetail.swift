#if os(macOS)
import SwiftUI
import DarvisCore

package enum CanvasDetailTarget: Hashable, Sendable {
    case agent(UUID)
    case page(String)
    case turn(UUID)

    package var nodeID: String {
        switch self {
        case .agent(let id): return CanvasGraph.agentID(id)
        case .page(let id): return "page-\(id)"
        case .turn(let id): return "turn-\(id)"
        }
    }

    package init?(nodeID: String) {
        if nodeID.hasPrefix("agent-"), let id = UUID(uuidString: String(nodeID.dropFirst(6))) { self = .agent(id); return }
        if nodeID.hasPrefix("turn-"), let id = UUID(uuidString: String(nodeID.dropFirst(5))) { self = .turn(id); return }
        if nodeID.hasPrefix("page-"), nodeID.count > 5 { self = .page(String(nodeID.dropFirst(5))); return }
        return nil
    }
}

package enum CanvasClick {
    package static let threshold: CGFloat = 3

    package static func passes(_ translation: CGSize) -> Bool { hypot(translation.width, translation.height) >= threshold }

    package static func isClick(_ translation: CGSize, passed: Bool) -> Bool { !passed && !passes(translation) }
}

package struct CanvasDetail: Equatable, Sendable {
    package struct Step: Equatable, Sendable {
        package let text: String
        package let state: AgentStep.State
    }

    package struct Row: Equatable, Sendable {
        package let key: String
        package let value: String
        package init(key: String, value: String) { self.key = key; self.value = value }
    }

    package struct Job: Equatable, Sendable {
        package let text: String
        package let status: TaskStatus
        package init(text: String, status: TaskStatus) { self.text = text; self.status = status }
    }

    package enum Action: Equatable, Sendable {
        case openAgent(UUID)
        case retry(UUID)
        case openPage(String)
        case openConversation(UUID)

        package var title: String {
            switch self {
            case .openAgent, .openPage: return "열기"
            case .retry: return "다시 하기"
            case .openConversation: return "대화 열기"
            }
        }
    }

    package enum Content: Equatable, Sendable {
        case steps([Step], result: String?)
        case page(LivePage)
        case turn(said: String, answer: String?, jobs: [Job])
    }

    package enum Tile: Equatable, Sendable {
        case agent(CodingAgent, acp: Bool)
        case page
        case turn
    }

    package static let waitingAnswer = StatusWord.awaitingAnswer

    package let target: CanvasDetailTarget
    package let tile: Tile
    package let name: String
    package let subtitle: String?
    package let status: TaskStatus?
    package let section: String
    package let content: Content
    package let rail: [Row]
    package let footer: String
    package let actions: [Action]
    package var ask: Ask? = nil

    package static func make(_ target: CanvasDetailTarget, cards: [CallCanvasCard], agents: [CallCanvasAgent], pages: [LivePage],
                             tasks: [TaskRecord], edges: [CanvasEdge], compares: [CompareRun] = [], now: Date) -> CanvasDetail? {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        switch target {
        case .agent(let id):
            guard let agent = agents.first(where: { $0.id == id }), let task = byID[id] else { return nil }
            var detail = agentDetail(agent, task: task, now: now)
            detail.ask = .of(task, turn: false)
            return detail
        case .page(let id):
            guard let page = pages.first(where: { $0.id == id }) else { return nil }
            return pageDetail(page)
        case .turn(let id):
            guard let card = cards.first(where: { $0.id == id }) else { return nil }
            let record = card.task.flatMap { byID[$0] }
            var detail = turnDetail(card, record: record, byID: byID, edges: edges, compares: compares, now: now)
            if CallCanvasAsk.isAsking(card.status) { detail.ask = .of(record, turn: true) }
            return detail
        }
    }

    static func heldSteps(_ task: TaskRecord) -> [AgentStep] {
        let live = task.steps ?? [], log = task.stepLog ?? []
        return log.count > live.count ? log : live
    }

    private static func agentDetail(_ agent: CallCanvasAgent, task: TaskRecord, now: Date) -> CanvasDetail {
        let held = heldSteps(task)
        let steps = held.enumerated().map { offset, step in
            Step(text: CallCanvasAgent.lineText(step),
                 state: step.state ?? (offset == held.count - 1 && !task.status.isTerminal ? .running : .done))
        }
        let known = max(task.stepSummary?.count ?? 0, steps.count)
        let finished = steps.filter { $0.state == .done }.count + (known - steps.count)
        let name = agent.worker ?? agent.agent.title
        var rail = [Row(key: "담당", value: name),
                    Row(key: "지금", value: steps.last(where: { $0.state == .running })?.text ?? task.status.title)]
        if let check = checkLine(task) { rail.append(Row(key: "확인", value: check)) }
        rail.append(Row(key: "걸린 시간", value: ElapsedClock.text(AgentWorkCard.elapsed(task, now: now))))
        var actions: [Action] = []
        if task.agentConversation == true, task.status == .failed { actions.append(.retry(task.id)) }
        actions.append(.openAgent(task.id))
        let result = task.result?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CanvasDetail(target: .agent(task.id), tile: .agent(agent.agent, acp: agent.worker != nil), name: name,
                            subtitle: known > 0 ? "\(agent.title) · \(finished)/\(known)" : agent.title, status: task.status,
                            section: "단계", content: .steps(steps, result: result?.isEmpty == false ? result : nil), rail: rail,
                            footer: agent.now, actions: actions)
    }

    private static func checkLine(_ task: TaskRecord) -> String? {
        var parts: [String] = []
        if let receipt = task.workReceipt, receipt.reason == nil, receipt.count > 0 {
            parts.append("파일 \(receipt.count)개" + (AgentLiveLine.counts(added: receipt.added, removed: receipt.removed).map { " " + $0 } ?? ""))
        }
        switch task.agentOutcome {
        case .succeeded?: parts.append(StatusWord.done)
        case .failed?: parts.append(StatusWord.failed)
        case nil: break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func pageDetail(_ page: LivePage) -> CanvasDetail {
        let updated = page.updated.formatted(date: .omitted, time: .shortened)
        return CanvasDetail(target: .page(page.id), tile: .page, name: "페이지", subtitle: page.title, status: nil, section: page.title,
                            content: .page(page),
                            rail: [Row(key: "담당", value: "Darvis"),
                                   Row(key: "지금", value: page.refreshError == nil ? StatusWord.done : "새로고침 실패")],
                            footer: page.refreshError == nil ? "업데이트 \(updated)" : "새로고침 실패", actions: [.openPage(page.id)])
    }

    private static func turnDetail(_ card: CallCanvasCard, record: TaskRecord?, byID: [UUID: TaskRecord], edges: [CanvasEdge],
                                   compares: [CompareRun], now: Date) -> CanvasDetail {
        let reply = record.flatMap { answer(of: card, in: $0) }
        let from = CanvasGraph.turnID(card)
        let questions = Dictionary(compares.map { (CanvasCompare.questionID($0), $0) }, uniquingKeysWith: { first, _ in first })
        let ids = edges.filter { $0.from == from && $0.kind == .spawn }.flatMap { edge -> [UUID] in
            if let run = questions[edge.to] { return run.entries.map(\.taskID) }
            if let target = CanvasDetailTarget(nodeID: edge.to), case .agent(let id) = target { return [id] }
            return []
        }
        let jobs = ids.compactMap { id -> Job? in
            guard let task = byID[id] else { return nil }
            return Job(text: "\(task.kind.agentTitle) · \(task.title)", status: task.status)
        }
        let time = card.at.formatted(date: .omitted, time: .shortened)
        var rail = [Row(key: "담당", value: "나"), Row(key: "지금", value: card.status.title)]
        let end = card.status.isTerminal ? reply?.at ?? record?.updatedAt : now
        if let end { rail.append(Row(key: "걸린 시간", value: ElapsedClock.text(end.timeIntervalSince(card.at)))) }
        return CanvasDetail(target: .turn(card.id), tile: .turn, name: "내 말", subtitle: time, status: card.status, section: "내 말",
                            content: .turn(said: card.said, answer: reply?.text, jobs: jobs), rail: rail, footer: "내 말 · \(time)",
                            actions: record.map { [.openConversation($0.id)] } ?? [])
    }

    private static func answer(of card: CallCanvasCard, in record: TaskRecord) -> (text: String, at: Date?)? {
        func clean(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        guard let index = record.messages.firstIndex(where: { $0.id == card.id }) else {
            return clean(record.result).map { ($0, record.status.isTerminal ? record.updatedAt : nil) }
        }
        let next = record.messages[(index + 1)...].firstIndex { $0.role == .user } ?? record.messages.endIndex
        if let message = record.messages[(index + 1)..<next].last(where: { $0.role == .assistant }), let text = clean(message.text) {
            return (text, message.createdAt)
        }
        guard next == record.messages.endIndex else { return nil }
        return clean(record.result).map { ($0, record.status.isTerminal ? record.updatedAt : nil) }
    }
}

extension CallWindowState {
    package func openDetail(_ target: CanvasDetailTarget) { canvasDetail = target }

    @discardableResult package func closeDetail() -> Bool {
        guard canvasDetail != nil else { return false }
        canvasDetail = nil
        return true
    }

    package func followDetail(_ detail: CanvasDetail?) {
        if canvasDetail != nil, detail == nil { canvasDetail = nil }
    }
}

enum CanvasDetailMetrics {
    static let width: CGFloat = 820
    static let rail: CGFloat = 250
    static let height: CGFloat = 520
    static let tile: CGFloat = 32
}

struct CanvasDetailOverlay: View {
    let detail: CanvasDetail
    let bottom: CGFloat
    let canRetry: Bool
    var scrolls = true
    var ask: AnyView? = nil
    var pen: CallCanvasPenState? = nil
    let onAction: (CanvasDetail.Action) -> Void
    let onClose: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let room = CGSize(width: geometry.size.width - DarvisSpace.roomy.value * 2,
                              height: geometry.size.height - bottom - DarvisSpace.roomy.value * 2)
            ZStack {
                Color.black.opacity(0.55)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)
                    .accessibilityLabel("닫기")
                    .accessibilityAddTraits(.isButton)
                CanvasDetailWindow(detail: detail, canRetry: canRetry, scrolls: scrolls, ask: ask, pen: pen, onAction: onAction, onClose: onClose)
                    .frame(width: max(0, min(CanvasDetailMetrics.width, room.width)),
                           height: max(0, min(CanvasDetailMetrics.height, room.height)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, bottom)
            }
        }
    }
}

struct CanvasDetailWindow: View {
    let detail: CanvasDetail
    let canRetry: Bool
    var scrolls = true
    var ask: AnyView? = nil
    var pen: CallCanvasPenState? = nil
    let onAction: (CanvasDetail.Action) -> Void
    let onClose: () -> Void

    private var node: String { detail.target.nodeID }
    private var markable: Bool {
        switch detail.content {
        case .steps, .page: return true
        case .turn: return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            hairline
            HStack(spacing: 0) {
                column {
                    left.frame(maxWidth: .infinity, alignment: .leading).darvisPadding(.roomy)
                        .overlay { if let pen, markable { CanvasTextPenLayer(pen: pen, node: node) } }
                        .coordinateSpace(name: CanvasTextPenSpace.name)
                }
                Rectangle().fill(CallPalette.line).frame(width: 1)
                column { rail.darvisPadding(.roomy) }
                    .frame(width: CanvasDetailMetrics.rail)
            }
            .frame(maxHeight: .infinity)
            hairline
            footer
        }
        .background(CallPalette.panelOpaque)
        .darvisCorner(.card)
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(CallPalette.line))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func column<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if scrolls {
            ScrollView { content() }
        } else {
            content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        }
    }

    private var hairline: some View { Rectangle().fill(CallPalette.line).frame(height: 1) }

    private var header: some View {
        HStack(spacing: DarvisSpace.regular.value) {
            tile
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text(detail.name).font(.callout.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1)
                if let subtitle = detail.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(CallPalette.dim).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let pen, pen.on, markable { CanvasTextPenTag() }
            if let status = detail.status {
                Text(status.title).font(.caption).foregroundStyle(CallCanvasTurnCard.tint(status))
                    .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
                    .background(Capsule().fill(CallCanvasTurnCard.tint(status).opacity(0.14)))
            }
            Button(action: onClose) {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.silver)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("닫기 · esc")
            .help("닫기 · esc")
        }
        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
    }

    @ViewBuilder private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous)
        switch detail.tile {
        case .agent(let agent, let acp):
            Text(acp ? TaskKind.acp.agentGlyph : agent.glyph)
                .font(.callout.weight(.bold).monospaced()).foregroundStyle(CallPalette.onAccent)
                .frame(width: CanvasDetailMetrics.tile, height: CanvasDetailMetrics.tile)
                .background(shape.fill(agent.canvasTint))
        case .page, .turn:
            Image(systemName: detail.tile == .page ? "doc.richtext" : "text.bubble")
                .font(.callout).foregroundStyle(CallPalette.silver)
                .frame(width: CanvasDetailMetrics.tile, height: CanvasDetailMetrics.tile)
                .background(shape.fill(CallPalette.star.opacity(0.08)))
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(CallPalette.dim)
    }

    @ViewBuilder private var left: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            if let ask { ask }
            sectionTitle(detail.section)
            switch detail.content {
            case .steps(let steps, let result):
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                            Text(CallCanvasAgentNode.mark(step.state)).foregroundStyle(CallCanvasAgentNode.tint(step.state))
                            Text(step.text).foregroundStyle(step.state == .running ? CallPalette.star : CallPalette.silver)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .canvasTextUnit(pen, node: node, id: "step#\(index)", text: step.text)
                    }
                }
                .font(.system(.caption, design: .monospaced))
                if let result {
                    sectionTitle("결과")
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        ForEach(CanvasTextUnit.markdownLines(result), id: \.index) { line in
                            Text(line.text).font(.callout).foregroundStyle(CallPalette.star).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .canvasTextUnit(pen, node: node, id: "result#\(line.index)", text: line.text)
                        }
                    }
                }
            case .page(let page):
                CanvasDetailPageLines(page: page, pen: pen, node: node)
            case .turn(let said, let answer, let jobs):
                Text(said.isEmpty ? "—" : "“\(said)”").font(.callout).foregroundStyle(CallPalette.star).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                sectionTitle("답")
                Text(answer ?? CanvasDetail.waitingAnswer).font(.callout)
                    .foregroundStyle(answer == nil ? CallPalette.dim : CallPalette.silver).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !jobs.isEmpty {
                    sectionTitle("맡긴 일")
                    ForEach(Array(jobs.enumerated()), id: \.offset) { _, job in
                        HStack(spacing: DarvisSpace.compact.value) {
                            Circle().fill(CallCanvasTurnCard.tint(job.status)).frame(width: 6, height: 6)
                            Text(job.text).font(.caption).foregroundStyle(CallPalette.silver).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(job.status.title).font(.caption).foregroundStyle(CallCanvasTurnCard.tint(job.status))
                        }
                    }
                }
            }
        }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            ForEach(detail.rail, id: \.key) { row in
                HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.regular.value) {
                    Text(row.key).foregroundStyle(CallPalette.dim)
                    Spacer(minLength: 0)
                    Text(row.value).foregroundStyle(CallPalette.star).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Text(detail.footer).font(.caption).foregroundStyle(CallPalette.dim).lineLimit(1)
            Spacer(minLength: 0)
            if let pen, markable, pen.waitingText(on: node) > 0 {
                Button { pen.onSend?(node) } label: {
                    Text("표시 \(pen.waitingText(on: node))개 보내기").font(.callout.weight(.semibold))
                        .foregroundStyle(CallPalette.onAccent)
                        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .compact)
                        .background(Capsule().fill(CallPalette.red))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            ForEach(Array(detail.actions.enumerated()), id: \.offset) { index, action in
                let primary = index == detail.actions.count - 1
                Button { onAction(action) } label: {
                    Text(action.title).font(.callout.weight(primary ? .semibold : .regular))
                        .foregroundStyle(primary ? CallPalette.space : CallPalette.star)
                        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .compact)
                        .background(Capsule().fill(primary ? CallPalette.star : CallPalette.star.opacity(0.08)))
                        .overlay(Capsule().strokeBorder(primary ? Color.clear : CallPalette.line))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(action.isRetry && !canRetry)
                .opacity(action.isRetry && !canRetry ? 0.4 : 1)
            }
        }
        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
    }
}

extension CanvasDetail.Action {
    var isRetry: Bool { if case .retry = self { return true } else { return false } }
}
struct CanvasDetailPageLines: View {
    let page: LivePage
    let pen: CallCanvasPenState?
    let node: String

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            ForEach(page.blocks) { block in
                switch block.content {
                case .markdown(let text):
                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                        ForEach(CanvasTextUnit.markdownLines(text), id: \.index) { line in
                            LivePageMarkdown(text: line.text)
                                .canvasTextUnit(pen, node: node, id: "\(block.key)#\(line.index)", text: line.text)
                        }
                    }
                    if block.orphan || block.personal {
                        Text(block.orphan ? LivePage.orphanMark : "개인 기억 포함 · 저장 안 됨").font(.caption).foregroundStyle(Color.orange)
                    }
                default:
                    let one = LivePage(id: page.id, title: page.title, kind: page.kind, blocks: [block], created: page.created, updated: page.updated)
                    LivePageBlocksView(page: one)
                        .canvasTextUnit(pen, node: node, id: "\(block.key)#0",
                                        text: CanvasTextUnit.lines(one).first?.text ?? "")
                }
            }
        }
    }
}
#endif
