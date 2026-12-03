import Foundation
import DarvisCore
import DarvisUI

@MainActor
func phonePageReadOrderCheck() async throws {
    let pages = PhonePages()
    let (reads, pending) = AsyncStream.makeStream(of: HeldPageReads.Request.self)
    var iterator = reads.makeAsyncIterator()
    let mac = HeldPageReads(pending: pending)
    pages.attach(source: mac)
    func start(_ id: String) async throws -> (Task<Void, Never>, CheckedContinuation<LivePage, Error>) {
        let task = Task { await pages.read(id) }
        guard let request = await iterator.next(), request.id == id else {
            throw CheckError.failed("expected phone page read \(id)")
        }
        return (task, request.reply)
    }
    func page(_ id: String, _ title: String) -> LivePage {
        LivePage(id: id, title: title, kind: .note, created: .distantPast, updated: .distantPast)
    }

    let failure = URLError(.fileDoesNotExist)
    let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
    let ids = ["a", "b", "a"]
    let errors = [URLError(.timedOut), URLError(.notConnectedToInternet), failure]
    for order in orders {
        for failingReads in 0..<8 {
            let reads = [try await start("a"), try await start("b"), try await start("a")]
            var latestFinished = false
            var matches = true
            for i in order {
                let (task, reply) = reads[i]
                if failingReads & (1 << i) != 0 { reply.resume(throwing: errors[i]) }
                else { reply.resume(returning: page(ids[i], "version \(i)")) }
                await task.value
                if i == 2 { latestFinished = true }
                let expectsFailure = latestFinished && failingReads & 4 != 0
                let expectedTitle = latestFinished && !expectsFailure ? "version 2" : nil
                if pages.open?.title != expectedTitle || pages.readFailure != (expectsFailure ? failure.localizedDescription : nil) {
                    matches = false
                }
            }
            try require(matches, "A, B, A: latest request owns content and errors, order \(order), failure mask \(failingReads)")
        }
    }

    let (retry, content) = try await start("a")
    let clearedError = pages.readFailure == nil
    content.resume(returning: page("a", "reopened"))
    await retry.value
    let (reopen, later) = try await start("a")
    let clearedPage = pages.open == nil
    later.resume(throwing: failure)
    await reopen.value
    try require(clearedError && clearedPage && pages.open == nil && pages.readFailure == failure.localizedDescription,
                "reopening the same page clears stale content and lets a failed refresh show its retry")

    pages.attach(source: nil)
    try require(pages.open == nil && pages.readFailure == nil, "disconnect clears the previous page error")
    pages.attach(source: mac)
    let (stale, reply) = try await start("a")
    pages.attach(source: nil)
    pages.attach(source: mac)
    let (current, fresh) = try await start("a")
    fresh.resume(returning: page("a", "reconnected"))
    await current.value
    reply.resume(throwing: failure)
    await stale.value
    try require(pages.open?.title == "reconnected" && pages.readFailure == nil,
                "a reply from before disconnection cannot change a reopened page")
    print("PASS phone page read order and retry")
}

private struct HeldPageReads: PageSource {
    typealias Request = (id: String, reply: CheckedContinuation<LivePage, Error>)
    let pending: AsyncStream<Request>.Continuation
    func pageSupport() async throws -> Bool { true }
    func pageList() async throws -> [LivePageSummary] { [] }
    func pageRead(id: String) async throws -> LivePage {
        try await withCheckedThrowingContinuation { pending.yield((id, $0)) }
    }
}
