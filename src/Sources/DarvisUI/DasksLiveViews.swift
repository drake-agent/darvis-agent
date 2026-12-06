import Foundation
import SwiftUI
import DarvisCore

@MainActor @Observable
public final class DasksLiveModel {
    public static let shared = DasksLiveModel()

    public private(set) var doing: [DasksDoingCard] = []
    public private(set) var windows: [String: DasksLiveWindow] = [:]
    public private(set) var quota: DasksQuotaSummary?
    public var selectedCardID: String?
    public private(set) var loaded = false
    public private(set) var lastDoingReadAt: Date?
    public private(set) var lastQuotaReadAt: Date?
    public private(set) var loadError: String?
    public private(set) var board: URL
    public private(set) var boardCards: [String: DasksCard]?
    @ObservationIgnored private var boardCardsReadAt: Date?
    @ObservationIgnored private var boardCardsRead: Task<Void, Never>?
    @ObservationIgnored private var boardCardsReadAnswers: Set<FinishedAnswer> = []
    private struct FinishedAnswer: Hashable { let turn: UUID; let text: String }
    public nonisolated static let boardCardsMaxAge: TimeInterval = 60

    @ObservationIgnored private(set) var client: DasksBoardClient
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var sseTask: Task<Void, Never>?
    @ObservationIgnored public private(set) var watchers = 0
    @ObservationIgnored public private(set) var sseEventsReceived = 0

    public nonisolated static let defaultPollInterval: Duration = .seconds(30)
    public let pollInterval: Duration
    public let enableSSE: Bool

    public init(client: DasksBoardClient = DasksBoardClient(),
                pollInterval: Duration = DasksLiveModel.defaultPollInterval,
                enableSSE: Bool = true) {
        self.client = client
        self.board = client.board
        self.pollInterval = pollInterval
        self.enableSSE = enableSSE
    }

    public var enabled: Bool { !DarvisProfile.isGuest && board != DasksRequests.unsetBoard }

    public var selectedCard: DasksDoingCard? {
        guard enabled else { return nil }
        if let id = selectedCardID, let match = doing.first(where: { $0.id == id }) { return match }
        return doing.first
    }

