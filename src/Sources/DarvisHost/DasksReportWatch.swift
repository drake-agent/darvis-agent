import Foundation
import DarvisCore

public actor DasksReportWatch {
    public typealias Read = @Sendable () async -> [DasksCard]?
    public typealias Post = @Sendable (UUID, String, UUID) async -> Bool

    private let store: DasksWatchStore
    private let read: Read
    private let post: Post
    private let notify: @Sendable (String) async -> Void
    private let now: @Sendable () -> Date
    private var lastRead: Date?
    private var ticking = false
    private var loop: Task<Void, Never>?

    public init(store: DasksWatchStore, read: @escaping Read, post: @escaping Post,
                notify: @escaping @Sendable (String) async -> Void, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.read = read; self.post = post; self.notify = notify; self.now = now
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
        let watches = await store.state().watches
        guard !watches.isEmpty else { return }
        let at = now()
        if !force, let lastRead, at.timeIntervalSince(lastRead) < DasksReportBack.pollInterval { return }
        lastRead = at
        guard let cards = await read() else { return }
        for report in DasksReportBack.plan(watches, cards: cards) {
            _ = await post(report.turn, report.text, report.messageID)
            let marked: Void? = try? await store.apply { state in
                guard let index = state.watches.firstIndex(where: { $0.card == report.card }) else { return }
                if report.end.closes { state.watches.remove(at: index) }
                else { state.watches[index].reported.append(report.end.rawValue) }
            }
            guard marked != nil else { continue }
            await notify(report.text)
        }
    }
}

extension HostClient {
    public func appendNote(_ id: UUID, text: String, messageID: UUID) async -> Bool {
        guard (try? await store.appendNote(id, text: text, messageID: messageID)) == true else { return false }
        notifyChanged()
        return true
    }
}
