import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func memoryToolGateCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-memory-tool-gate-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let (tools, _, _) = try await gateFixture(root.appendingPathComponent("approval"))
        let remember = await tools.approval(for: .remember("서울로 이사함"))
        try require(remember != nil, "remember asks for an on-screen confirmation")
        if let remember { try gateApprovalShape(remember, command: "기억하기: 서울로 이사함", tool: "remember") }

        let forget = await tools.approval(for: .forget("부산"))
        try require(forget != nil, "forget asks for an on-screen confirmation")
        if let forget { try gateApprovalShape(forget, command: "기억 잊기: '부산'가 들어간 기억 모두", tool: "forget") }

        let refusals: [(String, ConversationTools.Confirm?)] = [
            ("declined", { _ in .declined }), ("expired", { _ in .expired }), ("no confirmer", nil)
        ]
        for call in [ConversationToolCall.forget("부산"), .remember("서울로 이사함")] {
            for (name, confirm) in refusals {
                let directory = root.appendingPathComponent("\(call)-\(name)".replacingOccurrences(of: " ", with: "-"))
                let (tools, memory, proposals) = try await gateFixture(directory)
                let file = directory.appendingPathComponent("memory.json")
                let before = try Data(contentsOf: file)
                let version = await memory.snapshot().version
                var result: String?
                var thrown: Error?
                do { result = try await tools.performConfirmed(call, confirm: confirm) } catch { thrown = error }
                switch name {
                case "declined": try require(result == ConversationTools.declined, "\(call) declined returns the declined text")
                case "expired": try require(result == ConversationTools.expired, "\(call) expired returns the expired text")
                default:
                    try require(result == nil && "\(thrown.map { "\($0)" } ?? "")".contains("화면에서 확인을 받을 수 없어 실행하지 않았어요."),
                                "\(call) with no confirmer throws the cannot-confirm error")
                }
                let after = try Data(contentsOf: file)
                let afterVersion = await memory.snapshot().version
                let sent = await proposals.entries
                try require(after == before && afterVersion == version && sent.isEmpty,
                            "\(call) \(name): memory.json byte-identical, version unchanged, no estate proposal")
            }
        }

        do {
            let (tools, memory, proposals) = try await gateFixture(root.appendingPathComponent("accept-forget"))
            let text = try await tools.performConfirmed(.forget("부산"), confirm: { _ in .accepted })
            let facts = await memory.snapshot().facts.map(\.text)
            let sent = await proposals.entries
            try require(text == "잊었어요: 기본 도시는 부산; 부산 사투리를 좋아함" && facts == ["이름은 Alex"]
                        && sent.count == 2 && sent.allSatisfy { $0.kind == .forget }
                        && Set(sent.map(\.fact.text)) == ["기본 도시는 부산", "부산 사투리를 좋아함"],
                        "accepted forget removes exactly the two 부산 facts and sends 2 .forget proposals")
        }
        do {
            let (tools, memory, proposals) = try await gateFixture(root.appendingPathComponent("accept-remember"))
            let text = try await tools.performConfirmed(.remember("서울로 이사함"), confirm: { _ in .accepted })
            let facts = await memory.snapshot().facts.map(\.text)
            let sent = await proposals.entries
            try require(text == "기억했어요: 서울로 이사함" && facts.last == "서울로 이사함" && facts.count == 4
                        && sent.count == 1 && sent.first?.kind == .remember && sent.first?.fact.text == "서울로 이사함",
                        "accepted remember stores the fact and sends 1 .remember proposal")
        }

        for call in [ConversationToolCall.weather(""), .recall("부산"), .openApp(.notes)] {
            try await require(tools.approval(for: call) == nil, "still runs without a confirmation: \(call)")
        }
        print("DARVIS_MEMORY_TOOL_GATE_OK")
    }

    private actor RecordingProposer: MemoryProposing {
        private(set) var entries: [MemoryProposal] = []
        func propose(_ proposal: MemoryProposal) async { entries.append(proposal) }
    }

    private static func gateFixture(_ directory: URL) async throws -> (ConversationTools, ConversationMemory, RecordingProposer) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let memory = ConversationMemory(directory: directory)
        for fact in ["기본 도시는 부산", "부산 사투리를 좋아함", "이름은 Alex"] { _ = try await memory.remember(fact) }
        let proposals = RecordingProposer()
        return (ConversationTools(memory: memory, proposer: proposals), memory, proposals)
    }

    private static func gateApprovalShape(_ approval: CodexApprovalRequest, command: String, tool: String) throws {
        try approval.validate()
        try require(approval.kind == .browser && approval.command == command && approval.cwd == "Darvis 기억"
                    && approval.reason == "Darvis 대화에서 요청한 동작이에요." && approval.standing == nil
                    && abs(approval.expiresAt.timeIntervalSinceNow - 60) < 2 && !CallApproval.offersStanding(approval),
                    "\(tool) approval is a validated .browser card on Darvis 기억 with the exact words, 60 s, no standing: \(approval.command ?? "")")
    }
}
