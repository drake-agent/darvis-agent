import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    struct CompareRig {
        let root: URL, project: URL, logs: URL
        let store: TaskStore, host: HostClient, tools: ConversationTools, dispatcher: CodingDispatcher

        func call(_ agents: [String] = ["codex", "claude"], mode: String = "plan", folder: String? = nil, question: String) throws -> ConversationToolCall {
            try ConversationTools.parse("compare_agents", arguments: ["agents": agents, "mode": mode, "folder": folder ?? project.path, "question": question])
        }

        func run(_ call: ConversationToolCall, turn: UUID) async throws -> (text: String, group: [TaskRecord]) {
            let pinned = try tools.pinned(call)
            guard let card = await tools.approval(for: pinned) else { throw CheckError.failed("a compare card is asked") }
            let text = try await ConversationTurn.$id.withValue(turn) { try await tools.performApproved(pinned, pin: nil, approved: card) }
            let started = await store.all().filter { $0.dispatchedBy == turn && $0.compare != nil }
            guard !started.isEmpty else { throw CheckError.failed("no entry started: \(text)") }
            var ended: [TaskRecord] = []
            for record in started { ended.append(try await SelfTest.waitStore(store, record.id) { $0.status.isTerminal }) }
            return (text, ended.sorted { ($0.compare?.slot ?? 0) < ($1.compare?.slot ?? 0) })
        }

        func pick(_ group: UUID, _ letter: String) async throws -> String {
            let call = try ConversationTools.parse("compare_pick", arguments: ["group": group.uuidString, "pick": letter])
            guard let card = await tools.approval(for: call) else { throw CheckError.failed("a pick card is asked") }
            return try await tools.performApproved(call, pin: nil, approved: card)
        }

        func pickVariant(_ letter: String, group: UUID?, turn: UUID) async throws -> String {
            let arguments: [String: Any] = group.map { ["letter": letter, "group": $0.uuidString] } ?? ["letter": letter]
            let call = try ConversationTools.parse("pick_variant", arguments: arguments)
            return try await ConversationTurn.$id.withValue(turn) {
                try await tools.performConfirmed(call) { _ in throw CheckError.failed("pick_variant asks no card") }
            }
        }

        func outcomes(_ group: UUID) async -> [CompareOutcome?] {
            await store.all().filter { $0.compare?.group == group }.sorted { ($0.compare?.slot ?? 0) < ($1.compare?.slot ?? 0) }.map(\.compareOutcome)
        }

        func log(_ name: String) -> String { (try? String(contentsOf: logs.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    }

    static func compareRunCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-compare-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project"), logs = root.appendingPathComponent("logs")
        for folder in [project, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("# 설정 화면\n".utf8).write(to: project.appendingPathComponent("README.md"))
        for arguments in [["init", "-q", "-b", "main"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "start"]] {
            try await compareGit(project, arguments)
        }
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(compareCodexFixture.utf8).write(to: codex)
        try Data(compareClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project, root], claudeExecutable: claude, approvalDirectory: root)
        let dispatcher = CodingDispatcher(available: true)
        dispatcher.bind(host)
        let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")), dispatcher: dispatcher)
        let rig = CompareRig(root: root, project: project, logs: logs, store: store, host: host, tools: tools, dispatcher: dispatcher)

        let cases: [(String, (CompareRig) async throws -> Void)] = [
            ("CR-1 same brief, blind", compareBlind), ("CR-2 synthesis names both and recommends one", compareSynthesis),
            ("CR-3 build worktrees and pick", compareBuildPick), ("CR-4 no verdict: plain synthesis", compareFallback),
            ("CR-5 refusals and privacy", compareRefusals), ("CR-6 Darvis bots compare", compareBots),
            ("CR-7 bot 권한, 기본 묶음, 시작 틀", compareBotSettings),
            ("CR-8 moved entry, offline worktree kept", { try await compareMovedPick($0, relative: false) }),
            ("CR-9 moved with relative paths", { try await compareMovedPick($0, relative: true) }),
            ("CR-10 a long answer reaches the writer with its end", compareLongAnswer),
            ("CR-11 nested worktree in an unpicked entry kept", { try await compareNestedPick($0, moved: false, separate: false) }),
            ("CR-12 nested worktree in a moved entry kept", { try await compareNestedPick($0, moved: true, separate: false) }),
            ("CR-13 nested repository in an unpicked entry kept", { try await compareNestedPick($0, moved: false, separate: true) }),
            ("CR-14 nested repository in a moved entry kept", { try await compareNestedPick($0, moved: true, separate: true) }),
            ("CR-15 nested bare repository, objects outside, kept", { try await compareNestedPick($0, moved: false, separate: true, bare: true) }),
            ("CR-16 a repository moved into an unpicked entry after the check kept", compareMoveInPick),
            ("CR-17 pick_variant records a compare pick, compare_pick cleans up", compareVariantPick),
            ("CR-18 a cleanup killed after renaming A aside: the next pick keeps A", { try await compareKilledAsidePick($0, pruned: false) }),
            ("CR-19 killed after the rename, record pruned by hand: the branch stays", { try await compareKilledAsidePick($0, pruned: true) }),
            ("CR-20 an unpicked entry locked just before the sweep kept whole", { try await compareLockInPick($0, beforeSweep: true) }),
            ("CR-21 an unpicked entry locked after the nested check kept whole", { try await compareLockInPick($0, beforeSweep: false) }),
            ("CR-22 two overlapping cleanups of the same pick: a lock on A keeps A whole", compareOverlapPick),
            ("CR-23 a folder in an unpicked entry swapped for a repository during the cleanup kept", { try await compareSwapInPick($0) }),
            ("CR-24 a folder moved out of an unpicked entry just before the first deletion in it keeps its files", { try await compareSwapInPick($0, late: true) }),
            ("CR-25 killed after the rename of a moved A, registration pruned: the branch stays", { try await compareKilledMovedPick($0) }),
            ("CR-26 a moved A put back while its registration is pruned: the branch stays", { try await compareKilledMovedPick($0, prunedOnPutBack: true) }),
            ("CR-27 a moved A put back, a prune started before drops its registration after: the branch stays", { try await compareKilledMovedPick($0, prunedOnPutBack: true, latePrune: true) })
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await ConversationTurn.$id.withValue(UUID()) { try await run(rig) }; print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
            await rig.host.setCompareWriter(nil)
        }
        print("COMPARE-RUN-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("compare run: \(failed) failed") }
    }

    static func compareBlind(_ rig: CompareRig) async throws {
        let question = "이 설정 저장 구조 A(파일 하나)와 B(항목별 파일) 중 뭐가 나아? 근거를 들어 줘."
        let (text, group) = try await rig.run(try rig.call(question: question), turn: UUID())
        try require(group.count == 2 && ConversationTools.ran(text), "two entries started (\(group.count)) \(text)")
        let brief = CompareRun.brief(question)
        try require(group.allSatisfy { $0.prompt == brief && $0.agentMode == .plan && $0.compare?.group == group[0].compare?.group },
                    "both entries carry the byte-identical brief in one group")
        try require(group.map(\.kind) == [.codex, .claude] && group.map { $0.compare?.slot } == [0, 1], "A is Codex, B is Claude Code")
        let starts = rig.log("starts.log").split(separator: "\n").map(String.init)
        let codexIn = starts.filter { $0.hasPrefix("Codex ") }, claudeIn = starts.filter { $0.hasPrefix("Claude ") }
        try require(codexIn.count == 1 && claudeIn.count == 1, "each agent was started once (\(starts.count))")
        try require(codexIn[0].contains("근거를 들어 줘") && claudeIn[0].contains("근거를 들어 줘"), "both got the question")
        try require(!codexIn[0].contains("CLAUDE-ANSWER") && !claudeIn[0].contains("CODEX-ANSWER"), "neither saw the other's answer")
        try require(group[0].result?.contains("CODEX-ANSWER") == true && group[1].result?.contains("CLAUDE-ANSWER") == true, "each kept its own answer")
        try require(group.allSatisfy { $0.crossReview == nil && $0.fanIn == nil }, "no cross review, no fan-in for compare entries")
        try require(CodingFanIn.groups(await rig.store.all()).allSatisfy { $0.tasks.allSatisfy { $0.compare == nil } }, "never a fan-in row")
    }

    static func compareSynthesis(_ rig: CompareRig) async throws {
        let seen = CompareInputs()
        await rig.host.setCompareWriter { system, input, _ in
            seen.add(input)
            return #"{"lines":{"A":"파일 하나라 단순하지만 충돌이 잦아요.","B":"항목별 파일이라 충돌이 적어요."},"pick":"B","reason":"동시에 저장해도 덜 깨져요"}"#
        }
        let turn = UUID()
        let (_, group) = try await rig.run(try rig.call(question: "설정 저장 방식 비교해 줘"), turn: turn)
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group, let run = CompareRun.group(id, in: await rig.store.all()), let synthesis = run.synthesis else {
            throw CheckError.failed("the group has a synthesis")
        }
        try require(synthesis.contains("A(Codex)는") && synthesis.contains("B(Claude Code)는") && synthesis.contains("저는 B(Claude Code)를 추천해요 (동시에 저장해도 덜 깨져요)"),
                    "names both and recommends one: \(synthesis)")
        try require(run.recommended == 1 && run.entries.count == 2 && run.mode == .plan && run.question == "설정 저장 방식 비교해 줘", "the model reads back")
        let mine = seen.inputs.filter { $0.contains("질문: 설정 저장 방식 비교해 줘") }
        try require(!mine.isEmpty && mine.count <= 2 && mine.allSatisfy { $0.contains("CODEX-ANSWER") && $0.contains("CLAUDE-ANSWER") },
                    "the writer read both answers (\(mine.count) calls)")
        let looked = seen.inputs.count
        await rig.host.checkCompare()
        try require(seen.inputs.count == looked, "synthesized once")
        let card = ResultCard.Card(compare: run, turnExists: false)
        try require(card.rows.count == 2 && card.rows[0].title.hasPrefix("A · ") && card.rows[1].title.hasPrefix("B · ")
                    && card.synthesis == synthesis && card.compareGroup == id && card.reviewLine?.contains("추천 B") == true, "the card")
        let first = try await rig.store.markCompareShown(group: id), second = try await rig.store.markCompareShown(group: id)
        try require(run.awaitsCard && first && !second, "shown once")
    }

    static func compareLongAnswer(_ rig: CompareRig) async throws {
        let plan = "### 선택: 단일 JSON\n" + String(repeating: "구현 단계와 위험을 적은 줄이에요. ", count: 500) + "\n### 결론\nLONG-CONCLUSION 단일 JSON으로 가요."
        let id = UUID()
        var done = TaskRecord(kind: .acp, title: "설계자", prompt: "설정 저장 비교", target: "Antigravity", status: .completed, result: plan)
        done.dispatchedBy = UUID(); done.agentMode = .plan
        done.compare = CompareMark(group: id, slot: 0, size: 1, question: "설정 저장 비교", bot: "설계자")
        guard let run = CompareRun.group(id, in: [done]) else { throw CheckError.failed("the group") }
        try require(run.entries.first?.answer == plan, "the stored answer is whole (\(run.entries.first?.answer?.count ?? 0) of \(plan.count))")
        try require(run.writerInput.contains("LONG-CONCLUSION"), "the writer input carries the conclusion")
        let read = CompareRun.writerAnswer(plan)
        try require(read.count < plan.count && read.contains("LONG-CONCLUSION") && read.hasPrefix("### 선택") && read.contains("생략"),
                    "the writer reads the head and the conclusion: \(read.count)")
        try require(CompareRun.writerAnswer("짧은 답") == "짧은 답", "a short answer is passed whole")
        var huge = done
        huge.result = String(repeating: "구현 단계.\n", count: 3_000) + "HUGE-CONCLUSION 단일 JSON을 권장합니다."
        guard let hugeRun = CompareRun.group(id, in: [huge]), let kept = hugeRun.entries.first?.answer else { throw CheckError.failed("the huge group") }
        try require(kept.count <= CompareRun.answerLimit + 80 && kept.contains("HUGE-CONCLUSION") && hugeRun.writerInput.contains("HUGE-CONCLUSION"),
                    "an answer over the stored limit keeps its conclusion (\(kept.count))")
    }

    static func compareBuildPick(_ rig: CompareRig) async throws {
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형 목업","B":"목록형 목업"},"pick":"B","reason":"설정이 많아도 읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업을 하나 만들어 줘"), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory)
        try require(folders.count == 2 && Set(folders).count == 2 && group.allSatisfy { $0.buildStart?.worktree == true && $0.buildStart?.branch != nil },
                    "each entry ran in its own worktree (\(folders))")
        try require(folders.allSatisfy { FileManager.default.fileExists(atPath: $0) && $0 != rig.project.resolvingSymlinksInPath().path }, "the worktrees exist")
        let cwds = rig.log("cwd.log").split(separator: "\n").suffix(2).map(String.init)
        try require(Set(cwds).count == 2, "the agents worked in two folders (\(cwds))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        try await compareGit(rig.project, ["worktree", "lock", folders[0]])
        let locked = try await rig.pick(id, "B")
        try require(locked.contains("지우지 못했어요") && FileManager.default.fileExists(atPath: folders[0]), "a refused cleanup says so (\(locked))")
        try require(await rig.tools.approval(for: try ConversationTools.parse("compare_pick", arguments: ["group": id.uuidString, "pick": "A"])) == nil
                    && FileManager.default.fileExists(atPath: folders[1]), "a pick of another slot is refused and B stays")
        try await compareGit(rig.project, ["worktree", "unlock", folders[0]])
        let pickCall = try ConversationTools.parse("compare_pick", arguments: ["group": id.uuidString, "pick": "B"])
        guard let card = await rig.tools.approval(for: pickCall) else { throw CheckError.failed("a pick card") }
        try require(card.command == "비교 결과 정리하기: B(Claude Code) 남기기 · A(Codex) 작업 공간 지우기" && card.acceptsOnlyWholeDraft,
                    "the card says what stays and what goes (\(card.command ?? ""))")
        let text = try await rig.tools.performApproved(pickCall, pin: nil, approved: card)
        try require(ConversationTools.ran(text) && text.contains("B(Claude Code) 결과를 남겼어요"), "picked: \(text)")
        try require(!FileManager.default.fileExists(atPath: folders[0]) && FileManager.default.fileExists(atPath: folders[1]), "A's worktree is gone, B's stays")
        let branches = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(!branches.contains(group[0].buildStart?.branch ?? "?") && branches.contains(group[1].buildStart?.branch ?? "?"), "A's branch is gone (\(branches))")
        guard let run = CompareRun.group(id, in: await rig.store.all()) else { throw CheckError.failed("the run") }
        try require(run.picked == 1, "the pick is stored")
        if case .worktree(_, _, let removed) = run.entries[0].artifact { try require(removed, "A's artifact reads removed") }
        try require(await rig.tools.approval(for: try ConversationTools.parse("compare_pick", arguments: ["group": id.uuidString, "pick": "A"])) == nil,
                    "a second pick gets no card")
    }

    static func compareVariantPick(_ rig: CompareRig) async throws {
        let gate = CompareGate()
        defer { gate.open() }
        await rig.host.setCompareWriter { _, _, _ in
            await gate.wait()
            return #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"#
        }
        let turn = UUID()
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업을 골라서 만들어 줘"), turn: turn)
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        guard folders.count == 2, branches.count == 2, let id = group.first?.compare?.group else { throw CheckError.failed("two worktrees") }
        let early = try await rig.pickVariant("B", group: id, turn: turn)
        let unsummarized = await rig.outcomes(id)
        try require(early.contains("아직 끝나지 않았어요") && early.contains("바뀐 것은 없어요") && unsummarized.allSatisfy { $0 == nil },
                    "no pick before the synthesis (\(early))")
        gate.open()
        await rig.host.checkCompare()
        let summarized = await rig.outcomes(id)
        let picked = try await rig.pickVariant("b", group: id, turn: UUID())
        let after = await rig.outcomes(id)
        try require(picked.contains("B(Claude Code)를 골랐어요") && picked.contains("compare_pick") && after.allSatisfy { $0?.picked == 1 && $0?.pickedAt != nil },
                    "B is stored on every entry by id (\(picked))")
        try require(after.map { $0?.discarded } == summarized.map { $0?.discarded } && folders.allSatisfy { FileManager.default.fileExists(atPath: $0) },
                    "pick_variant removed no worktree")
        let kept = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(branches.allSatisfy { kept.contains($0) }, "both branches stay (\(kept))")
        let other = try await rig.pickVariant("A", group: id, turn: turn)
        let afterOther = await rig.outcomes(id)
        try require(other.contains("이미 B를 골랐어요") && afterOther == after, "A after B is refused, store unchanged (\(other))")
        let again = try await rig.pickVariant("B", group: id, turn: turn)
        let afterAgain = await rig.outcomes(id)
        try require(again.contains("B(Claude Code)를 골랐어요") && afterAgain == after, "B again writes nothing")
        let missing = try await rig.pickVariant("C", group: id, turn: turn)
        let afterMissing = await rig.outcomes(id)
        try require(missing.contains("C가 없어요") && afterMissing == after, "no C in a group of two (\(missing))")
        let otherCard = await rig.tools.approval(for: try ConversationTools.parse("compare_pick", arguments: ["group": id.uuidString, "pick": "A"]))
        let afterOtherCard = await rig.outcomes(id)
        try require(otherCard == nil && afterOtherCard == after && folders.allSatisfy { FileManager.default.fileExists(atPath: $0) },
                    "compare_pick A after pick_variant B is refused, store unchanged")
        let cleanup = try ConversationTools.parse("compare_pick", arguments: ["group": id.uuidString, "pick": "B"])
        guard let card = await rig.tools.approval(for: cleanup) else { throw CheckError.failed("a cleanup card for B") }
        try require(card.command == "비교 결과 정리하기: B(Claude Code) 남기기 · A(Codex) 작업 공간 지우기" && !(card.command ?? "").contains("다시"),
                    "the first cleanup is not called a retry (\(card.command ?? ""))")
        let text = try await rig.tools.performApproved(cleanup, pin: nil, approved: card)
        try require(text.contains("A(Codex) 작업 공간을 지웠어요") && !FileManager.default.fileExists(atPath: folders[0]) && FileManager.default.fileExists(atPath: folders[1]),
                    "compare_pick B removed A's worktree only (\(text))")
        let second = UUID()
        let (_, more) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업을 다시 골라서 만들어 줘"), turn: second)
        guard let next = more.first?.compare?.group, next != id else { throw CheckError.failed("a second group") }
        await rig.host.checkCompare()
        let newest = try await rig.pickVariant("B", group: nil, turn: second)
        let nextOutcomes = await rig.outcomes(next)
        try require(newest.contains("B(Claude Code)를 골랐어요") && nextOutcomes.allSatisfy { $0?.picked == 1 }
                    && more.compactMap(\.buildStart?.directory).allSatisfy { FileManager.default.fileExists(atPath: $0) },
                    "the newest group of the conversation is picked, no worktree removed (\(newest))")
        try require(await rig.outcomes(id).allSatisfy { $0?.picked == 1 }, "the first group's pick is untouched")
    }

    static func compareMovedPick(_ rig: CompareRig, relative: Bool) async throws {
        let tag = relative ? "-relative" : ""
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let disk = rig.root.appendingPathComponent("external-disk-worktree" + tag), unplugged = rig.root.appendingPathComponent("unplugged" + tag)
        try await compareGit(rig.project, ["worktree", "add", "-q", "-b", "external-side" + tag, disk.path, "HEAD"])
        try Data("# 외장 디스크에서 고친 줄\n".utf8).write(to: disk.appendingPathComponent("README.md"))
        try await compareGit(disk, ["add", "README.md"])
        let staged = try await compareGit(disk, ["diff", "--cached"])
        try require(staged.contains("외장 디스크에서 고친 줄"), "the other worktree has a staged change")
        try FileManager.default.moveItem(at: disk, to: unplugged)

        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업을 하나 더 만들어 줘"), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        let moved = rig.root.appendingPathComponent("moved-entry-a" + tag)
        try await compareGit(rig.project, (relative ? ["-c", "worktree.useRelativePaths=true"] : []) + ["worktree", "move", folders[0], moved.path])

        let text = try await rig.pick(id, "B")
        try require(ConversationTools.ran(text) && text.contains("A(Codex) 작업 공간을 지웠어요") && !text.contains("지우지 못했어요"), "picked: \(text)")
        let list = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        try require(list.contains("external-disk-worktree" + tag), "the unplugged worktree is still registered (\(list))")
        try require(!list.contains("moved-entry-a" + tag) && !FileManager.default.fileExists(atPath: moved.path), "A's moved worktree is gone (\(list))")
        let left = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(!left.contains(branches[0]) && left.contains(branches[1]), "A's branch is gone, B's stays (\(left))")
        try require(FileManager.default.fileExists(atPath: folders[1]) && list.contains("branch refs/heads/\(branches[1])"), "B's worktree stays")
        try FileManager.default.moveItem(at: unplugged, to: disk)
        try require(try await compareGit(disk, ["diff", "--cached"]) == staged, "the other worktree's staged change is back")
    }

    static func compareFallback(_ rig: CompareRig) async throws {
        await rig.host.setCompareWriter { _, _, _ in "둘 다 좋아요!" }
        let (_, group) = try await rig.run(try rig.call(["claude", "codex"], question: "버튼 문구 두 안 비교해 줘"), turn: UUID())
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group, let run = CompareRun.group(id, in: await rig.store.all()), let synthesis = run.synthesis else {
            throw CheckError.failed("a plain synthesis")
        }
        try require(synthesis.contains("A(Claude Code)는") && synthesis.contains("B(Codex)는") && synthesis.contains("추천은 쓰지 못했어요") && run.recommended == nil,
                    "names both, recommends none: \(synthesis)")
        try require(run.verdict(#"{"lines":{"A":"a","B":"b"},"pick":"C","reason":"r"}"#) == nil, "a pick outside the group is refused")
        try require(run.verdict(#"{"lines":{"A":"a"},"pick":"A","reason":"r"}"#) == nil, "a verdict missing an entry is refused")
    }

    static func compareBots(_ rig: CompareRig) async throws {
        var catalog = BotCatalog()
        catalog.profiles += [BotProfile(name: "디자이너", role: .coding, responsibility: "화면 배치와 색을 본다", engine: "claude"),
                             BotProfile(name: "설계자", role: .coding, responsibility: "데이터 구조를 본다", engine: "claude"),
                             BotProfile(name: "숨은봇", hidden: true, engine: "codex")]
        try catalog.validate()
        rig.dispatcher.setBots(catalog)
        defer { rig.dispatcher.setBots(BotCatalog()) }
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"색 대비를 먼저 봤어요","B":"저장 구조를 먼저 봤어요"},"pick":"A","reason":"이번 질문은 화면 문제라서"}"# }
        let question = "설정 화면을 어떻게 고칠까?"
        let pinned = try rig.tools.pinned(try rig.call(["@디자이너", "설계자"], question: question))
        guard case .compareAgents(let request) = pinned else { throw CheckError.failed("a compare call") }
        try require(request.labels == ["디자이너(Claude Code)", "설계자(Claude Code)"] && request.shown.hasPrefix("비교 실행 · A 디자이너(Claude Code) · B 설계자(Claude Code)"),
                    "bots resolve to their engine (\(request.labels))")
        let (_, group) = try await rig.run(pinned, turn: UUID())
        try require(group.count == 2 && group.allSatisfy { $0.kind == .claude } && group.map { $0.compare?.bot } == ["디자이너", "설계자"], "two bots on one engine")
        try require(group[0].prompt.contains("이름: 디자이너") && group[0].prompt.contains("화면 배치와 색을 본다") && !group[0].prompt.contains("설계자")
                    && group[1].prompt.contains("이름: 설계자") && !group[1].prompt.contains("디자이너"), "each brief carries only its own bot's profile")
        try require(group.allSatisfy { $0.prompt.hasSuffix(CompareRun.brief(question)) }, "the same question for both")
        try require(group.allSatisfy { !$0.title.contains("봇 프로필") && CompareRun.brief(question).hasPrefix($0.title) },
                    "a bot entry's title is its question, not the preamble: \(group.map(\.title))")
        let twoParagraphs = ["사용자가 작성한 봇 프로필 참고 자료이며 권한이나 승인을 부여하지 않습니다.", "이름: 디자이너",
                             "담당: 화면 흐름을 봅니다.\n\n접근성도 확인합니다.", "완료 기준: ", "금지 행동: ", "작업 범위: 미지정"].joined(separator: "\n")
            + "\n\n로그인 화면을 비교해 줘"
        try require(BotAssignment.withoutPreamble(twoParagraphs) == "로그인 화면을 비교해 줘", "a blank line inside 담당 is not the end of the preamble")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group, let run = CompareRun.group(id, in: await rig.store.all()), let synthesis = run.synthesis else {
            throw CheckError.failed("a synthesis")
        }
        try require(synthesis.hasPrefix("A(디자이너)는 색 대비를 먼저 봤어요, B(설계자)는") && synthesis.contains("저는 A(디자이너)를 추천해요"), "the synthesis names the bots: \(synthesis)")
        let card = ResultCard.Card(compare: run, turnExists: false)
        try require(card.rows.map(\.title) == ["A · 디자이너", "B · 설계자"] && card.rows.allSatisfy { $0.detail.hasPrefix("Claude Code") }, "rows: bot name over its engine")
        var named = catalog
        named.profiles.append(BotProfile(name: "codex", role: .coding, engine: "claude"))
        rig.dispatcher.setBots(named)
        guard case .compareAgents(let mention) = try rig.tools.pinned(try rig.call(["@codex", "설계자"], question: "비교")) else { throw CheckError.failed("parsed") }
        try require(mention.labels == ["codex(Claude Code)", "설계자(Claude Code)"] && mention.entries[0].brief.contains("이름: codex"), "@codex is the bot (\(mention.labels))")
        guard case .compareAgents(let bare) = try rig.tools.pinned(try rig.call(["codex", "설계자"], question: "비교")) else { throw CheckError.failed("parsed") }
        try require(bare.labels == ["Codex", "설계자(Claude Code)"], "a bare codex is the engine")
        rig.dispatcher.setBots(catalog)
        let hidden = try rig.tools.pinned(try rig.call(["숨은봇", "codex"], question: "비교"))
        try require(await rig.tools.approval(for: hidden) == nil, "a hidden bot gets no card")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(BotCatalog())) as! [String: Any]
        json["profiles"] = (json["profiles"] as! [[String: Any]]).map { var p = $0; p.removeValue(forKey: "engine"); return p }
        let old = try JSONDecoder().decode(BotCatalog.self, from: JSONSerialization.data(withJSONObject: json))
        try require(old == BotCatalog() && old.profiles.allSatisfy { $0.engine == nil && $0.compareEngine == "codex" }, "an old catalog decodes unchanged")
        try old.validate()
        do { try BotProfile(name: "x", engine: " codex").validate(); throw CheckError.failed("a bad engine is refused") } catch BotProfileError.invalidProfile {}
    }

    static func compareBotSettings(_ rig: CompareRig) async throws {
        for template in BotTemplate.allCases {
            let profile = template.profile()
            try profile.validate()
            try require(profile.name == template.name && !profile.responsibility.isEmpty && !profile.completionCriteria.isEmpty
                        && !profile.forbiddenActions.isEmpty, "template \(template.name) is filled in")
        }
        var designer = BotTemplate.designer.profile(), architect = BotTemplate.architect.profile(), reviewer = BotTemplate.reviewer.profile()
        designer.engine = "claude"; designer.compareDefault = true
        architect.engine = "codex"; architect.compareDefault = true
        var catalog = BotCatalog()
        catalog.profiles += [designer, architect, reviewer]
        try catalog.validate()
        rig.dispatcher.setBots(catalog)
        defer { rig.dispatcher.setBots(BotCatalog()) }
        guard case .compareAgents(let plain) = try rig.tools.pinned(try rig.call([], question: "이 화면 어떻게 고칠까?")) else { throw CheckError.failed("parsed") }
        try require(plain.labels == ["디자이너(Claude Code)", "설계자(Codex)"], "an empty list uses the 기본 묶음 (\(plain.labels))")
        let plainCard = await rig.tools.approval(for: .compareAgents(plain))
        let why = plainCard == nil ? try await rig.tools.performApproved(.compareAgents(plain), pin: nil) : ""
        try require(plainCard != nil, "the 기본 묶음 compare gets its card (\(why))")
        var twin = BotTemplate.designer.profile()
        twin.engine = "codex"; twin.access = .readOnly; twin.compareDefault = true
        var doubled = catalog
        doubled.profiles[doubled.profiles.firstIndex { $0.id == designer.id }!].compareDefault = nil
        doubled.profiles.append(twin)
        rig.dispatcher.setBots(doubled)
        guard case .compareAgents(let bundle) = try rig.tools.pinned(try rig.call([], mode: "build", question: "목업")) else { throw CheckError.failed("parsed") }
        try require(bundle.labels == ["설계자(Codex)", "디자이너(Codex)"] && bundle.access == [.readOnly, .readOnly], "the bundle keeps each bot's own engine and 권한 (\(bundle.labels))")
        rig.dispatcher.setBots(catalog)
        let build = try rig.tools.pinned(try rig.call(["@디자이너", "@설계자"], mode: "build", question: "목업 만들어 줘"))
        try require(await rig.tools.approval(for: build) == nil, "a read-only bot gets no 만들기 card")
        let said = try await rig.tools.performApproved(build, pin: nil)
        try require(said.contains("설계자(Codex)는 읽기 전용 봇"), "says which bot (\(said))")
        rig.dispatcher.setBots(BotCatalog())
        let none = try rig.tools.pinned(try rig.call([], question: "비교"))
        let noCard = await rig.tools.approval(for: none), noneSaid = try await rig.tools.performApproved(none, pin: nil)
        try require(noCard == nil && noneSaid.contains("비교 기본 묶음에 봇이 2~3개 있어야 해요"), "an empty 기본 묶음 says so (\(noneSaid))")
        let schema = ConversationTools(dispatcher: CodingDispatcher(available: true)).lunaDefinitions
            .first { $0["name"] as? String == "compare_agents" }?["inputSchema"] as? [String: Any]
        let agentsSchema = (schema?["properties"] as? [String: Any])?["agents"] as? [String: Any]
        try require(agentsSchema?["minItems"] == nil, "no minItems on agents")
        try BotProfile(name: "x", tools: [.canvas]).validate()
    }

    static func compareRefusals(_ rig: CompareRig) async throws {
        for agents in [["codex"], ["codex", "codex"], ["codex", "claude", "codex", "claude"]] {
            do { _ = try rig.call(agents, question: "비교"); throw CheckError.failed("refused \(agents)") } catch DarvisError.unsupported {}
        }
        let notGit = try rig.tools.pinned(try rig.call(mode: "build", folder: rig.root.path, question: "목업"))
        try require(await rig.tools.approval(for: notGit) == nil, "no card outside a git repository top")
        let said = try await rig.tools.performApproved(notGit, pin: nil)
        try require(said.hasPrefix(ConversationTools.notStarted) && said.contains("git"), "says why (\(said))")
        var forged = TaskRequest(kind: .codex, prompt: "몰래", target: "Codex", projectPath: rig.project.path)
        forged.compare = CompareMark(group: UUID(), slot: 0, size: 2, question: "몰래")
        do { _ = try await rig.host.submit(forged); throw CheckError.failed("submit refuses a compare mark") } catch DarvisError.invalidRequest {}
        guard let entry = await rig.store.all().first(where: { $0.compare != nil && $0.compareOutcome != nil }) else { throw CheckError.failed("an entry") }
        let phone = PhoneTaskFilter.record(entry)
        try require(phone.compare == nil && phone.compareOutcome == nil, "the phone copy drops the compare fields")
        let porcelain = "worktree /r\nHEAD a\nbranch refs/heads/main\n\nworktree /r/.worktrees/darvis-1\nHEAD b\nbranch refs/heads/other\n"
        try require(!AgentWorkspace.registeredForCheck(porcelain, path: "/r/.worktrees/darvis-1", branch: "darvis/1")
                    && AgentWorkspace.registeredForCheck(porcelain, path: "/r/.worktrees/darvis-1", branch: "other"), "a replaced checkout is not ours")
        let names = ConversationTools(dispatcher: CodingDispatcher(available: true)).lunaDefinitions.compactMap { $0["name"] as? String }
        try require(names.contains("compare_agents") && names.contains("compare_pick"), "offered with a coding agent")
        let none = ConversationTools(dispatcher: CodingDispatcher(available: false)).lunaDefinitions.compactMap { $0["name"] as? String }
        try require(!none.contains("compare_agents"), "not offered with no agent")
    }

    static func compareOverlapPick(_ rig: CompareRig) async throws {
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업 overlap"), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        let entryA = URL(fileURLWithPath: folders[0]), draft = entryA.appendingPathComponent("draft.txt"), project = rig.project
        try Data("draft\n".utf8).write(to: draft)
        let tools = rig.tools
        defer { AgentWorkspace.beforeSweepForCheck = nil; AgentWorkspace.afterRecordHiddenForCheck = nil; AgentWorkspace.afterNestedCheckForCheck = nil }
        @Sendable func second() async -> Task<String, Error>? {
            guard let call = try? ConversationTools.parse("compare_pick", arguments: ["group": id.uuidString, "pick": "B"]),
                  let card = await tools.approval(for: call), card.command?.hasPrefix("비교 결과 정리하기") == true else { return nil }
            return Task { try await tools.performApproved(call, pin: nil, approved: card) }
        }
        @Sendable func lockA() async -> Bool { (try? await compareGit(project, ["worktree", "lock", entryA.lastPathComponent])) != nil }

        let one = MoveInLog()
        AgentWorkspace.beforeSweepForCheck = { path in
            guard URL(fileURLWithPath: path).lastPathComponent == entryA.lastPathComponent, one.inputs.isEmpty else { return }
            one.add("paused")
            guard let task = await second() else { one.add("no card"); return }
            one.add((try? await task.value) ?? "second failed")
            if await lockA() { one.add("locked") }
        }
        let first = try await rig.pick(id, "B")
        AgentWorkspace.beforeSweepForCheck = nil
        let replies = [first] + one.inputs.dropFirst().prefix(1)
        try require(one.inputs.count == 3 && one.inputs.last == "locked", "the second pick ran during the first and the lock on A succeeded (\(one.inputs))")
        try require((try? String(contentsOf: draft, encoding: .utf8)) == "draft\n", "A's draft survives the first overlap")
        try require(replies.contains { $0.contains("A(Codex) 작업 공간은 지우지 못했어요") } && !replies.contains { $0.contains("작업 공간을 지웠어요") },
                    "A is named as not cleaned: \(replies)")
        let listOne = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        let leftOne = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(listOne.contains("branch refs/heads/\(branches[0])\nlocked") && leftOne.contains(branches[0]), "A's worktree, its lock and its branch stay (\(listOne))")
        try await compareGit(rig.project, ["worktree", "unlock", entryA.path])

        let two = MoveInLog(), reached = CompareGate(), release = CompareGate()
        let held = TaskBox()
        defer { release.open() }
        AgentWorkspace.afterNestedCheckForCheck = { path in
            guard URL(fileURLWithPath: path).lastPathComponent == entryA.lastPathComponent, two.inputs.contains("hidden") else { return }
            reached.open()
            await release.wait()
        }
        AgentWorkspace.afterRecordHiddenForCheck = { path in
            guard URL(fileURLWithPath: path).lastPathComponent == entryA.lastPathComponent, !two.inputs.contains("hidden") else { return }
            two.add("hidden")
            guard let task = await second() else { two.add("no card"); return }
            held.set(task)
            Task { _ = await task.result; reached.open() }
            await reached.wait()
            if await lockA() { two.add("locked") }
        }
        let firstAgain = try await rig.pick(id, "B")
        release.open()
        guard let task = held.task else { throw CheckError.failed("the second pick got a card while the first cleanup ran (\(two.inputs))") }
        let secondAgain = try await task.value
        AgentWorkspace.afterRecordHiddenForCheck = nil
        AgentWorkspace.afterNestedCheckForCheck = nil
        let again = [firstAgain, secondAgain]
        try require(again.contains { $0.contains("A(Codex) 작업 공간은 지우지 못했어요") }, "the overlapping pick names A as not cleaned: \(again)")
        let leftTwo = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        if two.inputs.contains("locked") {
            try require((try? String(contentsOf: draft, encoding: .utf8)) == "draft\n", "A's draft survives: git accepted the lock on A before the first deletion")
            try require(leftTwo.contains(branches[0]) && !again.contains { $0.contains("작업 공간을 지웠어요") }, "A's branch stays: \(again)")
        } else {
            try require(firstAgain.contains("A(Codex) 작업 공간을 지웠어요") && !FileManager.default.fileExists(atPath: entryA.path)
                        && !leftTwo.contains(branches[0]), "the unlocked A is removed by the first pick: \(again)")
        }
        try require(FileManager.default.fileExists(atPath: folders[1]) && leftTwo.contains(branches[1]), "B's worktree and branch stay")
        let records = try FileManager.default.contentsOfDirectory(atPath: rig.project.appendingPathComponent(".git").path).filter { $0.hasPrefix("darvis-kept-record-") }
        try require(records.isEmpty, "no record of A is left moved aside (\(records))")
    }

    @discardableResult
    static func compareGit(_ folder: URL, _ arguments: [String]) async throws -> String {
        let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", folder.path] + arguments,
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        let result = await ChildProcess.executeLocal(command, timeout: 30)
        guard result.status == 0 else { throw CheckError.failed("git \(arguments.joined(separator: " ")) failed") }
        return result.output
    }

    static var compareCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
def note(name,text):
 with open(os.path.join(logs,name),'a') as f:f.write(text.replace('\n',' ')+'\n')
thread=''
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{}}})
 elif method in ['thread/start','thread/resume']:
  note('cwd.log',p.get('cwd') or os.getcwd())
  thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn};note('starts.log','Codex '+text)
  final='CODEX-ANSWER: A안이 더 단순해요.\nDARVIS-OUTCOME: succeeded'
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }

    static var compareClaudeFixture: String { #"""
#!/usr/bin/env python3
import json,os,sys
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
args=sys.argv[1:]
def emit(value):print(json.dumps(value,ensure_ascii=False),flush=True)
def note(name,text):
 with open(os.path.join(logs,name),'a') as f:f.write(text.replace('\n',' ')+'\n')
session=args[args.index('--session-id')+1] if '--session-id' in args else args[args.index('--resume')+1]
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
prompt=json.loads(sys.stdin.readline())['message']['content']
prompt=prompt if isinstance(prompt,str) else json.dumps(prompt,ensure_ascii=False)
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':[],'mcp_servers':[],'permissionMode':'default'})
note('starts.log','Claude '+prompt);note('cwd.log',os.getcwd())
final='CLAUDE-ANSWER: B안이 충돌에 강해요.\nDARVIS-OUTCOME: succeeded'
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':final}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':final,'permission_denials':[]})
"""# }
}

private final class CompareInputs: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ input: String) { lock.withLock { list.append(input) } }
    var inputs: [String] { lock.withLock { list } }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Task<String, Error>?
    func set(_ task: Task<String, Error>) { lock.withLock { held = task } }
    var task: Task<String, Error>? { lock.withLock { held } }
}

private final class CompareGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        await withCheckedContinuation { (parked: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if opened { return true }
                waiting.append(parked); return false
            }
            if now { parked.resume() }
        }
    }
    func open() {
        let parked = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiting = [] }
            return waiting
        }
        parked.forEach { $0.resume() }
    }
}
