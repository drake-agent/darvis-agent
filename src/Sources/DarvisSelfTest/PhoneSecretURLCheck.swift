import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func phoneSecretURLCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-phone-secret-urls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/true"), allowedProjects: [root], approvalDirectory: root)
        let sentinel = ["zq", "7fx", "9kd", "w2v"].joined()
        let key = ["to", "ken"].joined()
        func tokenURL(_ path: String, _ value: String = sentinel) -> URL { URL(string: "https://site.example/\(path)?\(key)=\(value)")! }
        let paths = ["pw-reset-page", "pw-reset-read", "magic-login-a", "magic-login-b", "candidate-read", "screen-reset"]

        let pageURL = tokenURL(paths[0])
        let readURL = tokenURL(paths[1])
        let readTask = try await store.submit(.init(kind: .readPage, prompt: "이 페이지 읽어 줘", pageURL: pageURL))
        _ = try await store.update(readTask.id, generation: 0, status: .completed, result: "읽었어요",
                                   page: WebPageContent(title: "비밀번호 재설정", sourceURL: readURL, text: "새 비밀번호를 정하세요"))

        let plainURL = URL(string: "https://example.com/a")!
        let plainTask = try await store.submit(.init(kind: .readPage, prompt: "이 페이지 읽어 줘", pageURL: plainURL))
        _ = try await store.update(plainTask.id, generation: 0, status: .completed, result: "읽었어요",
                                   page: WebPageContent(title: "예시", sourceURL: plainURL, text: "평범한 글"))

        let firstSource = tokenURL(paths[2], sentinel + "1")
        let secondSource = URL(string: "https://site.example/\(paths[2])?\(key)=\(sentinel)2")!
        let thirdSource = tokenURL(paths[3])
        let candidatePage = tokenURL(paths[4])
        let research = ResearchResult(summary: "비교했어요", candidates: [
            ResearchSource(name: "A", sourceURL: firstSource, points: []),
            ResearchSource(name: "B", sourceURL: secondSource, points: []),
            ResearchSource(name: "C", sourceURL: thirdSource, points: [],
                           page: WebPageContent(title: "C", sourceURL: candidatePage, text: "본문")),
            ResearchSource(name: "D", sourceURL: plainURL, points: [])
        ], caveats: [])
        let researchTask = try await store.submit(.init(kind: .research, prompt: "두 곳 비교해 줘"))
        _ = try await store.update(researchTask.id, generation: 0, status: .completed, research: research)

        let screenURL = tokenURL(paths[5]).absoluteString
        let plan = WorkPlan(goal: "보이는 창 읽기", steps: [.init(id: 1, title: "창 읽기", kind: .readWindow, instruction: "보이는 창 읽기")])
        var planRequest = TaskRequest(kind: .workPlan, prompt: plan.goal)
        planRequest.workPlan = plan
        let planTask = try await store.submit(planRequest)
        _ = try await store.update(planTask.id, generation: 0, status: .running)
        var state = WorkPlanState(plan: plan)
        state.results[0].status = .completed
        state.results[0].screenEvidence = ScreenEvidence(url: screenURL, title: "재설정", regions: [], viewports: 1, complete: true)
        _ = try await store.updateWorkPlan(planTask.id, generation: 0, state: state)

        let forbidden = [sentinel] + paths + [key]
        func clean(_ reply: HostReply, _ label: String) throws {
            let wire = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
            for piece in forbidden { try require(!wire.contains(piece), "\(label) holds no sentinel, path or query (\(piece))") }
        }
        let listed = try await phoneURLReply(.listIncludingWorkPlans(offset: 0), host: host)
        guard case .tasks(let page, _) = listed else { throw CheckError.failed("list reply") }
        try clean(listed, "list reply")
        let snapshot = try await phoneURLReply(.taskSnapshot(cursor: nil), host: host)
        guard case .taskSnapshot(let snapshotPage) = snapshot else { throw CheckError.failed("snapshot reply") }
        try clean(snapshot, "snapshot reply")
        try require(snapshotPage.records.count == page.count, "snapshot lists every task")
        for id in [readTask.id, researchTask.id, planTask.id] {
            let reply = try await phoneURLReply(.cancel(id), host: host)
            guard case .task = reply else { throw CheckError.failed("task reply") }
            try clean(reply, "task reply")
        }

        let shownRead = page.first { $0.id == readTask.id }
        try require(shownRead != nil && shownRead?.pageURL == nil, "a secret page URL is dropped")
        try require(shownRead?.page?.sourceURL.host == "site.example" && shownRead?.page?.sourceURL.path.isEmpty == true
                    && shownRead?.page?.sourceURL.query == nil, "a secret page source keeps only scheme and host")
        let shownPlain = page.first { $0.id == plainTask.id }
        try require(shownPlain?.pageURL?.absoluteString == plainURL.absoluteString
                    && shownPlain?.page?.sourceURL.absoluteString == plainURL.absoluteString, "a harmless URL arrives exact")
        let candidates = page.first { $0.id == researchTask.id }?.research?.candidates ?? []
        try require(candidates.count == 4 && Set(candidates.map(\.id)).count == 4, "research candidates keep distinct ids on the phone")
        try require(candidates[0].id != candidates[1].id, "two hidden candidates on one host stay distinct")
        try require(candidates.prefix(3).allSatisfy { $0.sourceURL.path.isEmpty && $0.sourceURL.query == nil && $0.sourceURL.user == nil },
                    "hidden research sources keep no path or query")
        try require(candidates[2].page?.sourceURL.path.isEmpty == true, "a candidate's page source is hidden")
        try require(candidates[3].sourceURL.absoluteString == plainURL.absoluteString, "a harmless research source stays exact")
        let shownScreen = page.first { $0.id == planTask.id }?.workPlan?.results.first?.screenEvidence?.url
        try require(shownScreen == "https://site.example", "screen evidence keeps only scheme and host")

        let storedRead = await store.get(readTask.id)
        let storedResearch = await store.get(researchTask.id)?.research
        let storedScreen = await store.get(planTask.id)?.workPlan?.results.first?.screenEvidence?.url
        try require(storedRead?.pageURL == pageURL && storedRead?.page?.sourceURL == readURL, "the store keeps the page URLs")
        try require(storedResearch == research, "the store keeps the research URLs")
        try require(storedScreen == screenURL, "the store keeps the screen evidence URL")
        print("PHONE_SECRET_URLS_OK")
    }

    private static func phoneURLReply(_ call: HostCall, host: HostClient) async throws -> HostReply {
        let data = try JSONEncoder().encode(call)
        let reply = try await HostRPC.handle(data, client: host)
        return try JSONDecoder().decode(HostReply.self, from: reply)
    }
}
