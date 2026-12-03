import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func compareNestedPick(_ rig: CompareRig, moved: Bool, separate: Bool, bare: Bool = false) async throws {
        let tag = (moved ? "-moved" : "-inplace") + (separate ? "-repo" : "-side") + (bare ? "-bare" : "")
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업 \(tag)"), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        var entryA = URL(fileURLWithPath: folders[0])
        if moved {
            let target = rig.root.appendingPathComponent("nested-entry-a" + tag)
            try await compareGit(rig.project, ["worktree", "move", folders[0], target.path])
            entryA = target
        }
        let inner = entryA.appendingPathComponent(separate ? "inner-repo" : "side"), draft = inner.appendingPathComponent("draft.txt")
        if bare {
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_OBJECT_DIRECTORY"] = rig.root.appendingPathComponent("outside-objects" + tag).path
            let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["init", "-q", "--bare", "--template=", inner.path],
                                               environment: environment, input: Data())
            try require(await ChildProcess.executeLocal(command, timeout: 30).status == 0, "a bare repository with outside objects is made")
            try require(!FileManager.default.fileExists(atPath: inner.appendingPathComponent("objects").path), "it has no objects folder of its own")
        } else if separate {
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try await compareGit(inner, ["init", "-q"])
        } else {
            try await compareGit(entryA, ["worktree", "add", "-q", "--detach", "side", "HEAD"])
        }
        try Data("draft\n".utf8).write(to: draft)

        let text = try await rig.pick(id, "B")
        try require(ConversationTools.ran(text) && text.contains("B(Claude Code) 결과를 남겼어요") && text.contains("A(Codex) 작업 공간은 지우지 못했어요")
                    && !text.contains("작업 공간을 지웠어요"), "A is named as not cleaned: \(text)")
        try require((try? String(contentsOf: draft, encoding: .utf8)) == "draft\n", "the inner draft survives")
        let list = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        if bare {
            try require(FileManager.default.fileExists(atPath: inner.appendingPathComponent("HEAD").path), "the bare repository stays")
        } else if separate {
            let status = try await compareGit(inner, ["status", "--porcelain"])
            try require(FileManager.default.fileExists(atPath: inner.appendingPathComponent(".git").path) && status.contains("draft.txt"),
                        "the inner repository still works (\(status))")
        } else {
            try require(list.contains(entryA.lastPathComponent + "/side\n"), "side is still a worktree of the project (\(list))")
        }
        let left = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(FileManager.default.fileExists(atPath: entryA.path) && list.contains("branch refs/heads/\(branches[0])") && left.contains(branches[0]),
                    "A's worktree and branch stay (\(left))")
        try require(FileManager.default.fileExists(atPath: folders[1]) && list.contains("branch refs/heads/\(branches[1])") && left.contains(branches[1]),
                    "B's worktree and branch stay")
        guard let run = CompareRun.group(id, in: await rig.store.all()) else { throw CheckError.failed("the run") }
        try require(run.picked == 1, "the pick of B is stored")
        if case .worktree(_, _, let removed) = run.entries[0].artifact { try require(!removed, "A is not marked removed") }

        if separate {
            try FileManager.default.removeItem(at: inner)
        } else {
            try FileManager.default.removeItem(at: draft)
            try await compareGit(rig.project, ["worktree", "remove", inner.path])
        }
        let again = try await rig.pick(id, "B")
        try require(again.contains("A(Codex) 작업 공간을 지웠어요") && !again.contains("지우지 못했어요"), "the retry removes A: \(again)")
        let after = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(!FileManager.default.fileExists(atPath: entryA.path) && !after.contains(branches[0]) && after.contains(branches[1])
                    && FileManager.default.fileExists(atPath: folders[1]), "A is gone, B stays (\(after))")
    }

    static func compareMoveInPick(_ rig: CompareRig) async throws {
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업 move-in"), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        let entryA = URL(fileURLWithPath: folders[0]), source = rig.root.appendingPathComponent("move-in-repo")
        let inner = entryA.appendingPathComponent("moved-in"), draft = inner.appendingPathComponent("draft.txt")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try await compareGit(source, ["init", "-q"])
        try Data("draft\n".utf8).write(to: source.appendingPathComponent("draft.txt"))
        let note = entryA.appendingPathComponent("aaa-notes.txt")
        try Data("notes\n".utf8).write(to: note)
        let moves = MoveInLog()
        AgentWorkspace.afterNestedCheckForCheck = { path in
            guard URL(fileURLWithPath: path).resolvingSymlinksInPath().path == entryA.resolvingSymlinksInPath().path else { return }
            if (try? FileManager.default.moveItem(at: source, to: URL(fileURLWithPath: path).appendingPathComponent("moved-in"))) != nil { moves.add(path) }
        }
        defer { AgentWorkspace.afterNestedCheckForCheck = nil }

        let text = try await rig.pick(id, "B")
        AgentWorkspace.afterNestedCheckForCheck = nil
        try require(moves.inputs.count == 1, "the repository moved into A after the check (\(moves.inputs))")
        try require(ConversationTools.ran(text) && text.contains("B(Claude Code) 결과를 남겼어요") && text.contains("A(Codex) 작업 공간은 지우지 못했어요")
                    && !text.contains("작업 공간을 지웠어요"), "A is named as not cleaned: \(text)")
        try require((try? String(contentsOf: draft, encoding: .utf8)) == "draft\n", "the moved-in draft survives inside A")
        try require((try? String(contentsOf: note, encoding: .utf8)) == "notes\n", "A's own untracked note survives")
        let aside = try FileManager.default.contentsOfDirectory(atPath: entryA.deletingLastPathComponent().path).filter { $0.contains(".darvis-kept-") }
        try require(aside.isEmpty, "A went back to its own path (\(aside))")
        let status = try await compareGit(inner, ["status", "--porcelain"])
        try require(FileManager.default.fileExists(atPath: inner.appendingPathComponent(".git").path) && status.contains("draft.txt"),
                    "the moved-in repository still works inside A (\(status))")
        let list = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        let left = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(list.contains("branch refs/heads/\(branches[0])") && left.contains(branches[0]), "A's worktree and branch stay (\(left))")
        try require(FileManager.default.fileExists(atPath: folders[1]) && left.contains(branches[1]), "B's worktree and branch stay")
        guard let run = CompareRun.group(id, in: await rig.store.all()) else { throw CheckError.failed("the run") }
        if case .worktree(_, _, let removed) = run.entries[0].artifact { try require(!removed, "A is not marked removed") }

        try FileManager.default.moveItem(at: inner, to: source)
        let again = try await rig.pick(id, "B")
        try require(again.contains("A(Codex) 작업 공간을 지웠어요") && !again.contains("지우지 못했어요"), "the retry removes A: \(again)")
        let after = try await compareGit(rig.project, ["branch", "--list", "darvis/*"]), listAfter = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        try require(!FileManager.default.fileExists(atPath: entryA.path) && !after.contains(branches[0]) && !listAfter.contains("branch refs/heads/\(branches[0])")
                    && after.contains(branches[1]), "A is gone, B stays (\(after))")
        try require((try? String(contentsOf: source.appendingPathComponent("draft.txt"), encoding: .utf8)) == "draft\n", "the repository moved out keeps its draft")
    }

    static func compareSwapInPick(_ rig: CompareRig, late: Bool = false) async throws {
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업 swap-in" + (late ? "-late" : "")), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        let entryA = URL(fileURLWithPath: folders[0]), outside = rig.root.appendingPathComponent("swap-in-outside" + (late ? "-late" : ""))
        let source = outside.appendingPathComponent("repo"), site = entryA.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("own\n".utf8).write(to: site.appendingPathComponent("draft.txt"))
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try await compareGit(source, ["init", "-q"])
        try Data("draft\n".utf8).write(to: source.appendingPathComponent("draft.txt"))
        let moves = MoveInLog()
        let swap: @Sendable (String) -> Void = { path in
            let url = URL(fileURLWithPath: path)
            guard moves.inputs.isEmpty, url.lastPathComponent == "site", url.deletingLastPathComponent().lastPathComponent.contains(".darvis-kept-") else { return }
            guard (try? FileManager.default.moveItem(at: url, to: outside.appendingPathComponent("site-old"))) != nil,
                  (try? FileManager.default.moveItem(at: source, to: url)) != nil else { return }
            moves.add(path)
        }
        if late { AgentWorkspace.beforeFolderDeletionsForCheck = swap } else { AgentWorkspace.afterSweepListForCheck = swap }
        defer { AgentWorkspace.afterSweepListForCheck = nil; AgentWorkspace.beforeFolderDeletionsForCheck = nil }

        let text = try await rig.pick(id, "B")
        AgentWorkspace.afterSweepListForCheck = nil
        AgentWorkspace.beforeFolderDeletionsForCheck = nil
        try require(moves.inputs.count == 1, "the repository was swapped in \(late ? "just before the first deletion in" : "after the cleanup listed") site (\(moves.inputs))")
        try require((try? String(contentsOf: site.appendingPathComponent("draft.txt"), encoding: .utf8)) == "draft\n",
                    "the swapped-in repository keeps its draft inside A")
        try require((try? String(contentsOf: outside.appendingPathComponent("site-old/draft.txt"), encoding: .utf8)) == "own\n",
                    "A's own draft moved out with site is not deleted there")
        try require(ConversationTools.ran(text) && text.contains("B(Claude Code) 결과를 남겼어요") && text.contains("A(Codex) 작업 공간은 지우지 못했어요")
                    && !text.contains("작업 공간을 지웠어요"), "A is named as not cleaned: \(text)")
        let aside = try FileManager.default.contentsOfDirectory(atPath: entryA.deletingLastPathComponent().path).filter { $0.hasPrefix(entryA.lastPathComponent + ".darvis-kept-") }
        try require(aside.isEmpty, "A went back to its own path (\(aside))")
        try require(FileManager.default.fileExists(atPath: entryA.appendingPathComponent(".git").path), "A keeps its .git file")
        let status = try await compareGit(site, ["status", "--porcelain"])
        try require(status.contains("draft.txt"), "the swapped-in repository still works inside A (\(status))")
        let list = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        let left = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(list.contains("branch refs/heads/\(branches[0])") && left.contains(branches[0]), "A's worktree and branch stay (\(left))")
        try require(FileManager.default.fileExists(atPath: folders[1]) && left.contains(branches[1]), "B's worktree and branch stay")
        guard let run = CompareRun.group(id, in: await rig.store.all()) else { throw CheckError.failed("the run") }
        if case .worktree(_, _, let removed) = run.entries[0].artifact { try require(!removed, "A is not marked removed") }

        try FileManager.default.moveItem(at: site, to: source)
        let again = try await rig.pick(id, "B")
        try require(again.contains("A(Codex) 작업 공간을 지웠어요") && !again.contains("지우지 못했어요"), "the retry removes A: \(again)")
        let after = try await compareGit(rig.project, ["branch", "--list", "darvis/*"]), listAfter = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        try require(!FileManager.default.fileExists(atPath: entryA.path) && !after.contains(branches[0]) && !listAfter.contains("branch refs/heads/\(branches[0])")
                    && after.contains(branches[1]), "A is gone, B stays (\(after))")
        try require((try? String(contentsOf: source.appendingPathComponent("draft.txt"), encoding: .utf8)) == "draft\n", "the repository moved out keeps its draft")
    }

    static func compareKilledAsidePick(_ rig: CompareRig, pruned: Bool) async throws {
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업 killed-aside" + (pruned ? "-pruned" : "")), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        let entryA = URL(fileURLWithPath: folders[0])
        try Data("only on A\n".utf8).write(to: entryA.appendingPathComponent("a-only.txt"))
        try await compareGit(entryA, ["add", "a-only.txt"])
        try await compareGit(entryA, ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "A only"])
        let commit = try await compareGit(entryA, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let picked = try await rig.pickVariant("B", group: id, turn: UUID())
        try require(picked.contains("B(Claude Code)를 골랐어요"), "the pick of B is stored (\(picked))")
        let aside = URL(fileURLWithPath: entryA.path + ".darvis-kept-0badc0de")
        try FileManager.default.moveItem(at: entryA, to: aside)
        if pruned { _ = try await compareGit(rig.project, ["worktree", "prune", "--expire", "now"]) }

        let text = try await rig.pick(id, "B")
        try require(ConversationTools.ran(text) && text.contains("A(Codex) 작업 공간은 지우지 못했어요") && !text.contains("작업 공간을 지웠어요"),
                    "A is named as not cleaned: \(text)")
        let tip = try? await compareGit(rig.project, ["rev-parse", "refs/heads/\(branches[0])"])
        if pruned {
            try require(tip?.trimmingCharacters(in: .whitespacesAndNewlines) == commit
                        && (try? String(contentsOf: aside.appendingPathComponent("a-only.txt"), encoding: .utf8)) == "only on A\n",
                        "A's branch with its commit and its folder aside stay")
            return
        }
        let list = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        try require(list.contains("branch refs/heads/\(branches[0])") && tip?.trimmingCharacters(in: .whitespacesAndNewlines) == commit,
                    "A's registration and branch with its commit stay (\(list))")
        try require((try? String(contentsOf: entryA.appendingPathComponent("a-only.txt"), encoding: .utf8)) == "only on A\n"
                    && !FileManager.default.fileExists(atPath: aside.path), "A's files are back at its own path")
        let status = try await compareGit(entryA, ["status", "--porcelain"])
        try require(status.isEmpty, "A is a working worktree again (\(status))")
        guard let run = CompareRun.group(id, in: await rig.store.all()) else { throw CheckError.failed("the run") }
        if case .worktree(_, _, let removed) = run.entries[0].artifact { try require(!removed, "A is not marked removed") }

        let again = try await rig.pick(id, "B")
        let after = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(again.contains("A(Codex) 작업 공간을 지웠어요") && !again.contains("지우지 못했어요") && !FileManager.default.fileExists(atPath: entryA.path)
                    && !after.contains(branches[0]) && after.contains(branches[1]), "the next pick removes A: \(again)")
        let common = try await compareGit(rig.project, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let records = (try? FileManager.default.contentsOfDirectory(atPath: common + "/darvis-kept")) ?? []
        let rootA = run.entries[0].taskID.uuidString.lowercased()
        try require(!records.contains { $0.contains(rootA) }, "no record of A's root is left (\(records))")
    }

    static func compareKilledMovedPick(_ rig: CompareRig, prunedOnPutBack: Bool = false, latePrune: Bool = false) async throws {
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업 killed-moved" + (prunedOnPutBack ? "-put-back" : "") + (latePrune ? "-late" : "")), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        let entryA = URL(fileURLWithPath: folders[0])
        try Data("only on A\n".utf8).write(to: entryA.appendingPathComponent("a-only.txt"))
        try await compareGit(entryA, ["add", "a-only.txt"])
        try await compareGit(entryA, ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "A only"])
        let commit = try await compareGit(entryA, ["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let moved = rig.root.appendingPathComponent("killed-moved-a" + (prunedOnPutBack ? "-put-back" : "") + (latePrune ? "-late" : ""))
        try await compareGit(rig.project, ["worktree", "move", folders[0], moved.path])
        let asides = MoveInLog()
        AgentWorkspace.afterAsideRenameForCheck = { path, aside in
            guard URL(fileURLWithPath: path).lastPathComponent == moved.lastPathComponent else { return false }
            asides.add(aside)
            return true
        }
        defer { AgentWorkspace.afterAsideRenameForCheck = nil }
        let first = try await rig.pick(id, "B")
        AgentWorkspace.afterAsideRenameForCheck = nil
        try require(asides.inputs.count == 1, "the cleanup stopped right after renaming A aside (\(asides.inputs), \(first))")
        let aside = URL(fileURLWithPath: asides.inputs[0])
        if prunedOnPutBack {
            let project = rig.project, prunes = MoveInLog()
            AgentWorkspace.beforeRenameBackForCheck = { path in
                guard !latePrune, URL(fileURLWithPath: path).lastPathComponent == moved.lastPathComponent else { return }
                _ = try? await compareGit(project, ["worktree", "prune", "--expire", "now"])
                if let list = try? await compareGit(project, ["worktree", "list", "--porcelain"]), !list.contains("branch refs/heads/\(branches[0])") { prunes.add(path) }
            }
            defer { AgentWorkspace.beforeRenameBackForCheck = nil }
            let second = try await rig.pick(id, "B")
            AgentWorkspace.beforeRenameBackForCheck = nil
            try require(prunes.inputs.count == (latePrune ? 0 : 1), "A's registration was pruned right before the rename back (\(prunes.inputs), \(second))")
            try require((try? String(contentsOf: moved.appendingPathComponent("a-only.txt"), encoding: .utf8)) == "only on A\n"
                        && !FileManager.default.fileExists(atPath: aside.path), "A's folder is back at its moved path")
            try require(second.contains("A(Codex) 작업 공간은 지우지 못했어요"), "the second pick names A as not cleaned: \(second)")
            if latePrune {
                let common = try await compareGit(rig.project, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).trimmingCharacters(in: .whitespacesAndNewlines)
                try FileManager.default.removeItem(atPath: common + "/worktrees/" + entryA.lastPathComponent)
                let list = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
                try require(!list.contains("branch refs/heads/\(branches[0])"), "A's registration is gone after the put-back (\(list))")
            }

            let text = try await rig.pick(id, "B")
            let tip = try? await compareGit(rig.project, ["rev-parse", "--verify", "-q", "refs/heads/\(branches[0])"])
            try require(tip?.trimmingCharacters(in: .whitespacesAndNewlines) == commit, "A's branch with its commit stays")
            try require((try? String(contentsOf: moved.appendingPathComponent("a-only.txt"), encoding: .utf8)) == "only on A\n", "A's folder put back stays")
            try require(ConversationTools.ran(text) && text.contains("A(Codex) 작업 공간은 지우지 못했어요") && !text.contains("A(Codex) 작업 공간을 지웠어요"),
                        "A is named as not cleaned: \(text)")
            return
        }
        _ = try await compareGit(rig.project, ["worktree", "prune", "--expire", "now"])
        let pruned = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        try require(!pruned.contains("branch refs/heads/\(branches[0])"), "A's registration is gone (\(pruned))")

        let text = try await rig.pick(id, "B")
        let tip = try? await compareGit(rig.project, ["rev-parse", "--verify", "-q", "refs/heads/\(branches[0])"])
        try require(tip?.trimmingCharacters(in: .whitespacesAndNewlines) == commit, "A's branch with its commit stays")
        try require((try? String(contentsOf: aside.appendingPathComponent("a-only.txt"), encoding: .utf8)) == "only on A\n", "A's folder aside stays")
        try require(ConversationTools.ran(text) && text.contains("A(Codex) 작업 공간은 지우지 못했어요") && !text.contains("A(Codex) 작업 공간을 지웠어요"),
                    "A is named as not cleaned: \(text)")
    }

    static func compareLockInPick(_ rig: CompareRig, beforeSweep: Bool) async throws {
        let tag = beforeSweep ? "before-sweep" : "after-nested"
        await rig.host.setCompareWriter { _, _, _ in #"{"lines":{"A":"카드형","B":"목록형"},"pick":"B","reason":"읽기 쉬워요"}"# }
        let (_, group) = try await rig.run(try rig.call(mode: "build", question: "설정 화면 목업 lock \(tag)"), turn: UUID())
        let folders = group.compactMap(\.buildStart?.directory), branches = group.compactMap(\.buildStart?.branch)
        try require(folders.count == 2 && branches.count == 2, "both entries ran in worktrees (\(folders))")
        await rig.host.checkCompare()
        guard let id = group.first?.compare?.group else { throw CheckError.failed("a group id") }
        let entryA = URL(fileURLWithPath: folders[0]), draft = entryA.appendingPathComponent("draft.txt"), project = rig.project
        try Data("draft\n".utf8).write(to: draft)
        let locks = MoveInLog()
        let seam: @Sendable (String) async -> Void = { path in
            guard URL(fileURLWithPath: path).lastPathComponent == entryA.lastPathComponent else { return }
            if (try? await compareGit(project, ["worktree", "lock", entryA.lastPathComponent])) != nil { locks.add(path) }
        }
        if beforeSweep { AgentWorkspace.beforeSweepForCheck = seam } else { AgentWorkspace.afterNestedCheckForCheck = seam }
        defer { AgentWorkspace.beforeSweepForCheck = nil; AgentWorkspace.afterNestedCheckForCheck = nil }

        let text = try await rig.pick(id, "B")
        AgentWorkspace.beforeSweepForCheck = nil
        AgentWorkspace.afterNestedCheckForCheck = nil
        try require(locks.inputs.count == 1, "the lock on A succeeded during the cleanup (\(locks.inputs))")
        try require((try? String(contentsOf: draft, encoding: .utf8)) == "draft\n", "A's draft survives at A's own path")
        try require(ConversationTools.ran(text) && text.contains("B(Claude Code) 결과를 남겼어요") && text.contains("A(Codex) 작업 공간은 지우지 못했어요")
                    && !text.contains("작업 공간을 지웠어요"), "A is named as not cleaned: \(text)")
        let aside = try FileManager.default.contentsOfDirectory(atPath: entryA.deletingLastPathComponent().path).filter { $0.hasPrefix(entryA.lastPathComponent + ".darvis-kept-") }
        try require(aside.isEmpty, "A went back to its own path (\(aside))")
        let records = try FileManager.default.contentsOfDirectory(atPath: rig.project.appendingPathComponent(".git").path).filter { $0.hasPrefix("darvis-kept-record-" + entryA.lastPathComponent + "-") }
        try require(records.isEmpty, "git's record of A went back to its place (\(records))")
        let list = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        let left = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
        try require(list.contains("branch refs/heads/\(branches[0])\nlocked") && left.contains(branches[0]), "A's worktree, its lock and its branch stay (\(list))")
        try require(FileManager.default.fileExists(atPath: folders[1]) && left.contains(branches[1]), "B's worktree and branch stay")
        guard let run = CompareRun.group(id, in: await rig.store.all()) else { throw CheckError.failed("the run") }
        if case .worktree(_, _, let removed) = run.entries[0].artifact { try require(!removed, "A is not marked removed") }

        if beforeSweep {
            let worktrees = rig.project.appendingPathComponent(".git/worktrees")
            try FileManager.default.moveItem(at: worktrees.appendingPathComponent(entryA.lastPathComponent),
                                             to: worktrees.deletingLastPathComponent().appendingPathComponent("darvis-kept-record-\(entryA.lastPathComponent)-killed"))
            let killed = try await rig.pick(id, "B")
            let branchesKilled = try await compareGit(rig.project, ["branch", "--list", "darvis/*"])
            try require(killed.contains("A(Codex) 작업 공간은 지우지 못했어요") && !killed.contains("작업 공간을 지웠어요") && branchesKilled.contains(branches[0])
                        && (try? String(contentsOf: draft, encoding: .utf8)) == "draft\n", "A stays after a killed cleanup: \(killed)")
            try require(FileManager.default.fileExists(atPath: worktrees.appendingPathComponent(entryA.lastPathComponent + "/locked").path),
                        "git's record of A, with its lock, is back in its place")
        }

        try await compareGit(rig.project, ["worktree", "unlock", entryA.path])
        let again = try await rig.pick(id, "B")
        try require(again.contains("A(Codex) 작업 공간을 지웠어요") && !again.contains("지우지 못했어요"), "the retry removes A: \(again)")
        let after = try await compareGit(rig.project, ["branch", "--list", "darvis/*"]), listAfter = try await compareGit(rig.project, ["worktree", "list", "--porcelain"])
        try require(!FileManager.default.fileExists(atPath: entryA.path) && !after.contains(branches[0]) && !listAfter.contains("branch refs/heads/\(branches[0])")
                    && after.contains(branches[1]) && FileManager.default.fileExists(atPath: folders[1]), "A is gone, B stays (\(after))")
    }
}

final class MoveInLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ path: String) { lock.withLock { list.append(path) } }
    var inputs: [String] { lock.withLock { list } }
}
