import Foundation
import SwiftUI
import DarvisCore

public struct DasksChainConfirm: Sendable, Equatable, Identifiable {
    public let key: String
    public let text: String
    public let board: URL
    public let requests: [DasksDecisionRequest]
    public let skipped: Int
    public var id: String { key }
}

public struct DasksChainResult: Sendable, Equatable {
    public let key: String
    public let text: String
    public let ok: Bool
}

public enum DasksQuestionRoute: Equatable {
    case ask(DasksTurn)
    case askOnBoard
    case turnCard(DasksTurn)
    case draftHeld
    case choices(DasksDecisionRequest)
    case look

    public var turn: DasksTurn? {
        switch self {
        case .ask(let turn), .turnCard(let turn): return turn
        default: return nil
        }
    }
}

extension DasksTurnsModel {
    func refreshQuestions(_ client: DasksBoardClient) async {
        guard !isPreview else { return }
        questionReads += 1
        let read = questionReads
        do throws(DasksBoardError) {
            let doc = try await client.questions()
            guard client === self.client, read > newestQuestions else { return }
            newestQuestions = read
            questions = Self.shown(doc.items, answered: answeredKeys)
            questionsError = nil
        } catch {
            guard client === self.client, read > newestQuestions else { return }
            newestQuestions = read
            questionsError = "질문 불러오기 실패"
        }
    }

    static func shown(_ items: [DasksQuestion], answered: Set<String>) -> [DasksQuestion] {
        items.map { $0.dropping(answered) }.filter { !$0.cards.isEmpty }
    }

    func dropAnsweredQuestions() { questions = Self.shown(questions, answered: answeredKeys) }

    static let draftHeldLine = "초안 있음 · 카드에서 보내기"

    public func route(_ card: DasksQuestionCard) -> DasksQuestionRoute {
        if card.hasAlexAsk {
            return turns.first(where: { $0.id == card.id && $0.boardAsk != nil }).map(DasksQuestionRoute.ask) ?? .askOnBoard
        }
        guard let request = card.decision else { return .look }
        if let turn = turns.first(where: { $0.id == card.id && $0.boardAsk == nil && $0.answerKey == request.answerKey }) {
            return .turnCard(turn)
        }
        return hasDraft(card.id) ? .draftHeld : .choices(request)
    }

    public func confirmChain(_ item: DasksQuestion) {
        let requests = item.approvable.compactMap(\.approveRequest)
        guard item.bundle, !requests.isEmpty else { return }
        pendingChain = DasksChainConfirm(key: item.key, text: item.text, board: board, requests: requests, skipped: item.skipped)
    }

    public func cancelChain() { pendingChain = nil }

    public func approveChain(_ chain: DasksChainConfirm) async {
        if pendingChain?.key == chain.key { pendingChain = nil }
        guard chainCards.isEmpty else { return }
        let skippedNote = chain.skipped > 0 ? " · 건너뜀 \(chain.skipped)개" : ""
        chainResult = nil
        guard chain.board == board else {
            chainResult = DasksChainResult(key: chain.key, text: "보드 바뀜 · 다시 확인", ok: false)
            return
        }
        guard !chain.requests.contains(where: { hasDraft($0.card) }) else {
            chainResult = DasksChainResult(key: chain.key, text: Self.draftHeldLine, ok: false)
            return
        }
        let ids = chain.requests.map(\.card)
        guard saving.isDisjoint(with: ids) else {
            chainResult = DasksChainResult(key: chain.key, text: "다른 기록 중 · 다시 확인", ok: false)
            return
        }
        let client = client
        saving.formUnion(ids)
        chainCards = Set(ids)
        var done = 0
        var stopped: (card: String, reason: String, error: DasksBoardError?)?
        for request in chain.requests {
            if hasDraft(request.card) {
                stopped = (request.card, "초안 있음", nil)
                break
            }
            do throws(DasksBoardError) {
                try await client.record(.decide(request, .approve, comment: nil))
                done += 1
                if client === self.client {
                    remember(request.answerKey)
                    answered.append(request.card)
                }
            } catch {
                stopped = (request.card, error.message, error)
                break
            }
        }
        saving.subtract(ids)
        chainCards = []
        guard client === self.client else { return }
        turns.removeAll { answeredKeys.contains($0.answerKey) }
        dropAnsweredQuestions()
        if let stopped {
            chainResult = DasksChainResult(key: chain.key, text: "\(done)/\(chain.requests.count) 허용 · \(stopped.card)에서 멈춤: \(stopped.reason)\(skippedNote)", ok: false)
        } else {
            chainResult = DasksChainResult(key: chain.key, text: "\(done)개 허용\(skippedNote)", ok: true)
        }
        await refresh()
        if case .notLoggedIn = stopped?.error, client === self.client { needsLogin = true }
    }

