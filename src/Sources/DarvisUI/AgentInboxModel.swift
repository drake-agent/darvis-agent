import Foundation
import Observation
import SwiftUI
import DarvisCore

@MainActor @Observable
public final class AgentInboxModel {
    public static let shared = AgentInboxModel()

    public private(set) var snapshot = AgentInbox.Snapshot()
    public private(set) var summary = AgentInbox.Summary(total: 0, waiting: [])
    public private(set) var asks: [AgentInbox.Ask] = []
    public var questionDrafts: [String: String] = [:]
    public private(set) var notice: String?
    public struct Receipt: Equatable, Sendable {
        public var askID: String
        public var allowed: Bool
        public var title: String
        public var answerText: String?
        public init(askID: String, allowed: Bool, title: String, answerText: String? = nil) {
            self.askID = askID; self.allowed = allowed; self.title = title; self.answerText = answerText
        }
        public var line: String {
            if let answerText, !answerText.isEmpty { return "답변됨 · \(answerText) · \(title)" }
            return "\(allowed ? "허용됨" : "거절됨") · \(title)"
        }
    }
    public private(set) var receipt: Receipt?
    public static let receiptTime: Duration = .seconds(4)
    @ObservationIgnored public var decide: ((AgentInbox.Ask, AgentInbox.Decision) async -> Bool)?
    @ObservationIgnored public var answerQuestion: ((AgentInbox.Ask, AgentInbox.Decision, String?) async -> Bool)?
    @ObservationIgnored public var open: ((AgentInbox.Session) -> Void)?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var inFlightAskIDs: Set<String> = []

    public init(now: @escaping () -> Date = { Date() }) { self.now = now }

    public init(preview snapshot: AgentInbox.Snapshot, now: Date, asks: [AgentInbox.Ask] = [], receipt: Receipt? = nil) {
        self.now = { now }
        self.snapshot = snapshot
        self.summary = snapshot.summary(now: now)
        self.asks = asks
        self.receipt = receipt
    }

    public func updateAsks(_ asks: [AgentInbox.Ask]) {
        let visible = inFlightAskIDs.isEmpty ? asks : asks.filter { !inFlightAskIDs.contains($0.id) }
        if AgentAskRow.front(visible)?.id != AgentAskRow.front(self.asks)?.id { measuredAskHeight = nil }
        if visible != self.asks { self.asks = visible }
        if visible.isEmpty && inFlightAskIDs.isEmpty { notice = nil }
    }

    @discardableResult
    public func answer(_ ask: AgentInbox.Ask, _ decision: AgentInbox.Decision, text: String? = nil) async -> Bool {
        guard !inFlightAskIDs.contains(ask.id) else { return false }
        guard answerQuestion != nil || decide != nil else { return false }
        if ask.isQuestion && decision == .allow {
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.count > AgentInbox.maxAnswerCharacters || trimmed.utf8.count > AgentInbox.maxAnswerUTF8Bytes {
                notice = "답변 길이 초과"
                return false
            }
        }
        let priorIndex = asks.firstIndex(where: { $0.id == ask.id })
        inFlightAskIDs.insert(ask.id)
        if AgentAskRow.front(asks)?.id == ask.id { measuredAskHeight = nil }
        asks.removeAll { $0.id == ask.id }
        let taken: Bool
        if let answerQuestion, ask.isQuestion {
            taken = await answerQuestion(ask, decision, text)
        } else if let decide {
            taken = await decide(ask, decision)
        } else {
            taken = false
        }
        inFlightAskIDs.remove(ask.id)
        notice = taken ? nil : "확인 끝남"
        if taken {
            questionDrafts.removeValue(forKey: ask.id)
            let label = ask.title ?? ask.tool
            showReceipt(Receipt(askID: ask.id, allowed: decision == .allow, title: label, answerText: decision == .allow ? text : nil))
        } else if ask.isQuestion && ask.expiresAt > now(), !asks.contains(where: { $0.id == ask.id }) {
            let insertAt = min(priorIndex ?? asks.count, asks.count)
            asks.insert(ask, at: insertAt)
        }
        return taken
    }

