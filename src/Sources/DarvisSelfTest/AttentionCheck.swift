import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func attentionCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-attention-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project"), logs = root.appendingPathComponent("logs")
        for folder in [project, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(crossReviewCodexFixture.utf8).write(to: codex)
        try Data(crossReviewClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        try crossReviewGit(project, "init", "-q")
        try "first\n".write(to: project.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        try "risky.txt\n".write(to: project.appendingPathComponent(Attention.riskFileName), atomically: true, encoding: .utf8)
        try crossReviewGit(project, "add", ".")
        try crossReviewGit(project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root)
        let c = CrossReviewContext(root: root, project: project, logs: logs, codex: codex, claude: claude, store: store, host: host)

        let cases: [(String, (CrossReviewContext) async throws -> Void)] = [
            ("AT-1", { _ in try await attentionWholeFlag(root) }),
            ("AT-2", { _ in try attentionLookRules() }),
            ("AT-3", { _ in try attentionRiskGlobs(root) }),
            ("AT-4", { _ in try attentionSpotDraw() }),
            ("AT-5", { _ in try attentionRate() }),
            ("AT-6", { _ in try await attentionStore(root) }),
            ("AT-7", { _ in try attentionCardSelection() }),
            ("AT-8", { _ in try attentionTodayRows() }),
            ("AT-9", { _ in try attentionPhone() }),
            ("AT-10", attentionHostRuns),
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await run(c); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
        }
        print("ATTENTION-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("attention: \(failed) failed") }
        print("ATTENTION_OK")
    }

    static func attentionTask(id: UUID = UUID(), project: String = "/tmp/attention-project") -> TaskRecord {
        var task = TaskRecord(id: id, kind: .codex, title: "그리드 3칸", prompt: "그리드 3칸", target: "Codex", projectPath: project, status: .completed)
        task.agentOutcome = .succeeded
        task.crossReview = CrossReviewState(state: .clean)
        task.workReceipt = WorkReceipt(count: 1, added: 3, removed: 1, paths: ["a.txt"], preRun: [], whole: true)
        return task
    }

    static func attentionID(drawn: Bool, rate: Int = Attention.defaultRate) -> UUID {
        for n in 0..<10_000 {
            let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
            if Attention.drawn(id, rate: rate) == drawn { return id }
        }
        return UUID()
    }

    static func attentionWholeFlag(_ root: URL) async throws {
        func repo(_ name: String) throws -> URL {
            let folder = root.appendingPathComponent("whole-" + name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try crossReviewGit(folder, "init", "-q")
            try "one\ntwo\n".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            try Data([0x89, 0x50, 0x00, 0x01]).write(to: folder.appendingPathComponent("logo.png"))
            try crossReviewGit(folder, "add", ".")
            try crossReviewGit(folder, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
            return folder
        }
        func receipt(_ folder: URL, _ change: () throws -> Void, beforeRun: (() throws -> Void)? = nil) async throws -> WorkReceipt {
            try beforeRun?()
            let start = try crossReviewUnwrap(await AgentWorkspace.startState(folder, worktree: false), "start state")
            try change()
            let read = try crossReviewUnwrap(await AgentWorkspace.changes(folder, base: start.head, excluding: start.dirty, withDiff: false), "changes")
            return WorkReceipt.read(paths: read.paths, preRun: start.dirty, added: read.added, removed: read.removed,
                                    whole: !read.moved && read.unread == 0)
        }
        func judged(_ receipt: WorkReceipt) -> AttentionVerdict? {
            var task = attentionTask(id: attentionID(drawn: false))
            task.workReceipt = receipt
            return Attention.judge(task, risk: .none, rate: Attention.defaultRate)
        }

        let plainRepo = try repo("plain")
        let plain = try await receipt(plainRepo) {
            try "one\nTWO\nthree\n".write(to: plainRepo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            try "new\n".write(to: plainRepo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
            try Data().write(to: plainRepo.appendingPathComponent("empty.txt"))
        }
        try require(plain.whole == true && plain.count == 3 && plain.added == 3 && plain.removed == 1,
                    "a small plain change (a new empty file too) is whole: \(plain)")
        try require(judged(plain)?.kind == .quiet, "a whole, small, clean run with a clean review is quiet")

        var notWhole: [(String, WorkReceipt)] = []
        let many = (0..<(WorkReceipt.pathLimit + 1)).map { "f\($0).txt" }
        notWhole.append(("more paths than listed", WorkReceipt.read(paths: many, preRun: [], added: 1, removed: 0, whole: true)))
        let longName = String(repeating: "x", count: WorkReceipt.pathBytes + 1)
        notWhole.append(("a path too long to list", WorkReceipt.read(paths: ["a.txt", longName], preRun: [], added: 1, removed: 0, whole: true)))
        let dirtyRepo = try repo("dirty")
        notWhole.append(("a file changed before the run", try await receipt(dirtyRepo, {
            try "one\ntwo\nthree\n".write(to: dirtyRepo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        }, beforeRun: { try "alex\n".write(to: dirtyRepo.appendingPathComponent("mine.txt"), atomically: true, encoding: .utf8) })))
        notWhole.append(("no start state", WorkReceipt.missing(CrossReview.Reason.noStart)))
        let renameRepo = try repo("rename")
        notWhole.append(("a rename in the run", try await receipt(renameRepo) { try crossReviewGit(renameRepo, "mv", "a.txt", "moved.txt") }))
        let committedRename = try repo("rename-commit")
        notWhole.append(("a committed rename", try await receipt(committedRename) {
            try crossReviewGit(committedRename, "mv", "a.txt", "moved.txt")
            try crossReviewGit(committedRename, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "move")
        }))
        let plainMove = try repo("plain-move")
        notWhole.append(("an unstaged mv (a deletion and a new file)", try await receipt(plainMove) {
            try FileManager.default.moveItem(at: plainMove.appendingPathComponent("a.txt"), to: plainMove.appendingPathComponent("b.txt"))
        }))
        let binaryRepo = try repo("binary")
        notWhole.append(("a changed binary file", try await receipt(binaryRepo) {
            try Data([0x89, 0x50, 0x00, 0x02, 0x03]).write(to: binaryRepo.appendingPathComponent("logo.png"))
        }))
        let newBinaryRepo = try repo("new-binary")
        notWhole.append(("a new binary file", try await receipt(newBinaryRepo) {
            try Data([0x00, 0x01, 0x02]).write(to: newBinaryRepo.appendingPathComponent("blob.bin"))
        }))
        let unreadableRepo = try repo("unreadable")
        let locked = unreadableRepo.appendingPathComponent("locked.txt")
        notWhole.append(("an unreadable new file", try await receipt(unreadableRepo) {
            try "secret\n".write(to: locked, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        }))
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        for (label, receipt) in notWhole {
            try require(receipt.whole == false, "\(label): not whole (\(receipt))")
            let verdict = judged(receipt)
            try require(verdict?.kind == .look && verdict?.reason == .unknownChange, "\(label): look 바뀐 내용 모름 (\(String(describing: verdict)))")
        }
        var old = plain
        old.whole = nil
        try require(judged(old)?.reason == .unknownChange, "a receipt from before the flag is not whole: look 바뀐 내용 모름")
        var none = attentionTask(id: attentionID(drawn: false))
        none.workReceipt = nil
        try require(Attention.judge(none, risk: .none, rate: 5)?.reason == .unknownChange, "no receipt at all: look 바뀐 내용 모름")
        let decoded = try JSONDecoder().decode(WorkReceipt.self, from: Data(#"{"count":1,"added":1,"removed":0,"paths":["a.txt"],"preRun":[]}"#.utf8))
        try require(decoded.whole == nil, "a stored receipt without the flag decodes with none")
    }

    static func attentionLookRules() throws {
        let quietID = attentionID(drawn: false)
        func verdict(_ change: (inout TaskRecord) -> Void, risk: Attention.RiskRule = .none) -> AttentionVerdict? {
            var task = attentionTask(id: quietID)
            change(&task)
            return Attention.judge(task, risk: risk, rate: Attention.defaultRate)
        }
        let rules: [(String, Attention.Reason, (inout TaskRecord) -> Void, Attention.RiskRule)] = [
            ("failed", .failed, { $0.status = .failed; $0.crossReview = nil }, .none),
            ("said it failed", .failed, { $0.agentOutcome = .failed; $0.crossReview = nil }, .none),
            ("no outcome", .unreported, { $0.agentOutcome = nil; $0.crossReview = nil }, .none),
            ("review findings", .reviewFindings, { $0.crossReview = CrossReviewState(state: .findings) }, .none),
            ("review no verdict", .reviewNoVerdict, { $0.crossReview = CrossReviewState(state: .missing) }, .none),
            ("review saw part only", .reviewNoVerdict, { $0.crossReview = CrossReviewState(state: .clean, partial: true) }, .none),
            ("review not run", .reviewNotRun, { $0.crossReview = CrossReviewState(state: .notRun, reason: CrossReview.Reason.diffEmpty) }, .none),
            ("risk file", .riskFile, { _ in }, .patterns(["a.txt"])),
            ("risk list unreadable", .riskFile, { _ in }, .unreadable),
            ("risk list changed", .riskFile, { $0.workReceipt?.paths = ["a.txt", Attention.riskFileName]; $0.workReceipt?.count = 2 }, .patterns(["nothing"])),
            ("risk list deleted by the run", .riskFile, { $0.workReceipt?.paths = ["a.txt", Attention.riskFileName]; $0.workReceipt?.count = 2 }, .none),
            ("ended unconfirmed", .unreported, { $0.status = .unknown; $0.agentOutcome = nil; $0.crossReview = nil }, .none),
            ("no start state, so no review", .unknownChange, {
                $0.crossReview = CrossReviewState(state: .notRun, reason: CrossReview.Reason.noStart)
                $0.workReceipt = .missing(CrossReview.Reason.noStart) }, .none),
            ("big change", .bigChange, { $0.workReceipt?.added = 300; $0.workReceipt?.removed = 101 }, .none),
        ]
        for (label, reason, change, risk) in rules {
            let got = verdict(change, risk: risk)
            try require(got?.kind == .look && got?.reason == reason && got?.judgedAt != nil, "\(label): look \(reason.word) (\(String(describing: got)))")
        }
        try require(verdict({ $0.workReceipt?.added = 300; $0.workReceipt?.removed = 100 })?.kind == .quiet, "400 lines exactly is not big")
        try require(verdict({ _ in }, risk: .patterns(["b.txt"]))?.kind == .quiet, "a risk list that matches nothing is quiet")
        try require(verdict({ $0.crossReview = CrossReviewState(state: .pending) }) == nil, "a review on its way: not judged yet")
        try require(verdict({ $0.crossReview = nil }) == nil, "a review not started yet: not judged yet")
        try require(verdict({ $0.status = .running }) == nil && verdict({ $0.status = .cancelled }) == nil, "a run not completed or failed: none")
        try require(verdict({ $0.agentConversation = true }) == nil && verdict({ $0.agentMode = .review }) == nil
                    && verdict({ $0.dispatchedBy = UUID() }) == nil && verdict({ $0.kind = .acp }) == nil,
                    "conversations, other modes, grouped tasks and ACP get no verdict")
        let first = verdict({ $0.crossReview = CrossReviewState(state: .findings); $0.workReceipt?.whole = false; $0.workReceipt?.added = 999 })
        try require(first?.reason == .reviewFindings, "several rules: the first in order is the reason")
        try require(Attention.Reason.allCases.map(\.word) == ["실패", "결과 보고 없음", "리뷰 지적", "리뷰 판정 없음", "바뀐 내용 모름", "리뷰 안 함", "위험 파일", "큰 변경"],
                    "the reasons' words")
    }

    static func attentionRiskGlobs(_ root: URL) throws {
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        guard case .patterns(let patterns) = Attention.riskRule(project: repoRoot.path) else {
            throw CheckError.failed("the darvis risk-paths.txt reads as patterns at \(repoRoot.path)")
        }
        for path in ["src/Sources/DarvisCore/TaskStore.swift", "src/Sources/DarvisHost/EstateHotSetSync.swift",
                     "src/Sources/DarvisAgentHook/main.swift", "src/Sources/DarvisSelfTest/PhoneSecretCheck.swift",
                     "src/Sources/DarvisCore/SecretTextStrict.swift"] {
            try require(RiskPaths.matches(path, patterns: patterns), "\(path) matches the darvis risk list")
        }
        for path in ["src/Sources/DarvisCore/TaskStore+Attention.swift", "src/Sources/DarvisHost/EstateSync.swift.bak",
                     "src/Sources/DarvisHost/Estate/HotSetSync.swift", "persistence", "README.md", "x/src/Sources/DarvisCore/TaskStore.swift"] {
            try require(!RiskPaths.matches(path, patterns: patterns), "\(path) does not match the darvis risk list")
        }
        try require(RiskPaths.patterns("# a comment\n\n   \n  # indented comment\n!negated\nreal.txt   # why\n") == ["real.txt"],
                    "comment, blank and ! lines give no pattern; a trailing comment is cut")
        try require(RiskPaths.matches("deep/dir/name.key", patterns: ["*.key"]) && RiskPaths.matches("vendor/lib/a.c", patterns: ["vendor/"])
                    && RiskPaths.matches("a/b/c/d.txt", patterns: ["a/**/d.txt"]) && !RiskPaths.matches("a/x/b.txt", patterns: ["a/*.txt"])
                    && RiskPaths.matches("top.txt", patterns: ["/top.txt"]) && !RiskPaths.matches("sub/top.txt", patterns: ["/top.txt"]),
                    "a name without / at any depth, a folder, ** across parts, * inside one part, a leading / from the top")
        let empty = root.appendingPathComponent("risk-none")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try require(Attention.riskRule(project: empty.path) == .none && Attention.riskRule(project: nil) == .none, "no file: no risk rule")
        let locked = root.appendingPathComponent("risk-locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let file = locked.appendingPathComponent(Attention.riskFileName)
        try "a.txt\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        try require(Attention.riskRule(project: locked.path) == .unreadable, "a list that exists but cannot be read is unreadable")
        let task = attentionTask(id: attentionID(drawn: false))
        try require(Attention.judge(task, risk: Attention.riskRule(project: locked.path), rate: 5)?.reason == .riskFile, "an unreadable list gives look")
    }

    static func attentionSpotDraw() throws {
        let id = UUID(uuidString: "6F1C2A4E-0B7D-4C11-9E55-3A2B1C0D9E8F")!
        try require(Attention.drawn(id, rate: 5) == Attention.drawn(id, rate: 5), "the same id draws the same twice")
        let pinned = (0..<20).map { Attention.drawn(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", $0))!, rate: 5) }
        try require(pinned == attentionPinnedDraws, "the first 20 fixed ids draw as pinned (stable across launches): \(pinned.map { $0 ? 1 : 0 })")
        let ids = (0..<1_000).map { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", $0 + 1_000))! }
        let share = Double(ids.filter { Attention.drawn($0, rate: 5) }.count) / Double(ids.count)
        try require((0.15...0.25).contains(share), "1,000 ids at 1/5 draw \(share)")
        var quiet = attentionTask(id: attentionID(drawn: true))
        try require(Attention.judge(quiet, risk: .none, rate: 5)?.kind == .spot, "a quiet run whose id is drawn is a spot check")
        quiet.crossReview = CrossReviewState(state: .findings)
        try require(Attention.judge(quiet, risk: .none, rate: 5)?.kind == .look, "a look run is never a spot check")
    }

    static let attentionPinnedDraws: [Bool] = [false, false, false, false, true, false, false, false, false, false, false, false, false, true, false, false, true, false, true, false]

    static func attentionRate() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func answered(_ answer: AttentionVerdict.Answer, _ n: Int, project: String = "/tmp/attention-project", kind: TaskKind = .codex) -> TaskRecord {
            var task = attentionTask(project: project)
            task.kind = kind
            task.attention = AttentionVerdict(kind: .spot, answer: answer, answeredAt: start.addingTimeInterval(Double(n)), judgedAt: start)
            return task
        }
        let next = attentionTask()
        try require(Attention.rate(for: next, in: []) == 5, "no answers: 1/5")
        try require(Attention.rate(for: next, in: (0..<9).map { answered(.ok, $0) }) == 5, "9 괜찮음: still 1/5")
        try require(Attention.rate(for: next, in: (0..<10).map { answered(.ok, $0) }) == 10, "the last 10 all 괜찮음: 1/10")
        try require(Attention.rate(for: next, in: (0..<9).map { answered(.ok, $0 + 1) } + [answered(.problem, 0)]) == 2,
                    "one 문제 있음 among the last 10: 1/2")
        try require(Attention.rate(for: next, in: [answered(.problem, 0)] + (0..<10).map { answered(.ok, $0 + 1) }) == 10,
                    "a 문제 있음 older than the last 10 no longer counts: 1/10")
        let other = [answered(.problem, 0, project: "/tmp/other")] + [answered(.problem, 1, kind: .claude)]
        try require(Attention.rate(for: next, in: other) == 5, "another project's or agent's answers do not count")
        var unanswered = answered(.ok, 0)
        unanswered.attention?.answer = nil
        try require(Attention.rate(for: next, in: Array(repeating: unanswered, count: 12)) == 5, "unanswered spot checks do not count")
    }

    static func attentionStore(_ root: URL) async throws {
        let directory = root.appendingPathComponent("attention-store")
        let store = try TaskStore(directory: directory)
        var request = TaskRequest(kind: .codex, prompt: "그리드", target: "Codex", projectPath: "/tmp/attention-project")
        request.codexPrompt = .init(original: "그리드", text: "그리드")
        let record = try await store.submit(request)
        let spot = AttentionVerdict(kind: .spot, judgedAt: Date())
        try require(try await store.setAttention(record.id, verdict: spot) == false, "a queued run gets no verdict")
        _ = try await store.update(record.id, generation: record.generation, status: .running, progress: "")
        _ = try await store.finishExecution(record.id, generation: record.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        do { _ = try await store.setAttention(record.id, verdict: AttentionVerdict(kind: .look, judgedAt: Date())); throw CheckError.failed("look with no reason") }
        catch DarvisError.invalidRequest {}
        try require(try await store.answerSpot(record.id, answer: .ok) == false, "no verdict, no answer")
        try require(try await store.setAttention(record.id, verdict: spot), "a finished run takes its verdict")
        try require(try await store.setAttention(record.id, verdict: AttentionVerdict(kind: .look, reason: .failed, judgedAt: Date())) == false,
                    "the first verdict stays")
        try require(try await store.answerSpot(record.id, answer: .problem), "the spot answer is stored")
        try require(try await store.answerSpot(record.id, answer: .ok) == false, "the first answer stays")
        let reopened = try TaskStore(directory: directory)
        let stored = try crossReviewUnwrap(await reopened.get(record.id)?.attention, "the verdict survives a reopen")
        try require(stored.kind == .spot && stored.answer == .problem && stored.answeredAt != nil && stored.judgedAt != nil, "kind and answer kept: \(stored)")
        var look = try crossReviewUnwrap(await reopened.get(record.id), "record")
        look.attention = nil
        let json = String(decoding: try JSONEncoder().encode(look), as: UTF8.self)
        try require(!json.contains("\"attention\":"), "a record without a verdict encodes without the key")
        let old = try JSONDecoder().decode(TaskRecord.self, from: Data(json.utf8))
        try require(old.attention == nil, "an old record decodes with no verdict")
    }

    static func attentionCardSelection() throws {
        var running = attentionTask(id: attentionID(drawn: false))
        running.status = .running; running.crossReview = nil; running.workReceipt = nil
        var finished = running
        finished.status = .completed; finished.crossReview = CrossReviewState(state: .clean)
        let statuses = ResultCard.statuses([running])
        try require(ResultCard.finished(in: [finished], previous: statuses, mode: .look).isEmpty, "봐야 할 것만: no card at the end, the verdict decides")
        try require(ResultCard.finished(in: [finished], previous: statuses, mode: .all).map(\.id) == [finished.id], "모두: the end pops as before")
        let unjudged = ResultCard.unjudged([running])
        func judged(_ verdict: AttentionVerdict) -> TaskRecord { var task = finished; task.attention = verdict; return task }
        let look = judged(AttentionVerdict(kind: .look, reason: .reviewFindings, judgedAt: Date()))
        let spot = judged(AttentionVerdict(kind: .spot, judgedAt: Date()))
        let quiet = judged(AttentionVerdict(kind: .quiet, judgedAt: Date()))
        try require(ResultCard.judged(in: [look], previous: unjudged, mode: .look).count == 1, "look pops")
        try require(ResultCard.judged(in: [spot], previous: unjudged, mode: .look).count == 1, "spot pops")
        try require(ResultCard.judged(in: [quiet], previous: unjudged, mode: .look).isEmpty, "quiet never pops")
        try require(ResultCard.judged(in: [look], previous: unjudged, mode: .all).isEmpty
                    && ResultCard.judged(in: [spot], previous: unjudged, mode: .all).count == 1, "모두: look popped at its end, spot pops for its buttons")
        try require(ResultCard.judged(in: [look, spot], previous: [], mode: .look).isEmpty, "judged before the first look: no card")
        var old = finished
        old.workReceipt = WorkReceipt(count: 1, added: 1, removed: 0, paths: ["a.txt"])
        try require(ResultCard.unjudged([old]).contains(old.id) && ResultCard.judged(in: [old], previous: ResultCard.unjudged([old]), mode: .look).isEmpty,
                    "an old record with no verdict does not pop on load")
        let lookCard = ResultCard.Card(look), spotCard = ResultCard.Card(spot), plainCard = ResultCard.Card(finished)
        try require(lookCard.action == "리뷰 지적" && lookCard.text.hasSuffix("· 리뷰 지적") && !lookCard.asksSpot, "a look card says its reason")
        try require(spotCard.action == "확인" && spotCard.asksSpot && spotCard.height == ResultCard.size.height + ResultCard.spotButtonsHeight,
                    "a spot card says 확인 and has room for its two buttons")
        try require(plainCard.action == "결과 보기" && plainCard.height == ResultCard.size.height, "a card with no verdict is as before")
        let answered = judged(AttentionVerdict(kind: .spot, answer: .ok, answeredAt: Date(), judgedAt: Date()))
        try require(!ResultCard.Card(answered).asksSpot && ResultCard.judged(in: [answered], previous: unjudged, mode: .look).isEmpty,
                    "an answered spot check has no buttons and does not pop")
        try require(ResultCard.refreshed(plainCard, in: [spot])?.asksSpot == true, "a card up when the spot verdict lands gets its buttons")
        try require(ResultCard.reviewed(in: [finished], previous: [finished.id: .pending], mode: .look).isEmpty
                    && ResultCard.reviewed(in: [finished], previous: [finished.id: .pending], mode: .all).count == 1,
                    "봐야 할 것만: a review's end pops nothing by itself")
        var conversation = finished
        conversation.agentConversation = true
        try require(ResultCard.announced([finished, conversation], mode: .look).map(\.id) == [conversation.id]
                    && ResultCard.announced([finished, conversation], mode: .all).count == 2,
                    "the answer line leaves verdict runs to the card in 봐야 할 것만, not in 모두")
        try require(ResultCard.Mode(rawValue: ResultCard.modeSetting.defaultValue) == .look && ResultCard.Mode.allCases.map(\.title) == ["봐야 할 것만", "모두"],
                    "the setting's choices and its default")
    }

    static func attentionTodayRows() throws {
        let now = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        func task(_ kind: AttentionVerdict.Kind, answer: AttentionVerdict.Answer? = nil, at: Date = now) -> TaskRecord {
            var task = attentionTask()
            task.attention = AttentionVerdict(kind: kind, reason: kind == .look ? .bigChange : nil, answer: answer, judgedAt: at)
            return task
        }
        let tasks = [task(.quiet), task(.quiet), task(.spot, answer: .ok), task(.spot, answer: .problem), task(.spot), task(.look),
                     task(.quiet, at: yesterday), task(.look, at: yesterday), attentionTask()]
        try require(Attention.quietToday(tasks, now: now).count == 3, "today's quiet: 2 quiet + 1 spot 괜찮음")
        try require(Attention.seenToday(tasks, now: now) == 4, "today's shown: 3 spot + 1 look")
        try require(Attention.quietToday([task(.look), task(.quiet, at: yesterday)], now: now).isEmpty, "none today: the row hides")
        try require(Attention.quietRow(3) == "오늘 혼자 끝난 일 3개" && Attention.seenRow(4) == "오늘 본 일 4개", "the rows' words")
    }

    static func attentionPhone() throws {
        var task = attentionTask()
        task.attention = AttentionVerdict(kind: .look, reason: .riskFile, judgedAt: Date())
        let phone = PhoneTaskFilter.record(task)
        try require(phone.attention == AttentionVerdict(kind: .look), "the phone gets the kind only")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(phone)) as? [String: Any]
        try require(Set((json?["attention"] as? [String: Any])?.keys.map { $0 } ?? []) == ["kind"], "the phone JSON has the kind key only")
        try require(phone.workReceipt?.whole == nil, "the receipt's whole flag stays on the Mac")
    }

    static func attentionHostRuns(_ c: CrossReviewContext) async throws {
        func run(_ prompt: String) async throws -> TaskRecord {
            var request = TaskRequest(kind: .codex, prompt: prompt, target: "Codex", projectPath: c.project.path)
            request.codexPrompt = .init(original: prompt, text: prompt)
            let task = try await c.host.submitCodex(request)
            let record = try await inputRecord(c.store, id: task.id) { $0.attention != nil }
            try crossReviewGit(c.project, "add", "-A")
            try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "run", "--allow-empty")
            return record
        }
        let clean = try await run("WRITE:a.txt=small change VERDICT_CLEAN")
        try require(clean.crossReview?.state == .clean && clean.workReceipt?.whole == true, "a clean whole run: \(String(describing: clean.workReceipt))")
        try require(clean.attention?.kind != .look && clean.attention?.judgedAt != nil, "a clean small run is quiet or spot: \(String(describing: clean.attention))")
        let findings = try await run("WRITE:b.txt=change VERDICT_FINDINGS")
        try require(findings.attention?.kind == .look && findings.attention?.reason == .reviewFindings, "findings: look 리뷰 지적")
        let risky = try await run("WRITE:risky.txt=change VERDICT_CLEAN")
        try require(risky.attention?.kind == .look && risky.attention?.reason == .riskFile, "a risk file: look 위험 파일 \(String(describing: risky.attention))")
        let failed = try await run("WRITE:c.txt=change|OUTCOME:failed")
        try require(failed.crossReview == nil && failed.attention?.reason == .failed, "said it failed: look 실패 with no review")
        let none = try await run("WRITE:d.txt=change|OUTCOME:none")
        try require(none.attention?.reason == .unreported, "no outcome line: look 결과 보고 없음")
        await c.host.crossReviewAfter(clean.id)
        try require(await c.store.get(clean.id)?.attention == clean.attention, "judged once: a second end leaves the verdict")
        await c.host.answerSpot(clean.id, answer: .ok)
        let answer = await c.store.get(clean.id)?.attention?.answer
        try require(clean.attention?.kind == .spot ? answer == .ok : answer == nil, "a spot answer through the host is stored; a quiet run takes none")
    }
}