    public func progress(_ id: String) async -> Result<DasksCardProgress, DasksBoardError> {
        do throws(DasksBoardError) { return .success(try await client.card(id: id)) } catch { return .failure(error) }
    }
}

struct DasksQuestionsSection: View {
    @Bindable var model: DasksTurnsModel
    var reportsVoiceView = false
    @State private var progress: DasksProgressTarget?

    var body: some View {
        if !model.questions.isEmpty || model.questionsError != nil || orphanResult != nil {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text("질문 \(model.questions.count)").font(.system(DasksStyle.small)).foregroundStyle(DasksStyle.dim)
                    .darvisPadding(.horizontal, .regular).darvisPadding(.top, .regular)
                if let error = model.questionsError {
                    Text(error).font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim).darvisPadding(.horizontal, .regular)
                }
                if let result = orphanResult { resultLine(result).darvisPadding(.horizontal, .regular) }
                ForEach(model.questions) { item in row(item) }
            }
            .sheet(item: $progress) { target in DasksProgressSheet(model: model, cardID: target.id) }
            .confirmationDialog(Text(model.pendingChain?.text ?? ""), isPresented: confirming, titleVisibility: .visible,
                                presenting: model.pendingChain) { chain in
                Button("허용") { Task { await model.approveChain(chain) } }
                Button("취소", role: .cancel) { model.cancelChain() }
            } message: { chain in
                Text("PR 순서대로 \(chain.requests.count)개 허용")
            }
        }
    }

    private var confirming: Binding<Bool> {
        Binding(get: { model.pendingChain != nil }, set: { if !$0 { model.cancelChain() } })
    }

    private var orphanResult: DasksChainResult? {
        guard let result = model.chainResult, !model.questions.contains(where: { $0.key == result.key }) else { return nil }
        return result
    }

    private func resultLine(_ result: DasksChainResult) -> some View {
        (result.ok ? Text("\(Image(systemName: "checkmark")) \(result.text)") : Text(result.text))
            .font(.system(DasksStyle.caption)).foregroundStyle(result.ok ? DasksStyle.dim : DasksStyle.error)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ item: DasksQuestion) -> some View {
        let isOpen = model.openQuestions.contains(item.key)
        let single = !item.bundle && item.cards.count == 1 ? item.cards.first : nil
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Text(item.text).font(.system(DasksStyle.body)).lineLimit(isOpen ? nil : 2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let age = item.ageLabel { Text(age).font(.system(DasksStyle.small)).foregroundStyle(DasksStyle.dim) }
            }
            if let single {
                actions(single)
            } else {
                HStack(spacing: DarvisSpace.compact.value) {
                    Button(isOpen ? "카드 접기" : "카드 \(item.cards.count)개") { toggle(item.key) }
                        .buttonStyle(DecisionLinkStyle())
                    if let first = item.cards.first {
                        Button("진행 보기") { progress = DasksProgressTarget(id: first.id) }.buttonStyle(DecisionLinkStyle())
                    }
                    Spacer(minLength: 0)
                    if item.bundle, !item.approvable.isEmpty {
                        Button("모두 허용 (\(item.approvable.count)개)") { model.confirmChain(item) }
                            .buttonStyle(DasksPillButton(primary: true))
                            .disabled(!model.chainCards.isEmpty)
                    }
                }
                if isOpen {
                    ForEach(item.cards) { card in cardLine(card) }
                }
            }
            if let result = model.chainResult, result.key == item.key { resultLine(result) }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(.white.opacity(DarvisOpacity.wash.value)))
    }

    private func cardLine(_ card: DasksQuestionCard) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(card.title).font(.system(DasksStyle.body)).lineLimit(2)
                    Text(card.id).font(.system(DasksStyle.small)).foregroundStyle(DasksStyle.dim).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let number = card.prNumber { Text(number).font(.system(DasksStyle.small)).foregroundStyle(DasksStyle.dim) }
            }
            actions(card)
        }
        .darvisPadding(.leading, .regular)
        .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(DarvisOpacity.line.value)).frame(width: 1) } // design-ok:
    }

    @ViewBuilder private func actions(_ card: DasksQuestionCard) -> some View {
        let held = model.chainCards.contains(card.id) || model.busyID == card.id
        let look = DecisionAction("진행 보기") { progress = DasksProgressTarget(id: card.id) }
        let route = model.route(card)
        let open = route.turn != nil && model.answeringQuestion == card.id
        switch route {
        case .ask(let turn), .turnCard(let turn):
            DecisionButtons(links: [look], primary: DecisionAction(open ? "접기" : "답하기") {
                model.answeringQuestion = open ? nil : card.id
                if model.answerFieldOnScreen == card.id { model.answerFieldOnScreen = nil }
                if !open { model.focus(turn) }
            })
            if open {
                DasksDecisionCard(model: model, turn: turn, compact: true, flat: true, onAnswerFieldShown: reportsVoiceView ? { shown in
                    if shown { model.answerFieldOnScreen = card.id } else if model.answerFieldOnScreen == card.id { model.answerFieldOnScreen = nil }
                } : nil)
            }
        case .askOnBoard:
            quietLine(look, "보드에서 답하기")
        case .draftHeld:
            quietLine(look, DasksTurnsModel.draftHeldLine)
        case .choices(let request):
            let action = { (choice: DasksChoice) in
                DecisionAction(choice.label, isEnabled: !held) {
                    Task { await model.tap(.decide(request, choice, comment: nil), key: request.answerKey) }
                }
            }
            DecisionButtons(links: [look], secondary: request.choices.filter { $0 != .approve }.map(action),
                            primary: request.choices.contains(.approve) ? action(.approve) : nil)
                .disabled(held)
        case .look:
            Button(look.title, action: look.action).buttonStyle(DecisionLinkStyle())
        }
        if !open, let notice = model.notice, notice.id == card.id, !notice.ok {
            Text(notice.text).font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.error).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func quietLine(_ look: DecisionAction, _ text: String) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Button(look.title, action: look.action).buttonStyle(DecisionLinkStyle())
            Spacer(minLength: 0)
            Text(text).font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim)
        }
    }

    private func toggle(_ key: String) {
        if model.openQuestions.contains(key) { model.openQuestions.remove(key) } else { model.openQuestions.insert(key) }
    }
}

