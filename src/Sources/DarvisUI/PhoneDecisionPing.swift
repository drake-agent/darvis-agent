import Foundation
import SwiftUI
import DarvisCore

@MainActor @Observable
public final class PhoneDecisionPing {
    public static let shared = PhoneDecisionPing(model: .shared)

    public enum Shown {
        case loading
        case card(DasksTurn)
        case list
    }

    public var openKey: String?
    public var openForeign = false
    @ObservationIgnored public let model: DasksTurnsModel
    @ObservationIgnored public var delivered: @MainActor () async -> [(id: String, key: String)] = { [] }
    @ObservationIgnored public var removeDelivered: @MainActor ([String]) -> Void = { _ in }

    public init(model: DasksTurnsModel) { self.model = model }

    public func start() {
        model.onRead = { [weak self] turns in
            let open = Set(turns.map(\.answerKey))
            Task { @MainActor in await self?.sweep(open: open) }
        }
    }

    private func sweep(open: Set<String>) async {
        let closed = await delivered().filter { !open.contains($0.key) }.map(\.id)
        if !closed.isEmpty { removeDelivered(closed) }
    }

    public func respond(action: String, key: String, board: String?) async {
        if DecisionPingCategories.choice(fromAction: action) != nil,
           await DecisionPingCenter.answer(action: action, key: key, board: board, model: model) {
            return
        }
        openForeign = board.map { $0 != DasksRequests.origin(model.board) } ?? false
        openKey = key
        await model.refresh()
    }

    public func select(_ turn: DasksTurn) {
        model.focus(turn)
        openForeign = false
        openKey = turn.answerKey
    }

    public static func preview() -> PhoneDecisionPing {
        let card: [String: Any] = ["id": "everest.t-halo-8", "title": "everest.t-halo-8", "title_ko": "가족방 여행 안건", // copy:fixture
                                   "status": "blocked-on-user", "alex_ask": ["q": "x"], "version": 5]
        let ask: [String: Any] = [
            "card": "everest.t-halo-8", "text": "정리자가 한 번 승인하면 가족 각자에게 결정 사본을 줄까요?", // copy:fixture
            "options": [["key": "A", "text": "v1에 넣기"], ["key": "B", "text": "출시 뒤로"]], // copy:fixture
            "rec": ["key": "B", "why": "v1에 넣으면 출시 범위가 늘어나요"], // copy:fixture
            "request": ["card": "everest.t-halo-8", "ask": "k1", "revision": 5, "scope": "card: everest.t-halo-8\nrevision: 5\nask: k1",
                        "choices": ["A", "B", "none"]],
        ]
        let cards = (try? DasksTurns.decodeBoard(JSONSerialization.data(withJSONObject: ["tasks": [card]]))) ?? []
        let asks = (try? DasksTurns.decodeAsks(JSONSerialization.data(withJSONObject: ["items": [ask]]))) ?? []
        return PhoneDecisionPing(model: DasksTurnsModel(previewTurns: DasksTurns.turns(cards, asks: asks)))
    }

    public var shown: Shown {
        guard let key = openKey, !openForeign, let turn = model.turns.first(where: { $0.answerKey == key }) else {
            return model.loaded ? .list : .loading
        }
        return .card(turn)
    }
}

@MainActor @Observable
public final class PhoneDecisionAway {
    public enum State: Equatable {
        case hidden
        case checking
        case offline
        case ready(Bool)
    }

    public private(set) var state: State = .hidden
    @ObservationIgnored private var mac: UUID?

    public init() {}

    public var isOn: Bool { if case .ready(let on) = state { on } else { false } }
    public var isReady: Bool { if case .ready = state { true } else { false } }

    public func refresh(mac: UUID?, target: (any DecisionPushTarget)?) async {
        if mac != self.mac { state = .checking }
        self.mac = mac
        guard !DarvisProfile.isGuest, let mac, let target else { state = .hidden; return }
        let read: State
        do { read = try await target.decisionAway().map(State.ready) ?? .hidden } catch { read = .offline }
        guard self.mac == mac else { return }
        state = read
    }

    public func set(_ on: Bool, mac: UUID?, target: (any DecisionPushTarget)?) async {
        guard let mac, mac == self.mac, let target, case .ready = state else { return }
        state = .ready(on)
        let read: State
        do { read = .ready(try await target.setDecisionAway(on)) } catch { read = .offline }
        guard self.mac == mac else { return }
        state = read
    }

    package func preview(_ next: State) { state = next }
}

#if os(iOS)
public struct PhoneDecisionSheet: View {
    @Bindable var ping: PhoneDecisionPing

    public init(ping: PhoneDecisionPing) { self.ping = ping }

    public var body: some View {
        NavigationStack {
            ScrollView {
                switch ping.shown {
                case .loading: ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                case .card(let turn): DasksDecisionCard(model: ping.model, turn: turn)
                case .list: DasksTurnPanel(model: ping.model, onSelect: ping.select)
                }
            }
            .darvisPadding(.horizontal, .roomy)
            .darvisCanvas()
            .navigationTitle("결정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { ping.openKey = nil }
                        .labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
                }
            }
        }
        .onChange(of: ping.model.focusedID) { _, id in
            guard case .list = ping.shown, let id, let turn = ping.model.turns.first(where: { $0.id == id }) else { return }
            ping.select(turn)
        }
    }
}
#endif