    public func start() {
        guard enabled else { return }
        watchers += 1
        if pollTask == nil {
            let interval = pollInterval
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let model = self else { return }
                    await model.refresh()
                    try? await Task.sleep(for: interval)
                }
            }
        }
        if enableSSE && sseTask == nil {
            sseTask = Task { [weak self] in
                await self?.runSSELoop()
            }
        }
    }

    public func stop() {
        guard watchers > 0 else { return }
        watchers -= 1
        guard watchers == 0 else { return }
        pollTask?.cancel(); pollTask = nil
        sseTask?.cancel(); sseTask = nil
    }

    public func useBoard(_ url: URL) async {
        guard url != board else { return }
        client = DasksBoardClient(board: url)
        board = url
        doing = []; windows = [:]; quota = nil; selectedCardID = nil; loaded = false; lastDoingReadAt = nil; lastQuotaReadAt = nil; loadError = nil
        boardCards = nil; boardCardsReadAt = nil; boardCardsReadAnswers = []
        if watchers > 0 {
            sseTask?.cancel(); sseTask = nil
            if enableSSE { sseTask = Task { [weak self] in await self?.runSSELoop() } }
            await refresh()
        }
    }

    public func select(_ cardID: String) async {
        selectedCardID = cardID
        await refreshLiveWindow(card: cardID)
    }

    public func refresh() async {
        guard enabled else { return }
        let client = client
        do throws(DasksBoardError) {
            let cards = try await client.doingCards()
            guard client === self.client else { return }
            doing = cards
            loadError = nil
            loaded = true
            lastDoingReadAt = Date()
            let activeIDs = Set(cards.map(\.id))
            windows = windows.filter { activeIDs.contains($0.key) }
            if let sel = selectedCardID, !activeIDs.contains(sel) { selectedCardID = cards.first?.id }
            else if selectedCardID == nil { selectedCardID = cards.first?.id }
        } catch {
            guard client === self.client else { return }
            loadError = error.message
            loaded = true
        }
        if let q = try? await client.quotaSummary(), client === self.client {
            quota = q
            lastQuotaReadAt = Date()
        }
        if let card = selectedCard {
            await refreshLiveWindow(card: card.id)
        }
    }

    public func readBoardCards(naming ids: [String] = [], answer: UUID? = nil, text: String = "", now: Date = Date()) async {
        guard enabled else { return }
        while let running = boardCardsRead { await running.value }
        let fresh = boardCardsReadAt.map { now.timeIntervalSince($0) < Self.boardCardsMaxAge } ?? false
        if fresh {
            guard let answer, !boardCardsReadAnswers.contains(FinishedAnswer(turn: answer, text: text)),
                  ids.contains(where: { boardCards?[$0] == nil }) else { return }
        }
        if let answer { boardCardsReadAnswers.insert(FinishedAnswer(turn: answer, text: text)) }
        boardCardsReadAt = now
        let client = client
        let read = Task { @MainActor [weak self] in
            let cards = try? await client.cards()
            guard let self else { return }
            self.boardCardsRead = nil
            guard let cards, client === self.client else { return }
            self.boardCards = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        boardCardsRead = read
        await read.value
    }

    public func setBoardCardsForPreview(_ cards: [DasksCard]) {
        boardCards = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        boardCardsReadAt = .distantFuture
    }

    public func refreshLiveWindow(card: String) async {
        guard enabled else { return }
        let client = client
        if let win = try? await client.liveWindow(card: card), client === self.client {
            windows[card] = win
        }
    }

    private func runSSELoop() async {
        while !Task.isCancelled {
            let currentClient = client
            let request = DasksRequests.events(currentClient.board)
            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }
                var parser = DasksSSEParser()
                for try await byte in bytes {
                    if Task.isCancelled || currentClient !== self.client { break }
                    if let parsed = parser.feed(byte) {
                        sseEventsReceived += 1
                        await handleSSE(parsed)
                    }
                }
            } catch {
                if Task.isCancelled { break }
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func handleSSE(_ event: DasksSSEEvent) async {
        switch event {
        case .live(let card, _):
            if selectedCard?.id == card || doing.contains(where: { $0.id == card }) {
                await refreshLiveWindow(card: card)
            } else {
                await refresh()
            }
        case .change:
            await refresh()
        case .chat:
            break
        }
    }
}

public struct DasksLiveSection: View {
    @Bindable var live: DasksLiveModel
    @Bindable var turns: DasksTurnsModel
    let compact: Bool
    @State private var activeTab: Tab = .steps

    private enum Tab { case steps, diff }

    public init(live: DasksLiveModel, turns: DasksTurnsModel, compact: Bool = false) {
        self.live = live; self.turns = turns; self.compact = compact
    }

    public var body: some View {
        Group {
            if live.enabled && (!live.doing.isEmpty || live.quota?.compactLine != nil) {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    header
                    if !live.doing.isEmpty {
                        doingList
                        if let card = live.selectedCard {
                            detailBox(card: card, window: live.windows[card.id])
                        }
                    }
                }
                .darvisPadding(.horizontal, .regular)
                .darvisPadding(.vertical, .compact)
            }
        }
        .onAppear { live.start() }
        .onDisappear { live.stop() }
        .onChange(of: turns.board, initial: true) { _, next in Task { await live.useBoard(next) } }
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle()
                .fill(live.doing.isEmpty ? DasksStyle.dim : DarvisTheme.success(for: .dark))
                .frame(width: 8, height: 8)
            Text(live.doing.isEmpty ? "실행 중인 작업 없음" : "지금 일하는 중 · \(live.doing.count)")
                .font(.system(DasksStyle.caption, weight: .medium))
                .foregroundStyle(.white)
            Spacer(minLength: 4)
            if let q = live.quota?.compactLine {
                Text(q)
                    .font(.system(DasksStyle.small))
                    .foregroundStyle(DasksStyle.dim)
                    .lineLimit(1)
            }
        }
    }

    private var doingList: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
            ForEach(live.doing) { card in
                let isSelected = live.selectedCard?.id == card.id
                let phase = live.windows[card.id]?.phaseLabel
                Button { Task { await live.select(card.id) } } label: {
                    HStack(spacing: DarvisSpace.compact.value) {
                        VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                            Text(card.title)
                                .font(.system(DasksStyle.body, weight: isSelected ? .medium : .regular))
                                .lineLimit(1)
                            Text(subtitle(for: card, phase: phase))
                                .font(.system(DasksStyle.small))
                                .foregroundStyle(DasksStyle.dim)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(isSelected ? "열림" : "보기")
                            .font(.system(DasksStyle.small))
                            .foregroundStyle(isSelected ? DasksStyle.corona : DasksStyle.dim)
                    }
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                        .fill(.white.opacity(isSelected ? 0.12 : 0.04)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func subtitle(for card: DasksDoingCard, phase: String?) -> String {
        var parts = [card.app]
        if let phase { parts.append(phase) }
        if let now = card.now?.trimmingCharacters(in: .whitespacesAndNewlines), !now.isEmpty {
            parts.append(now)
        } else if let holder = card.claimedBy, !holder.isEmpty {
            parts.append(holder)
        }
        return parts.joined(separator: " · ")
    }

    private func detailBox(card: DasksDoingCard, window: DasksLiveWindow?) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                tabButton("실시간 진행", selected: activeTab == .steps) { activeTab = .steps }
                let fileCount = window?.files.count ?? 0
                tabButton(fileCount > 0 ? "바뀐 파일 \(fileCount)" : "바뀐 파일", selected: activeTab == .diff) { activeTab = .diff }
                Spacer(minLength: 4)
                if let phase = window?.phaseLabel {
                    Text(phase)
                        .font(.system(DasksStyle.small))
                        .foregroundStyle(DasksStyle.dim)
                }
            }

            if activeTab == .steps {
                stepsView(window: window)
            } else {
                diffView(window: window)
            }
        }
        .darvisPadding(.compact)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(.black.opacity(0.28)))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }

    private func tabButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(DasksStyle.small, weight: selected ? .medium : .regular))
        }
        .buttonStyle(DasksPillButton(primary: false, small: true, selected: selected))
    }

    @ViewBuilder
    private func stepsView(window: DasksLiveWindow?) -> some View {
        let steps = window?.steps ?? []
        if steps.isEmpty {
            Text("아직 실시간 진행 기록 없음")
                .font(.system(DasksStyle.small))
                .foregroundStyle(DasksStyle.dim)
        } else {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(steps.suffix(compact ? 4 : 8).reversed()) { step in
                    HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                        Text(step.kindLabel)
                            .font(.system(DasksStyle.small, weight: .medium))
                            .foregroundStyle(DasksStyle.corona)
                        Text(step.text)
                            .font(.system(DasksStyle.small))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func diffView(window: DasksLiveWindow?) -> some View {
        let files = window?.files ?? []
        let diff = window?.diff ?? ""
        if files.isEmpty && diff.isEmpty {
            Text("아직 바뀐 파일 없음")
                .font(.system(DasksStyle.small))
                .foregroundStyle(DasksStyle.dim)
        } else {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(files.prefix(compact ? 4 : 8)) { file in
                    HStack(spacing: DarvisSpace.compact.value) {
                        Text(file.path)
                            .font(.system(DasksStyle.small, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("+\(file.added) -\(file.deleted)")
                            .font(.system(DasksStyle.small, design: .monospaced))
                            .foregroundStyle(DasksStyle.dim)
                    }
                }
                if !diff.isEmpty {
                    ScrollView([.vertical, .horizontal]) {
                        Text(diff)
                            .font(.system(DasksStyle.small, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: compact ? 100 : 160)
                    if window?.diffTruncated == true {
                        Text("일부만 표시 · 전체는 보드에서 확인")
                            .font(.system(DasksStyle.small))
                            .foregroundStyle(DasksStyle.dim)
                    }
                }
            }
        }
    }
}
