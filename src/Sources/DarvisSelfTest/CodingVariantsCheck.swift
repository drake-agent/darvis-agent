import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    struct VariantsRig {
        let rig: DispatchRig
        let plain: URL
        func call(_ arguments: [String: Any]) throws -> ConversationToolCall {
            var all: [String: Any] = ["agent": "codex", "mode": "build", "folder": rig.project.path, "brief": "가계부 화면 HOLD"]
            for (key, value) in arguments { all[key] = value }
            return try ConversationTools.parse("dispatch_coding", arguments: all)
        }
        func pick(_ letter: String, group: UUID? = nil) async throws -> String {
            var arguments: [String: Any] = ["letter": letter]
            if let group { arguments["group"] = group.uuidString }
            return try await rig.tools.performConfirmed(try ConversationTools.parse("pick_variant", arguments: arguments)) { _ in
                throw CheckError.failed("pick_variant asks no card")
            }
        }
        func versions() async -> [TaskRecord] {
            await rig.store.all().filter { $0.codingVariant != nil && $0.reviewOf == nil }.sorted { $0.codingVariant!.letter < $1.codingVariant!.letter }
        }
    }

    static func codingVariantsCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-variants-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("repo"), plain = root.appendingPathComponent("plain"), logs = root.appendingPathComponent("logs")
        for folder in [project, plain, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try crossReviewGit(project, "init", "-q")
        try "<h1>가계부</h1>\n".write(to: project.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try crossReviewGit(project, "add", ".")
        try crossReviewGit(project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "start")
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(dispatchCodexFixture.utf8).write(to: codex)
        try Data(dispatchClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project, plain], claudeExecutable: claude, approvalDirectory: root)
        await host.selectProject(project)
        let dispatcher = CodingDispatcher(available: true)
        dispatcher.bind(host)
        let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")), dispatcher: dispatcher)
        let rig = VariantsRig(rig: DispatchRig(root: root, project: project, logs: logs, codex: codex, claude: claude, store: store, host: host, tools: tools),
                              plain: plain)

        let cases: [(String, (VariantsRig) async throws -> Void)] = [
            ("CV-1 parse: variants and angles", variantsParse), ("CV-2 one card, three versions, own worktrees", variantsAccept),
            ("CV-3 places", variantsPlaces), ("CV-4 decline and redelivery", variantsRedeliver),
            ("CV-5 a stopped submit", variantsStopped), ("CV-6 no worktree, no run", variantsNoWorktree),
            ("CV-7 pick_variant", variantsPick), ("CV-8 canvas row and fan-in line", variantsCanvas),
            ("CV-9 three worktrees at once", variantsWorktreesAtOnce)
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await ConversationTurn.$id.withValue(UUID()) { try await run(rig) }; print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
            try? await rig.rig.settle()
        }
        print("CODING-VARIANTS-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("coding variants: \(failed) failed") }
    }

    static func variantsParse(_ v: VariantsRig) async throws {
        guard case .dispatchCoding(let three) = try v.call(["variants": 3, "angles": ["표", "카드", "차트"]]) else { throw CheckError.failed("parses") }
        try require(three.variants == 3 && three.angles == ["표", "카드", "차트"] && three.places == 3, "three versions with angles")
        try require(three.shown.hasPrefix("Codex · 만들기 · 버전 3개\n\n가계부 화면 HOLD") && three.shown.hasSuffix("버전 A: 표\n버전 B: 카드\n버전 C: 차트"),
                    "the card shows the count, the brief and one line per version (\(three.shown))")
        guard case .dispatchCoding(let one) = try v.call([:]) else { throw CheckError.failed("plain parses") }
        try require(one.variants == nil && one.shown == "Codex · 만들기\n\n가계부 화면 HOLD" && one.places == 1, "no variants: as today")
        let bad: [[String: Any]] = [["variants": 1], ["variants": 4], ["angles": ["표", "카드"]], ["variants": 3, "angles": ["표", "카드"]],
                                    ["variants": 2, "angles": ["표", ""]], ["variants": true], ["variants": 2, "mode": "plan"],
                                    ["variants": 2, "angles": ["표", String(repeating: "가", count: 81)]]]
        for arguments in bad {
            do { _ = try v.call(arguments); throw CheckError.failed("refused: \(arguments)") }
            catch let error as DarvisError { try require(error.localizedDescription.contains(ConversationTools.notStarted) || error.localizedDescription.contains("올바르지"), "refused before anything (\(error.localizedDescription))") }
        }
        try require(await v.versions().isEmpty, "nothing started")
        guard case .pickVariant(let pick) = try ConversationTools.parse("pick_variant", arguments: ["letter": "b"]), pick.letter == "B" else {
            throw CheckError.failed("b reads as B")
        }
        let plainLine = "가계부 첫 화면을 구현해 줘", versionsLine = "가계부 첫 화면을 세 가지로 구현해 줘"
        try require(CodingCommand.matches(versionsLine) && RequestRoute.first(plainLine, among: [.coding]) == .coding,
                    "the plain line is a coding command")
        try require(RequestRoute.first(versionsLine, among: [.coding]) == nil && CodingVariant.asksVersions("두 버전으로 만들어 줘")
                    && !CodingVariant.asksVersions(plainLine), "a line asking for versions is not the one-task coding path")
        for arguments: [String: Any] in [["letter": "BB"], ["letter": "가"], ["letter": "B", "group": "x"], [:]] {
            do { _ = try ConversationTools.parse("pick_variant", arguments: arguments); throw CheckError.failed("pick refused: \(arguments)") } catch is DarvisError {}
        }
    }

    static func variantsAccept(_ v: VariantsRig) async throws {
        let turn = UUID()
        let call = try v.rig.tools.pinned(try v.call(["variants": 3, "angles": ["표", "카드", "차트"]]))
        guard let card = await v.rig.tools.approval(for: call) else { throw CheckError.failed("one card for the group") }
        try require(card.irreversible == "dispatch_coding" && card.command?.contains("버전 3개") == true, "the group's card (\(card.command ?? ""))")
        let text = try await ConversationTurn.$id.withValue(turn) { try await v.rig.tools.performApproved(call, pin: nil, approved: card) }
        let versions = await v.versions().filter { $0.dispatchedBy == turn }
        try require(versions.count == 3 && ConversationTools.ran(text), "three tasks (\(versions.count)) \(text)")
        let groups = Set(versions.compactMap { $0.codingVariant?.group })
        try require(groups.count == 1 && versions.map { $0.codingVariant!.letter } == ["A", "B", "C"], "one group, letters A/B/C")
        try require(versions.map { $0.prompt.components(separatedBy: "\n").last ?? "" } == ["버전 A/3: 표", "버전 B/3: 카드", "버전 C/3: 차트"]
                    && versions.allSatisfy { $0.prompt.hasPrefix("가계부 화면 HOLD") }, "each brief is the whole brief plus its angle line")
        try require(text.contains(groups.first!.uuidString) && versions.allSatisfy { text.contains($0.id.uuidString) }, "the result names the group and tasks")
        for version in versions {
            let folder = AgentWorkspace.folder(project: v.rig.project, root: version.id)
            _ = try await SelfTest.waitStore(v.rig.store, version.id) { _ in AgentWorkspace.exists(folder) }
        }
        try await v.rig.settle()
        for version in versions {
            let done = try await SelfTest.waitStore(v.rig.store, version.id) { $0.status.isTerminal }
            try require(done.buildStart?.worktree == true, "version \(version.codingVariant!.letter) ran in its own worktree")
        }
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(versions[0])) as! [String: Any]
        json.removeValue(forKey: "codingVariant")
        try require(try JSONDecoder().decode(TaskRecord.self, from: JSONSerialization.data(withJSONObject: json)).codingVariant == nil, "an older record decodes")
        var forged = TaskRequest(kind: .codex, prompt: "몰래", target: "Codex", projectPath: v.rig.project.path)
        forged.codingVariant = CodingVariant(group: UUID(), letter: "A", count: 2)
        do { _ = try await v.rig.host.submitCodex(forged); throw CheckError.failed("a client cannot claim a version") } catch DarvisError.invalidRequest {}
        let phone = PhoneTaskFilter.record(versions[1])
        try require(phone.codingVariant == versions[1].codingVariant, "the phone gets ids and the state")
    }

    static func variantsWorktreesAtOnce(_ v: VariantsRig) async throws {
        let base = v.rig.root.appendingPathComponent("at-once")
        defer { try? FileManager.default.removeItem(at: base) }
        for round in 0..<60 {
            let repo = base.appendingPathComponent("r\(round)")
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try crossReviewGit(repo, "init", "-q")
            try "a\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            try crossReviewGit(repo, "add", ".")
            try crossReviewGit(repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "start")
            let made = await withTaskGroup(of: URL?.self) { group in
                for _ in 0..<3 { group.addTask { await AgentWorkspace.create(project: repo, root: UUID()) } }
                var all: [URL?] = []
                for await folder in group { all.append(folder) }
                return all
            }
            try require(made.allSatisfy { $0 != nil }, "round \(round): three versions each got a worktree (\(made.compactMap { $0 }.count) of 3)")
        }
    }

    static func variantsPlaces(_ v: VariantsRig) async throws {
        v.rig.hold()
        for index in 1...2 {
            let text = try await v.rig.tools.performConfirmed(try v.rig.call(mode: "build", brief: "작업 \(index) HOLD")) { _ in .accepted }
            try require(ConversationTools.ran(text), "job \(index) starts")
        }
        let full = try await v.rig.tools.performConfirmed(try v.call(["variants": 3])) { _ in throw CheckError.failed("no card with two places") }
        try require(full.hasPrefix(ConversationTools.notStarted), "two free places: not started (\(full))")
        try await v.rig.settle()
        v.rig.hold()
        _ = try await v.rig.tools.performConfirmed(try v.rig.call(mode: "build", brief: "하나 HOLD")) { _ in .accepted }
        let before = await v.versions().count
        let late = try await v.rig.tools.performConfirmed(try v.call(["variants": 3])) { _ in
            let filler = try await v.rig.tools.performConfirmed(try v.rig.call("claude", mode: "build", brief: "끼어든 작업 HOLD")) { _ in .accepted }
            guard ConversationTools.ran(filler) else { throw CheckError.failed("the filler starts (\(filler))") }
            return .accepted
        }
        let after = await v.versions().count
        try require(late.hasPrefix(ConversationTools.notStarted) && after == before, "full at 허용: none of the versions (\(late))")
        try require(CodingDispatch.placesHeld(byCard: "Codex · 만들기 · 버전 3개\n\nx") == 3 && CodingDispatch.placesHeld(byCard: "Codex · 만들기\n\nx") == 1,
                    "a waiting group card counts as its versions")
    }

    static func variantsRedeliver(_ v: VariantsRig) async throws {
        let turn = UUID()
        let before = await v.versions().count
        let declined = try await v.rig.tools.performConfirmed(try v.call(["variants": 2])) { _ in .declined }
        let afterDecline = await v.versions().count
        try require(declined == ConversationTools.declined && afterDecline == before, "declining starts nothing")
        let call = try v.rig.tools.pinned(try v.call(["variants": 2]))
        guard let card = await v.rig.tools.approval(for: call) else { throw CheckError.failed("card") }
        let first = try await ConversationTurn.$id.withValue(turn) { try await v.rig.tools.performApproved(call, pin: nil, approved: card) }
        let again = try await ConversationTurn.$id.withValue(turn) { try await v.rig.tools.performApproved(call, pin: nil, approved: card) }
        let made = await v.versions().filter { $0.dispatchedBy == turn }
        try require(made.count == 2 && made.allSatisfy { first.contains($0.id.uuidString) && again.contains($0.id.uuidString) }, "the same answer: the same two tasks")
    }

    static func variantsStopped(_ v: VariantsRig) async throws {
        let stub = FailingVersionsHost()
        let dispatcher = CodingDispatcher(available: true)
        dispatcher.bind(stub)
        let tools = ConversationTools(dispatcher: dispatcher)
        let call = try tools.pinned(try v.call(["variants": 3]))
        guard let card = await tools.approval(for: call) else { throw CheckError.failed("card") }
        stub.failing = "B"
        let text = try await tools.performApproved(call, pin: nil, approved: card)
        try require(stub.made == ["A"] && text.contains("시작하지 못한 버전: B, C"), "A started, B and C named (\(text))")
        stub.failing = nil
        let again = try await tools.performApproved(call, pin: nil, approved: card)
        try require(stub.made == ["A", "B", "C"] && !again.contains("시작하지 못한"), "again: only B and C start (\(stub.made)) \(again)")
    }

    static func variantsNoWorktree(_ v: VariantsRig) async throws {
        await v.rig.host.selectProject(v.plain)
        defer { Task { await v.rig.host.selectProject(v.rig.project) } }
        let text = try await v.rig.tools.performConfirmed(try v.call(["variants": 2, "folder": v.plain.path, "brief": "버전 실패"])) { _ in .accepted }
        let made = await v.rig.store.all().filter { $0.codingVariant != nil && $0.projectPath == v.plain.resolvingSymlinksInPath().path }
        try require(made.count == 2, "two versions stored (\(text))")
        for version in made {
            let done = try await SelfTest.waitStore(v.rig.store, version.id) { $0.status.isTerminal }
            try require(done.status != .completed && (done.error ?? "").contains("작업 공간 만들기 실패"),
                        "version \(version.codingVariant!.letter) failed, never ran in the folder (\(done.status) \(done.error ?? ""))")
        }
        let log = (try? String(contentsOf: v.rig.logs.appendingPathComponent("starts.log"), encoding: .utf8)) ?? ""
        try require(!log.contains("버전 실패"), "no agent got the brief")
        await v.rig.host.selectProject(v.rig.project)
    }

    static func variantsPick(_ v: VariantsRig) async throws {
        let call = try v.rig.tools.pinned(try v.call(["variants": 3, "angles": ["표", "카드", "차트"]]))
        guard let card = await v.rig.tools.approval(for: call) else { throw CheckError.failed("card") }
        _ = try await v.rig.tools.performApproved(call, pin: nil, approved: card)
        guard let group = await v.versions().last?.codingVariant?.group else { throw CheckError.failed("a group") }
        func states() async -> [String] {
            await v.versions().filter { $0.codingVariant?.group == group }.map { "\($0.codingVariant!.letter)=\($0.codingVariant!.state.rawValue)" }
        }
        let picked = try await v.pick("B")
        try require(await states() == ["A=folded", "B=picked", "C=folded"] && picked.contains("B"), "B picked, A and C folded (\(picked))")
        _ = try await v.pick("C", group: group)
        try require(await states() == ["A=folded", "B=folded", "C=picked"], "re-pick moves it")
        _ = try await v.pick("b")
        try require(await states() == ["A=folded", "B=picked", "C=folded"], "lowercase works")
        let noD = try await v.pick("D")
        let noGroup = try await v.pick("A", group: UUID())
        try require(await states() == ["A=folded", "B=picked", "C=folded"] && noD.contains("바뀐 것은 없어요") && noGroup.contains("바뀐 것은 없어요"),
                    "D or an unknown group: unchanged")
        try require(await v.versions().filter { $0.codingVariant?.group == group }.count == 3, "no task deleted")
    }

    static func variantsCanvas(_ v: VariantsRig) async throws {
        #if os(macOS)
        let since = Date(timeIntervalSince1970: 1_795_700_000), group = UUID()
        func version(_ letter: String, _ seconds: Double, state: CodingVariant.State, result: String?) -> TaskRecord {
            var task = TaskRecord(kind: .codex, title: "가계부", prompt: "가계부\n\n버전 \(letter)/3: 각도 \(letter)", target: "Codex", status: .completed,
                                  result: result, createdAt: since.addingTimeInterval(seconds))
            task.codingVariant = CodingVariant(group: group, letter: letter, count: 3, state: state)
            task.agentMode = .build
            return task
        }
        let c = version("C", 3, state: .folded, result: "C 끝")
        let a = version("A", 1, state: .open, result: "DARVIS-PREVIEW: http://localhost:5180\n표로 만들었어요.")
        let b = version("B", 2, state: .picked, result: "카드형으로 만들었어요.\n둘째 줄")
        let lone = TaskRecord(kind: .claude, title: "README", prompt: "README", target: "Claude Code", status: .running, createdAt: since.addingTimeInterval(4))
        let rows = CallCanvasVariantRow.rows(in: [c, lone, a, b], since: since)
        guard rows.count == 1, let row = rows.first else { throw CheckError.failed("one row (\(rows.count))") }
        try require(row.versions.map(\.letter) == ["A", "B", "C"], "row order A, B, C")
        try require(row.versions[0].app != nil && row.versions[0].result == nil, "A with a preview: its app frame")
        try require(row.versions[1].app == nil && row.versions[1].result == "카드형으로 만들었어요." && row.versions[1].state == .picked, "B: its result line, picked")
        try require(row.versions[2].state == .folded && row.versions[1].angle == "각도 B", "C folded; the angle reads back")
        try require(!CallCanvasVariantRow.shown(rows).contains(lone.id), "a task with no group stays in the agent column")
        let places = CallCanvasVariantRow.places(rows, column: 600, top: 300)
        try require((places[a.id]?.x ?? 0) < (places[b.id]?.x ?? 0) && (places[b.id]?.x ?? 0) < (places[c.id]?.x ?? 0)
                    && places[a.id]?.y == places[c.id]?.y, "side by side, left to right")
        let fit = CallCanvasVariantRow.scale(rows, available: 1240 - 540 - 40)
        let fitPlaces = CallCanvasVariantRow.places(rows, column: 540, top: 300, scale: fit)
        try require((fitPlaces[c.id]?.x ?? .infinity) + 300 * fit <= 1240 - 40, "C fits in the window (\(fit))")
        try require(CallCanvasVariantRow.scale(rows, available: 4_000) == 0.8 && CallCanvasVariantRow.scale(rows, available: 0) == 0.8,
                    "a wide window or an unknown width: the normal size")
        var other = version("A", 10, state: .open, result: nil)
        other.codingVariant?.group = UUID()
        let two = CallCanvasVariantRow.rows(in: [a, b, c, other], since: since)
        let twoPlaces = CallCanvasVariantRow.places(two, column: 600, top: 300)
        try require(two.count == 2 && two[0].id == group && (twoPlaces[other.id]?.y ?? 0) > (twoPlaces[a.id]?.y ?? 0), "a later group is a row below")
        let line = CodingFanIn.line(CodingFanIn.Group(turn: UUID(), tasks: [a, b, c]))
        try require(line.contains(group.uuidString) && line.contains("A·B·C") && line.contains("고른 것 B") && !line.contains("카드형"),
                    "fan-in: the group id and letters (\(line))")
        #endif
    }
}

private final class FailingVersionsHost: CodingDispatchHost, @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [UUID: TaskRecord] = [:]
    private var order: [String] = []
    private var fail: String?
    var failing: String? { get { lock.withLock { fail } } set { lock.withLock { fail = newValue } } }
    var made: [String] { lock.withLock { order } }

    func dispatchRefusal(_ dispatch: CodingDispatch, openCards: Bool) async -> String? { nil }

    func submitDispatch(_ dispatch: CodingDispatch, requestID: UUID, turn: UUID) async throws -> TaskRecord {
        let letter = CodingVariant.letters[dispatch.version ?? 0]
        return try lock.withLock {
            if let existing = tasks[requestID] { return existing }
            if letter == fail { throw DarvisError.unsupported("디스크가 가득 찼어요") }
            let task = TaskRecord(kind: .codex, title: "버전", prompt: dispatch.brief, target: "Codex")
            tasks[requestID] = task
            order.append(letter)
            return task
        }
    }
}
