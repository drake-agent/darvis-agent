import Foundation
import DarvisCore
import DarvisUI

private actor PendingMemoList: ThoughtSource {
    private var reply: CheckedContinuation<[ThoughtSummary], any Error>?
    private var started: CheckedContinuation<Void, Never>?

    func thoughtSupport() async throws -> Bool { true }
    func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart { throw DarvisError.invalidRequest }

    func thoughtList() async throws -> [ThoughtSummary] {
        try await withCheckedThrowingContinuation {
            reply = $0
            started?.resume()
            started = nil
        }
    }

    func waitForRequest() async {
        if reply == nil { await withCheckedContinuation { started = $0 } }
    }

    func deliver(_ result: Result<[ThoughtSummary], any Error>) {
        precondition(reply != nil)
        reply?.resume(with: result)
        reply = nil
    }
}

private struct RefreshDuringAudio: ThoughtSource {
    let source: any ThoughtSource
    let cache: PhoneThoughtCache
    func thoughtSupport() async throws -> Bool { try await source.thoughtSupport() }
    func thoughtList() async throws -> [ThoughtSummary] { try await source.thoughtList() }
    func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart {
        if offset == 0 && name != ThoughtStore.recordName { _ = try await cache.refreshList(from: source) }
        return try await source.thoughtRead(id: id, name: name, offset: offset)
    }
}

@MainActor func phoneThoughtRefreshOrderCheck(base: URL, memo: ThoughtSummary, source: any ThoughtSource) async throws {
    for newestFirst in [true, false] {
        for oldSucceeds in [true, false] {
            for newSucceeds in [true, false] {
                let computer = UUID()
                let cache = PhoneThoughtCache(base: base, computer: computer)
                let baseline = try await cache.refreshList(from: source)
                let old = PendingMemoList(), new = PendingMemoList()
                let model = PhoneThoughts()
                var notifications = [[ThoughtSummary]]()
                model.onListed = { list, _ in notifications.append(list) }
                model.attach(computer: computer, source: old, base: base)
                let previous = Task { await model.refresh() }
                await old.waitForRequest()
                model.attach(computer: computer, source: new, base: base)
                let latest = Task { await model.refresh() }
                await new.waitForRequest()

                let failure = DarvisError.transport("offline")
                let stale: Result<[ThoughtSummary], any Error> = oldSucceeds ? .success([]) : .failure(failure)
                let fresh: Result<[ThoughtSummary], any Error> = newSucceeds ? .success([memo]) : .failure(failure)
                if newestFirst {
                    await new.deliver(fresh)
                    await latest.value
                    _ = try await cache.download(memo, from: source)
                    await old.deliver(stale)
                    await previous.value
                } else {
                    await old.deliver(stale)
                    await previous.value
                    try require(model.isLoading && notifications.isEmpty && model.summaries == baseline && model.notice == nil,
                                "the earlier reply cannot finish a pending refresh")
                    _ = try await cache.download(memo, from: source)
                    await new.deliver(fresh)
                    await latest.value
                }
                let expected = newSucceeds ? [memo] : baseline
                try require(!model.isLoading && model.summaries == expected && cache.savedList() == expected
                            && cache.cached(memo.id)?.hash == memo.hash
                            && model.notice == (newSucceeds ? nil : PhoneThoughts.offlineNotice)
                            && notifications == (newSucceeds ? [[memo]] : []),
                            "only the newest refresh can change the list, offline copy, notice or chat cards")
            }
        }
    }

    let computer = UUID()
    let cache = PhoneThoughtCache(base: base, computer: computer)
    _ = try await cache.download(memo, from: RefreshDuringAudio(source: source, cache: cache))
    try require(cache.cached(memo.id)?.hash == memo.hash, "a current list keeps the listed memo's in-progress audio download")
    let pending = PendingMemoList()
    let request = Task { try await cache.refreshList(from: pending) }
    await pending.waitForRequest()
    PhoneThoughtCache(base: base, computer: computer).removeAll()
    await pending.deliver(.success([memo]))
    do {
        _ = try await request.value
        throw CheckError.failed("a forgotten computer published a pending list")
    } catch is CancellationError {}
    try require(!FileManager.default.fileExists(atPath: cache.root.path), "a late reply cannot recreate a forgotten computer's cache")
}