    func showReceipt(_ receipt: Receipt) {
        self.receipt = receipt
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.receiptTime)
            if self?.receipt == receipt { self?.receipt = nil }
        }
    }

    package var measuredAskHeight: CGFloat?

    package var askRowHeight: CGFloat {
        if !asks.isEmpty { return measuredAskHeight ?? AgentAskRow.height(AgentAskRow.front(asks)) }
        return receipt == nil ? 0 : AgentDecisionReceiptRow.height
    }

    public func update(_ snapshot: AgentInbox.Snapshot) {
        self.snapshot = snapshot
        refresh()
        guard ticker == nil else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.refresh()
            }
        }
    }

    public func updatePhone(_ view: AgentInbox.PhoneView?) {
        phoneSummary = view.map { AgentInbox.Summary(total: $0.total, waiting: $0.waiting) } ?? AgentInbox.Summary(total: 0, waiting: [])
        refresh()
        updateAsks(view?.asks ?? [])
    }
    @ObservationIgnored private var phoneSummary: AgentInbox.Summary?

    public func refresh() {
        let next = phoneSummary ?? snapshot.summary(now: now())
        if next != summary { summary = next }
    }

    public func openFirst() {
        guard let first = summary.waiting.first else { return }
        open?(first)
    }
}

extension DarvisViewModel {
    public func pairedAgentInbox() async -> AgentInbox.PhoneView? {
        guard let remoteClient else { return nil }
        return try? await remoteClient.agentInbox()
    }

    public func decidePairedPermission(_ ask: AgentInbox.Ask, _ decision: AgentInbox.Decision) async -> Bool {
        guard let remoteClient else { return false }
        return (try? await remoteClient.decideAgentPermission(ask, allow: decision == .allow)) != nil
    }

    public func answerPairedAgentAsk(_ ask: AgentInbox.Ask, _ decision: AgentInbox.Decision, _ answer: String?) async -> Bool {
        guard let remoteClient else { return false }
        return (try? await remoteClient.answerAgentAsk(ask, allow: decision == .allow, answer: answer)) != nil
    }
}

public struct PhoneAgentInboxBanner: View {
    @Bindable var inbox: AgentInboxModel
    var onOpen: (() -> Void)?
    public init(inbox: AgentInboxModel, onOpen: (() -> Void)? = nil) { self.inbox = inbox; self.onOpen = onOpen }

    private var isEmpty: Bool { inbox.asks.isEmpty && inbox.receipt == nil && inbox.summary.line == nil }

    public var body: some View {
        if !isEmpty {
            banner.darvisPadding(.bottom, .compact)
        }
    }

    private var banner: some View {
        Group {
            if !inbox.asks.isEmpty {
                AgentAskRow(inbox: inbox, insetsHorizontally: false)
            } else if let receipt = inbox.receipt {
                AgentDecisionReceiptRow(receipt: receipt, insetsHorizontally: false)
            } else if let line = inbox.summary.line, let first = inbox.summary.waiting.first {
                HStack(spacing: DarvisSpace.compact.value) {
                    Text(verbatim: line).font(.callout.weight(.medium)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                    Text(verbatim: "· \(first.folderName)").font(.callout).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .darvisPadding(.regular)
                .accessibilityElement(children: .combine)
            }
        }
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisNotchStyle.canvas))
        .environment(\.colorScheme, .dark)
        .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        .onTapGesture { onOpen?() }
        .gesture(DragGesture(minimumDistance: DarvisSpace.compact.value).onEnded { drag in
            if drag.translation.height > DarvisSpace.section.value, drag.translation.height > abs(drag.translation.width) { onOpen?() }
        })
        .accessibilityAction(named: "작업 목록 열기") { onOpen?() }
        .darvisPadding(.horizontal, .regular)
        .opacity(isEmpty ? 0 : 1)
    }
}
