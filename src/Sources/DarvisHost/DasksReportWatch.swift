import Foundation
import DarvisCore

public actor DasksReportWatch {
    public enum ReportNoteOutcome: Sendable, Equatable {
        case recorded, recordGone, retryableFailure
    }

    public typealias Read = @Sendable () async -> [DasksCard]?
    public typealias Post = @Sendable (UUID, String, UUID) async -> Bool
    public typealias PostReport = @Sendable (DasksReportBack.Report) async -> ReportNoteOutcome
    public typealias NotifyBatch = @Sendable ([DasksReportBack.Report]) async -> Void

    private let store: DasksWatchStore
    private let read: Read
    private let postReport: PostReport
    private let notifyBatch: NotifyBatch
    private let now: @Sendable () -> Date
    private var lastRead: Date?
    private var ticking = false
    private var loop: Task<Void, Never>?

    public init(store: DasksWatchStore, read: @escaping Read, post: @escaping Post,
                notify: @escaping @Sendable (String) async -> Void, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.read = read
        self.postReport = { report in
            await post(report.turn, report.text, report.messageID) ? .recorded : .recordGone
        }
        self.notifyBatch = { reports in
            for report in reports { await notify(report.text) }
        }
        self.now = now
    }

    public init(store: DasksWatchStore, read: @escaping Read, postReport: @escaping PostReport,
                notifyBatch: @escaping NotifyBatch, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.read = read; self.postReport = postReport; self.notifyBatch = notifyBatch; self.now = now
    }

    public func watch(card: String, turn: UUID) async {
        let at = now()
        _ = try? await store.apply { state in
            guard !state.watches.contains(where: { $0.card == card }) else { return }
            state.watches.append(DasksWatch(card: card, turn: turn, createdAt: at))
        }
    }

    public func start(every interval: Duration = .seconds(10)) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() { loop?.cancel(); loop = nil }

    public func tick(force: Bool = false) async {
        guard !ticking, await !store.isDamaged() else { return }
        ticking = true
        defer { ticking = false }
        var watches = await store.state().watches
        guard !watches.isEmpty else { return }
        let at = now()
        if !force, let lastRead, at.timeIntervalSince(lastRead) < DasksReportBack.pollInterval { return }
        lastRead = at
        guard let cards = await read() else { return }
        if DasksReportBack.migrateLegacyReported(&watches, cards: cards) {
            _ = try? await store.apply { state in
                _ = DasksReportBack.migrateLegacyReported(&state.watches, cards: cards)
            }
            watches = await store.state().watches
        }
        var delivered: [DasksReportBack.Report] = []
        for report in DasksReportBack.plan(watches, cards: cards) {
            let outcome = await postReport(report)
            guard outcome != .retryableFailure else { continue }
            let marked: Void? = try? await store.apply { state in
                guard let index = state.watches.firstIndex(where: { $0.card == report.card }) else { return }
                if report.end.closes { state.watches.remove(at: index) }
                else if !state.watches[index].reported.contains(report.reportKey) {
                    state.watches[index].reported.append(report.reportKey)
                }
            }
            guard marked != nil else { continue }
            delivered.append(report)
        }
        if !delivered.isEmpty {
            await notifyBatch(delivered)
        }
    }
}

extension HostClient {
    public func appendNote(_ id: UUID, text: String, messageID: UUID) async -> Bool {
        guard (try? await store.appendNote(id, text: text, messageID: messageID)) == true else { return false }
        notifyChanged()
        return true
    }

    public func appendReportNote(_ id: UUID, text: String, contextLine: String, messageID: UUID) async -> DasksReportWatch.ReportNoteOutcome {
        let write: TaskStore.FanInWrite?
        do {
            write = try await store.appendReportNote(id, text: text, contextLine: contextLine, messageID: messageID)
        } catch {
            return .retryableFailure
        }
        guard let write else { return .recordGone }
        if let chain = write.chain {
            ConversationChainLedger.shared.answeredOutsideSessions(chain: chain, turnID: messageID)
        }
        if let onContextNote { await onContextNote(messageID) }
        notifyChanged()
        return .recorded
    }
}