struct DasksProgressTarget: Identifiable, Hashable { let id: String }

public struct DasksProgressSheet: View {
    enum Load: Equatable { case loading, failed(String), loaded(DasksCardProgress) }

    let model: DasksTurnsModel
    let cardID: String
    @State private var load: Load
    @Environment(\.dismiss) private var dismiss

    public init(model: DasksTurnsModel, cardID: String, preview: DasksCardProgress? = nil) {
        self.model = model; self.cardID = cardID
        _load = State(initialValue: preview.map(Load.loaded) ?? .loading)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack {
                Text("진행 보기").font(.headline)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            switch load {
            case .loading:
                ProgressView("불러오는 중").frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let why):
                Text("진행 불러오기 실패: \(why)").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .loaded(let card):
                ScrollView { details(card) }
            }
        }
        .darvisPadding(.loose)
        .frame(minWidth: DasksProgressSheet.width, minHeight: DasksProgressSheet.height, alignment: .topLeading)
        .task {
            guard load == .loading else { return }
            switch await model.progress(cardID) {
            case .success(let card): load = .loaded(card)
            case .failure(let error): load = .failed(error.message)
            }
        }
    }

    #if os(macOS)
    static let width: CGFloat? = 460 // design-ok:
    static let height: CGFloat? = 420 // design-ok:
    #else
    static let width: CGFloat? = nil
    static let height: CGFloat? = nil
    #endif

    private func details(_ card: DasksCardProgress) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(card.title).font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Text(card.status.isEmpty ? card.id : "\(card.id) · \(card.status)").font(.caption).foregroundStyle(.secondary)
            if let now = card.now { Text(now).font(.body).fixedSize(horizontal: false, vertical: true) }
            if let pr = card.pr, let url = URL(string: pr), url.scheme == "https" || url.scheme == "http" {
                Link("PR ↗", destination: url).font(.callout)
            }
            if let result = card.result {
                Text(result).font(.callout).foregroundStyle(.secondary).lineLimit(8).fixedSize(horizontal: false, vertical: true)
            }
            if !card.activity.isEmpty {
                Text("최근 활동").font(.caption).foregroundStyle(.secondary).darvisPadding(.top, .compact)
                ForEach(Array(card.activity.enumerated()), id: \.offset) { _, entry in
                    Text(Self.line(entry)).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    public static func line(_ entry: DasksCardProgress.Entry) -> String {
        let at = entry.at.count >= 16 ? String(entry.at.dropFirst(5).prefix(11)).replacingOccurrences(of: "T", with: " ") : entry.at
        return [at, entry.actor, entry.action, entry.detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
