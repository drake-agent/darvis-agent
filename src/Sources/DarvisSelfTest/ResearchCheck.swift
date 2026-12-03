import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func researchSourcesLiveCheck() async throws {
        for address in ["127.0.0.1", "10.0.0.1", "169.254.169.254", "172.16.0.1", "192.168.1.1", "100.64.0.1", "224.0.0.1", "::1", "fc00::1", "fe80::1", "::ffff:127.0.0.1", "2001:db8::1", "2002:7f00:1::"] {
            try require(!PublicSourceNetwork.isPublicAddress(address), "non-public address blocked: \(address)")
        }
        try require(PublicSourceNetwork.isPublicAddress("93.184.216.34") && PublicSourceNetwork.isPublicAddress("2606:2800:220:1:248:1893:25c8:1946"), "public IPv4 and IPv6 accepted")
        do {
            try await PublicSourceNetwork.validate(URL(string: "https://127.0.0.1.nip.io/")!)
            throw CheckError.failed("Public hostname resolving to loopback accepted")
        } catch is DarvisError { print("PASS: public hostname resolving to loopback rejected before HTTP") }
        let json = researchJSON.replacingOccurrences(of: "https://example.com/a", with: "https://example.com/")
            .replacingOccurrences(of: "https://example.com/b", with: "https://example.org/")
            .replacingOccurrences(of: "Quiet keys.", with: "This domain is for use in documentation examples")
        let result = try await ResearchVerifier.verify(ResearchDraft.decode(json))
        try require(result.isComplete, "two real public pages contain the cited evidence")
        for source in result.candidates {
            print("SOURCE \(source.page!.sourceURL.absoluteString) fetchedAt=\(source.page!.fetchedAt.ISO8601Format())")
        }
        print("DARVIS_RESEARCH_SOURCES_LIVE_OK: fetch and quote matching only; no model search or product comparison")
    }
    static func researchCheck() async throws {
        setbuf(stdout, nil)
        try require(try ResearchCommand.parse("조용한 키보드 검색해서 비교해 줘") == "조용한 키보드", "explicit comparison routes without a project")
        try require(try ResearchCommand.parse("크롬에서 키보드 검색해 줘") == nil, "browser search keeps its existing behavior")
        try require(try ResearchCommand.parse("research keyboards") == "keyboards", "English research command")
        do {
            _ = try ResearchDraft.decode(#"{"error":"insufficient evidence"}"#)
            throw CheckError.failed("insufficient evidence accepted")
        } catch DarvisError.unsupported(let message) {
            try require(message.contains("근거 부족"), "insufficient evidence gives actionable guidance without a report")
        }
        let draft = try ResearchDraft.decode(Self.researchJSON)
        let full = try await ResearchVerifier.verify(draft) { url in
            .init(title: "Synthetic source", sourceURL: url, text: "Quiet keys.\n\nBluetooth connection.")
        }
        try require(full.isComplete && full.readableCount == 2 && full.summary == draft.summary, "comparison retains fetched evidence and summary")
        let partial = try await ResearchVerifier.verify(draft) { url in
            .init(title: "Synthetic source", sourceURL: url, text: url.path == "/a" ? "Quiet keys." : "Different source content")
        }
        try require(!partial.isComplete && partial.summary == nil && partial.candidates[1].points.isEmpty && partial.candidates[1].issue != nil,
                    "unmatched quote hides claims and recommendation")
        do {
            _ = try ResearchDraft.decode(Self.researchJSON.replacingOccurrences(of: "https://example.com/a", with: "http://127.0.0.1/a"))
            throw CheckError.failed("unsafe research source accepted")
        } catch is DarvisError { }
        do {
            let samePage = URL(string: "https://example.org/final")!
            let collapsed = try await ResearchVerifier.verify(draft) { _ in
                WebPageContent(
                    title: "최종 출처",
                    sourceURL: samePage,
                    text: "Quiet keys."
                )
            }

            try require(
                collapsed.readableCount == 1
                    && !collapsed.isComplete
                    && collapsed.summary == nil,
                "two redirects to one page cannot support a two-source recommendation"
            )
            try require(
                collapsed.candidates[0].page?.sourceURL == samePage
                    && collapsed.candidates[0].points == draft.candidates[0].points
                    && collapsed.candidates[1].page == nil
                    && collapsed.candidates[1].points.isEmpty
                    && collapsed.candidates[1].issue?.contains("중복") == true,
                "the first source stays visible and the duplicate loses its claims"
            )

            let distinct = try await ResearchVerifier.verify(draft) { url in
                WebPageContent(
                    title: "최종 출처",
                    sourceURL: URL(
                        string: "https://example.org/final" + url.path
                    )!,
                    text: "Quiet keys."
                )
            }
            try require(
                distinct.isComplete
                    && distinct.readableCount == 2
                    && distinct.summary == draft.summary
                    && distinct.candidates.map { $0.page?.sourceURL.absoluteString }
                        == [
                            "https://example.org/final/a",
                            "https://example.org/final/b"
                        ],
                "distinct final pages retain both sourced claims and the recommendation"
            )
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-research-\(UUID().uuidString)")
        let store = try TaskStore(directory: root)
        let request = TaskRequest(kind: .research, prompt: "키보드 검색해서 비교해 줘", target: "공개 웹")
        let record = try await store.submit(request)
        _ = try await store.update(record.id, generation: 0, status: .completed, research: full)
        let restored = try TaskStore(directory: root)
        try require(await restored.get(record.id)?.research == full, "research evidence survives restart")
        try require(try await restored.submit(request).id == record.id, "comparison replay cannot create a second task")
        print("EVIDENCE_STORE \(root.path)")
        print("DARVIS_RESEARCH_CORE_OK")
        print("DARVIS_RESEARCH_OK")
    }

    static var researchJSON: String { #"""
{"summary":"조용한 키를 기준으로 후보 둘을 비교했어요.","candidates":[{"name":"후보 A","sourceURL":"https://example.com/a","points":[{"label":"소음","value":"조용한 키를 사용해요.","quote":"Quiet keys."}]},{"name":"후보 B","sourceURL":"https://example.com/b","points":[{"label":"소음","value":"조용한 키를 사용해요.","quote":"Quiet keys."}]}],"caveats":["가격과 재고는 확인하지 않았어요."]}
"""# }

}
