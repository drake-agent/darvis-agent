import Foundation
import Observation
import DarvisCore

public protocol PageSource: Sendable {
    func pageSupport() async throws -> Bool
    func pageList() async throws -> [LivePageSummary]
    func pageRead(id: String) async throws -> LivePage
}

extension RemoteClient: PageSource {}

@MainActor @Observable public final class PhonePages {
    public private(set) var supports = false
    public private(set) var summaries: [LivePageSummary] = []
    public private(set) var open: LivePage?
    public private(set) var notice: String?
    public private(set) var readFailure: String?
    public private(set) var isLoading = false
    @ObservationIgnored private var source: (any PageSource)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var detailRequest: UUID?

    public init() {}

    public func attach(source: (any PageSource)?) {
        generation += 1
        detailRequest = nil
        self.source = source
        supports = false; summaries = []; open = nil; notice = nil; readFailure = nil
        guard source != nil, !DarvisProfile.isGuest else { return }
        Task { await checkSupport() }
    }

    public func checkSupport() async {
        guard let source, !DarvisProfile.isGuest else { return }
        let mine = generation
        guard let ok = try? await source.pageSupport(), mine == generation else { return }
        supports = ok
    }

    public func refresh() async {
        if !supports { await checkSupport() }
        guard let source, supports else { return }
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let list = try await source.pageList()
            guard mine == generation else { return }
            summaries = list; notice = nil
        } catch {
            guard mine == generation else { return }
            notice = error.localizedDescription
        }
    }

    public func read(_ id: String) async {
        guard let source, !Task.isCancelled else { return }
        let request = UUID()
        detailRequest = request
        open = nil
        readFailure = nil
        do {
            let page = try await source.pageRead(id: id)
            guard detailRequest == request, !Task.isCancelled else { return }
            open = page
        } catch {
            guard detailRequest == request, !Task.isCancelled else { return }
            readFailure = error.localizedDescription
        }
    }

}
