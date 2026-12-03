import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func researchOpenCheck() async throws {
        let draft = try ResearchDraft.decode(researchJSON)
        var report = try await ResearchVerifier.verify(draft) { .init(title: "Synthetic source", sourceURL: $0, text: "Quiet keys. Bluetooth connection.") }
        report.candidates[1].page?.sourceURL = URL(string: "https://example.org/b-final")!
        let question = "두 번째 제품 열어 줘"
        let expected = BrowserAction(browser: .chrome, operation: .openPage, value: "https://example.org/b-final")
        try require(try ResearchOpenCommand.parse(question, report: report) == expected, "displayed second candidate uses the saved final source URL")
        for text in ["2번 열어줘", "두번째 상품을 크롬에서 열어 주세요", "크롬에서 2번 제품 열어 줘", "open result 2 in chrome"] {
            try require(try ResearchOpenCommand.parse(text, report: report) == expected, "explicit numbered open: \(text)")
        }
        try require(try ResearchOpenCommand.parse("사파리에서 첫 번째 제품 열어 줘", report: report)?.browser == .safari, "explicit browser remains Safari")
        try require(try ResearchOpenCommand.parse("두 번째 제품의 연결 방식을 더 알아봐", report: report) == nil, "ordinary question remains local research")
        for text in ["그 제품 열어 줘", "0번 열어 줘", "3번 열어 줘", "999번 열어 줘", "두 번째 제품 열지 마", "두 번째 제품 열고 주문해 줘", "두 번째 제품 열어 줘 그리고 결제해 줘", "두 번째 제품 열어 줘 https://evil.com", "\n두 번째 제품 열어 줘", "open result 2 and buy it"] {
            do { _ = try ResearchOpenCommand.parse(text, report: report); throw CheckError.failed("unsafe open accepted: \(text)") }
            catch is DarvisError { }
        }
        var credentialFixture = URLComponents(string: "https://example.com")!
        credentialFixture.user = "fixture-user"
        credentialFixture.password = "fixture-password"
        for url in ["file:///etc/passwd", "https://127.0.0.1", credentialFixture.url!.absoluteString, "https://example.com:8080"] {
            var unsafe = report; unsafe.candidates[1].page?.sourceURL = URL(string: url)!
            do { _ = try ResearchOpenCommand.parse(question, report: unsafe); throw CheckError.failed("unsafe stored source accepted") }
            catch is DarvisError { }
        }
        var partial = report; partial.candidates[1].issue = "unverified"
        do { _ = try ResearchOpenCommand.parse(question, report: partial); throw CheckError.failed("partial result accepted") }
        catch is DarvisError { }
        print("PASS: ambiguous, negative, compound, injected and unsafe-source opens rejected")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-open-check-\(UUID().uuidString)")
        let store = try TaskStore(directory: directory)
        let seed = try await store.submit(.init(kind: .research, prompt: "research Alpha Beta", target: "공개 웹"))
        let parent = try await store.update(seed.id, generation: 0, status: .completed, research: report)
        let request = TaskRequest(kind: .browser, prompt: question, target: "Chrome", parentTaskID: parent.id, browserAction: expected)
        let saved = try await store.submit(request)
        _ = try await store.update(saved.id, generation: 0, status: .completed, result: "Synthetic acknowledgement; no browser opened")
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Source open check") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            let replay = try await remote.followUp(parent.id, text: question, requestID: request.requestID)
            try require(replay.id == saved.id && replay.kind == .browser && replay.browserAction == expected && replay.parentTaskID == parent.id,
                        "encrypted follow-up returns the saved browser receipt without model or project")
            for changed in ["첫 번째 제품 열어 줘", "두 번째 제품의 연결 방식을 더 알아봐"] {
                do { _ = try await host.followUp(parent.id, text: changed, requestID: request.requestID); throw CheckError.failed("changed replay accepted") }
                catch DarvisError.replayConflict { }
            }
            for text in ["그 제품 열어 줘", "3번 열어 줘", "두 번째 제품 열지 마"] {
                do { _ = try await remote.followUp(parent.id, text: text, requestID: UUID()); throw CheckError.failed("invalid RPC open accepted") }
                catch is DarvisError { }
            }
            var forged = request; forged.requestID = UUID()
            do { _ = try await host.submit(forged); throw CheckError.failed("forged parent on submit accepted") }
            catch DarvisError.invalidRequest { }
            let unchanged = await store.get(parent.id)
            try require(await store.all().count == 2 && unchanged == parent, "invalid opens do not persist or modify the comparison")
            let unfinished = try await store.submit(.init(kind: .research, prompt: "research Gamma Delta", target: "공개 웹"))
            do { _ = try await host.followUp(unfinished.id, text: question, requestID: UUID()); throw CheckError.failed("unfinished parent accepted") }
            catch is DarvisError { }
            _ = try await store.cancel(unfinished.id)
            _ = try await store.update(unfinished.id, generation: 1, status: .cancelled)
            var cancelledRequest = request; cancelledRequest.requestID = UUID()
            let cancelledSeed = try await store.submit(cancelledRequest)
            let cancelled = try await store.cancel(cancelledSeed.id)
            _ = try await store.update(cancelled.id, generation: cancelled.generation, status: .cancelled)
            try require(try await remote.followUp(parent.id, text: question, requestID: cancelledRequest.requestID).status == .cancelled,
                        "cancelled request cannot reopen the source on retry")
            let restarted = try TaskStore(directory: directory)
            let restored = HostClient(store: restarted, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
            let again = try await restored.followUp(parent.id, text: question, requestID: request.requestID)
            try require(again == replay, "restart preserves parent and exact destination without reopening")
            await listener.stop()
        } catch { await listener.stop(); throw error }
        print("DARVIS_RESEARCH_OPEN_OK")
    }

    static func researchOpenLiveCheck(_ input: URL) async throws {
        let records = try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: input))
        guard records.allSatisfy({ $0.status.isTerminal }),
              let parent = records.first(where: { $0.kind == .research && $0.canFollowUp && ($0.research?.candidates.count ?? 0) >= 2 }),
              let report = parent.research else { throw CheckError.failed("a completed real comparison is required") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-open-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("tasks.json"), options: .withoutOverwriting)
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Source open live") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            let requestID = UUID(), prompt = "두 번째 제품 열어 줘"
            let task = try await remote.followUp(parent.id, text: prompt, requestID: requestID)
            let final = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
            try require(final.status == .completed && final.kind == .browser && final.parentTaskID == parent.id &&
                        final.browserAction?.value == report.candidates[1].page?.sourceURL.absoluteString,
                        "real encrypted follow-up hands selected source to Chrome")
            try require(await store.get(parent.id) == parent, "real source-open preserves comparison")
            try require(try await remote.followUp(parent.id, text: prompt, requestID: requestID).id == task.id, "real retry returns one receipt")
            print("DESTINATION \(final.browserAction!.value)")
            print("EVIDENCE_STORE \(directory.path)")
            print("DARVIS_RESEARCH_OPEN_LIVE_OK")
            await listener.stop()
        } catch { await listener.stop(); throw error }
    }
}
