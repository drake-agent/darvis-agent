import AppKit
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    struct WorkReceiptContext {
        let root: URL, project: URL, plain: URL, gone: URL
        let store: TaskStore, host: HostClient
    }

    static func workReceiptCheck(render: URL? = nil) async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-work-receipt-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project"), plain = root.appendingPathComponent("plain"), gone = root.appendingPathComponent("gone")
        let logs = root.appendingPathComponent("logs")
        for folder in [project, plain, gone, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(workReceiptCodexFixture.utf8).write(to: codex)
        try Data(crossReviewClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        for repo in [project, gone] {
            try crossReviewGit(repo, "init", "-q")
            try "first\n".write(to: repo.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
            try "theirs\n".write(to: repo.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
            try crossReviewGit(repo, "add", ".")
            try crossReviewGit(repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        }
        let storeDirectory = root.appendingPathComponent("store")
        let store = try TaskStore(directory: storeDirectory)
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project, plain, gone], claudeExecutable: claude, approvalDirectory: root)
        let c = WorkReceiptContext(root: root, project: project, plain: plain, gone: gone, store: store, host: host)

        var built: TaskRecord?
        let cases: [(String, (WorkReceiptContext) async throws -> Void)] = [
            ("WR-1", { built = try await workReceiptBuild($0) }),
            ("WR-2", { _ in try await workReceiptRestart(storeDirectory, try crossReviewUnwrap(built, "WR-1 ran")) }),
            ("WR-3", workReceiptMissing),
            ("WR-4", workReceiptNone),
            ("WR-5", { _ in try workReceiptOldRecord() }),
            ("WR-6", { _ in try workReceiptPhone(try crossReviewUnwrap(built, "WR-1 ran")) }),
            ("WR-7", { _ in try workReceiptLineTotals() }),
            ("WR-8", { _ in try await workReceiptRender(try crossReviewUnwrap(built, "WR-1 ran"), to: render) }),
            ("WR-9", { _ in try await workReceiptHugeChange() }),
            ("WR-10", { _ in try workReceiptUserArgument() }),
            ("WR-11", workReceiptManyTasks),
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await run(c); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
        }
        print("WORK-RECEIPT-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("work receipt: \(failed) failed") }
        print("WORK_RECEIPT_OK")
    }

    static func workReceiptBuild(_ c: WorkReceiptContext) async throws -> TaskRecord {
        try "alex's own edit\n".write(to: c.project.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        let key = "gh" + "p_" + String(repeating: "Zq9x", count: 9)
        let build = try await workReceiptRun(c, project: c.project,
                                             prompt: "STEPS:75|SECRET|WRITE:base.txt=agent edit|WRITE:a.txt=new line VERDICT_CLEAN")
        let receipt = try crossReviewUnwrap(build.workReceipt, "a finished 만들기 task has a receipt")
        try require(receipt.paths == ["a.txt", "base.txt"] && receipt.count == 2, "the receipt names the two changed paths (\(receipt))")
        try require(receipt.added == 2 && receipt.removed == 1, "+2 −1: base.txt +1 −1, the new a.txt +1 (\(receipt.added) \(receipt.removed))")
        try require(receipt.preRun == ["other.txt"] && receipt.reason == nil, "the file changed before the run is kept apart, not counted")
        let steps = try crossReviewUnwrap(build.stepLog, "a finished 만들기 task has a step log")
        try require(steps.count == WorkReceipt.stepLimit, "the step log keeps the last 60 of 76 steps (\(steps.count))")
        let numbered = steps.compactMap { step in step.detail.hasPrefix("echo step ") ? Int(step.detail.dropFirst("echo step ".count)) : nil }
        try require(numbered == Array(17...75), "the oldest steps are dropped and the rest stay in time order (\(numbered.first ?? 0)…)")
        let printed = steps.last.map { "\($0.kind.rawValue) \($0.detail)" } ?? "-"
        try require(steps.last?.kind == .run && !numbered.isEmpty && !steps.contains { $0.detail.contains(key) || $0.detail.contains("Zq9xZq9x") },
                    "a step that printed a key is stored masked (\(printed))")
        try require(steps.allSatisfy { $0.detail.count <= WorkReceipt.detailLimit && $0.callID == nil && $0.state != .running },
                    "details cut to 160 characters, no call ids, nothing left running")
        try require(steps.first { $0.detail == "echo step 70" }?.state == .failed && steps.first { $0.detail == "echo step 69" }?.state == .done,
                    "the step that failed is marked failed")
        let settled = try await crossReviewSettled(c.toCross, build.id)
        try require(settled.workReceipt == receipt && settled.crossReview?.state == .clean, "the review settles; the receipt stays as read at the end")
        try crossReviewGit(c.project, "checkout", "--", ".")
        try? FileManager.default.removeItem(at: c.project.appendingPathComponent("a.txt"))
        return settled
    }

    static func workReceiptRestart(_ directory: URL, _ build: TaskRecord) async throws {
        let reopened = try TaskStore(directory: directory)
        let again = try crossReviewUnwrap(await reopened.get(build.id), "the task is in the reopened store")
        try require(again.workReceipt == build.workReceipt && again.stepLog == build.stepLog && again.stepLog?.count == 60,
                    "after a restart the receipt and step log are the same")
    }

    static func workReceiptMissing(_ c: WorkReceiptContext) async throws {
        let plain = try await workReceiptRun(c, project: c.plain, prompt: "WRITE:x.txt=hello")
        try require(plain.workReceipt == .missing(CrossReview.Reason.noStart) && plain.stepLog == [],
                    "no BuildStart → no paths and a reason (\(String(describing: plain.workReceipt)))")
        let settled = try await crossReviewSettled(c.toCross, plain.id)
        try require(settled.crossReview?.state == .notRun && settled.workReceipt != nil, "a review that does not run still leaves a receipt")
        let gone = try await workReceiptRun(c, project: c.gone, prompt: "WRITE:base.txt=edit|RMTREE")
        try require(gone.workReceipt == .missing(CrossReview.Reason.folderGone), "folder gone → a reason (\(String(describing: gone.workReceipt)))")
        let crash = c.root.appendingPathComponent("crashing-claude.sh")
        try Data("#!/bin/sh\necho 'dyld: missing library' >&2\nexit 1\n".utf8).write(to: crash)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: crash.path)
        let lone = HostClient(store: c.store, codexExecutable: nil, allowedProjects: [c.project], claudeExecutable: crash, approvalDirectory: c.root)
        var request = TaskRequest(kind: .claude, prompt: "고치기", target: "Claude Code", projectPath: c.project.path)
        request.codexPrompt = .init(original: "고치기", text: "고치기")
        let submitted = try await lone.submit(request)
        let failed = try await inputRecord(c.store, id: submitted.id) { $0.status.isTerminal && $0.workReceipt != nil }
        try require(failed.status == .failed && failed.workReceipt?.paths == [] && failed.workReceipt?.reason == nil && failed.stepLog == [],
                    "a task that failed before its session opened still gets a receipt (\(failed.status.rawValue) \(String(describing: failed.workReceipt)))")
    }

    static func workReceiptNone(_ c: WorkReceiptContext) async throws {
        for mode in [AgentMode.plan, .review] {
            let task = try await workReceiptRun(c, project: c.project, prompt: "STEPS:3", mode: mode, waitForReceipt: false)
            try await Task.sleep(for: .milliseconds(300))
            let stored = await c.store.get(task.id)
            try require(stored?.workReceipt == nil && stored?.stepLog == nil, "a \(mode.rawValue) task keeps no receipt and no step log")
        }
        let reviews = await c.store.all().filter { $0.reviewOf != nil }
        try require(!reviews.isEmpty && reviews.allSatisfy { $0.status.isTerminal && $0.workReceipt == nil && $0.stepLog == nil },
                    "a cross-review task keeps no receipt and no step log (\(reviews.count))")
        let sum = try await c.host.submit(TaskRequest(kind: .calculate, prompt: "12+30 계산해 줘", target: "Darvis 계산"))
        let done = try await inputRecord(c.store, id: sum.id) { $0.status.isTerminal }
        try require(done.workReceipt == nil && done.stepLog == nil, "a non-coding task keeps no receipt")
        var stray = TaskRecord(kind: .codex, title: "t", prompt: "t", target: "Codex", status: .completed)
        stray.agentMode = .plan
        try require(!WorkReceipt.qualifies(stray), "the rule leaves out a 계획 task")
    }

    static func workReceiptOldRecord() throws {
        let record = TaskRecord(kind: .codex, title: "옛 작업", prompt: "고치기", target: "Codex", status: .completed)
        let text = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        try require(!text.contains("workReceipt") && !text.contains("stepLog"), "a record without them encodes without the keys")
        let old = try JSONDecoder().decode(TaskRecord.self, from: Data(text.utf8))
        try require(old.workReceipt == nil && old.stepLog == nil, "an older record decodes")
        let again = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        try require(!again.contains("workReceipt") && !again.contains("stepLog"), "re-encoding keeps them absent")
    }

    static func workReceiptPhone(_ build: TaskRecord) throws {
        let phone = PhoneTaskFilter.record(build)
        try require(phone.workReceipt == WorkReceipt(count: 2, added: 2, removed: 1) && phone.stepLog == nil, "the phone gets the counts only")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(phone)) as? [String: Any]
        let receipt = json?["workReceipt"] as? [String: Any]
        try require(Set(receipt?.keys.map { $0 } ?? []) == ["count", "added", "removed"] && json?["stepLog"] == nil,
                    "the phone JSON has the three count keys and no paths, preRun, reason or stepLog (\(receipt?.keys.sorted() ?? []))")
        var missing = build
        missing.workReceipt = .missing(CrossReview.Reason.folderGone)
        let sent = String(decoding: try JSONEncoder().encode(PhoneTaskFilter.record(missing)), as: UTF8.self)
        try require(!sent.contains(CrossReview.Reason.folderGone), "a receipt with a reason sends no reason text")
    }

    static func workReceiptLineTotals() throws {
        try require(AgentWorkspace.numstatTotals("3\t1\ta.txt\0-\t-\tlogo.png\0" + "2\t0\t\0old.txt\0new.txt\0") == (5, 1),
                    "numstat totals: binary counts 0, a rename's fields are skipped")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-wr-lines-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = folder.appendingPathComponent("big.txt")
        try String(repeating: "line of text\n", count: 30_000).write(to: big, atomically: true, encoding: .utf8)
        let open = folder.appendingPathComponent("open.txt")
        try "a\nb".write(to: open, atomically: true, encoding: .utf8)
        let binary = folder.appendingPathComponent("blob.bin")
        try Data([0x89, 0x50, 0x00, 0x0a, 0x0a]).write(to: binary)
        try require(AgentWorkspace.newFileLines(big) == 30_000 && AgentWorkspace.newFileLines(open) == 2 && AgentWorkspace.newFileLines(binary) == 0,
                    "a big new file counts all its lines, a last line without a break counts, a binary counts 0")
    }

    static func workReceiptHugeChange() async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-wr-huge-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        try crossReviewGit(repo, "init", "-q")
        for name in ["a.txt", "b.txt", "pre.txt"] { try "start\n".write(to: repo.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try crossReviewGit(repo, "add", ".")
        try crossReviewGit(repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        try "alex\n".write(to: repo.appendingPathComponent("pre.txt"), atomically: true, encoding: .utf8)
        let start = try crossReviewUnwrap(await AgentWorkspace.startState(repo, worktree: false), "start state")
        try ("start\n" + String(repeating: String(repeating: "A", count: 63) + "\n", count: 263_000))
            .write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "start\nmore\n".write(to: repo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let read = try crossReviewUnwrap(await AgentWorkspace.changes(repo, base: start.head, excluding: start.dirty, withDiff: false),
                                         "the receipt read does not fail on a patch past the output limit")
        let receipt = WorkReceipt.read(paths: read.paths, preRun: start.dirty, added: read.added, removed: read.removed)
        try require(receipt.paths == ["a.txt", "b.txt"] && receipt.added == 263_001 && receipt.removed == 0 && receipt.preRun == ["pre.txt"],
                    "a huge change keeps both paths and +263001 −0 (\(receipt.filesLine))")
    }

    static func workReceiptManyTasks(_ c: WorkReceiptContext) async throws {
        var request = TaskRequest(kind: .codex, prompt: "STEPS:65|SLEEP:6", target: "Codex", projectPath: c.plain.path)
        request.codexPrompt = .init(original: request.prompt, text: request.prompt)
        let long = try await c.host.submitCodex(request)
        _ = try await inputRecord(c.store, id: long.id) { $0.status == .running && $0.provider?.acceptedAt != nil }
        try await Task.sleep(for: .seconds(1))
        var others: [UUID] = []
        for _ in 0..<21 {
            var plan = TaskRequest(kind: .codex, prompt: "STEPS:1", target: "Codex", projectPath: c.project.path)
            plan.codexPrompt = .init(original: plan.prompt, text: plan.prompt)
            plan.agentMode = AgentMode.plan.rawValue
            others.append(try await c.host.submitCodex(plan).id)
        }
        for id in others { _ = try await inputRecord(c.store, id: id) { $0.status.isTerminal } }
        try require(await c.store.get(long.id)?.status.isTerminal == false, "the long run is still running after the 21 others ended")
        let done = try await inputRecord(c.store, id: long.id) { $0.status.isTerminal && $0.workReceipt != nil }
        try require(done.stepLog?.count == WorkReceipt.stepLimit && done.stepLog?.last?.detail == "echo step 65",
                    "the long run keeps its last 60 steps (\(done.stepLog?.count ?? 0))")
    }

    static func workReceiptUserArgument() throws {
        let login = "robin" + ":" + "hunter2-" + "Secret", proxy = "me" + ":" + "hunter2-" + "Secret"
        for command in ["curl --user '\(login)' https://api.example.com/x", "curl -u \(login) https://api.example.com",
                        "curl --user=\(login) https://x", "curl -x proxy:8080 --proxy-user \"\(proxy)\" https://x",
                        "curl -u \(login)\\"] {
            let stored = WorkReceipt.logged(AgentStep(kind: .run, tool: "command", detail: command))
            try require(!stored.detail.contains("hunter2") && stored.detail.contains(SecretText.mark),
                        "a login argument's password is masked: \(stored.detail)")
        }
        let spaced = "robin" + ":" + "orchard" + " violet" + " cedar", escaped = "robin" + ":" + "orchard\\\"" + " violet" + " cedar"
        for command in ["curl --user '\(spaced)' https://api.example.com/check", "curl --user \"\(spaced)\" https://x",
                        "curl -x proxy:8080 --proxy-user \"\(spaced)\" https://x", "curl -u '\(spaced)' https://x",
                        "curl --user \"\(escaped)\" https://x", "curl --user robin" + ":" + "\"orchard violet cedar\" https://x"] {
            let stored = WorkReceipt.logged(AgentStep(kind: .run, tool: "command", detail: command))
            try require(["orchard", "violet", "cedar"].allSatisfy { !stored.detail.contains($0) } && stored.detail.contains(SecretText.mark),
                        "a quoted password with spaces is masked whole: \(stored.detail)")
        }
        let cutLogin = "robin" + ":" + "orchard " + String(repeating: "x", count: 92) + "\\\" violet cedar"
        let cutStep = ToolActivity.step(tool: "Bash", input: ["command": "curl --user \"\(cutLogin)\" https://example.com"])
        try require(cutStep.detail.count == 120 && cutStep.detail.hasSuffix("x\\"), "the cut ends on the lone backslash (\(cutStep.detail.count))")
        let cut = WorkReceipt.logged(cutStep)
        try require(cut.detail.hasPrefix("curl --user \"robin" + ":") && cut.detail.contains(SecretText.mark)
                        && !cut.detail.contains("orchard") && !cut.detail.contains("x"),
                    "a login cut on a lone backslash is masked to the end: \(cut.detail)")
        let push = WorkReceipt.logged(AgentStep(kind: .run, tool: "command", detail: "git push -u origin main"))
        try require(push.detail == "git push -u origin main", "a -u flag with no login is left as it is")
    }

    @MainActor static func workReceiptRender(_ build: TaskRecord, to directory: URL?) async throws {
        let receipt = try crossReviewUnwrap(build.workReceipt, "WR-1 receipt")
        try require(WorkReceiptView.shows(build), "a finished 만들기 task with a receipt shows the block")
        try require(WorkReceiptView.outcomeLine(build) == "성공 · Claude Code 리뷰 · 문제 없음", "line 1: outcome and the review line (\(WorkReceiptView.outcomeLine(build)))")
        try require(receipt.filesLine == "바뀐 파일 2개 · +2 −1" && WorkReceipt.stepsLine(60) == "단계 60개", "level 2 and 3 titles")
        try require(WorkReceiptView.fileRows(receipt) == [.init(path: "a.txt", preRun: false), .init(path: "base.txt", preRun: false),
                                                         .init(path: "other.txt", preRun: true)], "the open file list marks the pre-run file")
        var old = build
        old.workReceipt = nil
        try require(!WorkReceiptView.shows(old), "an older task without a receipt shows no block")
        var heights: [String: CGFloat] = [:]
        for (name, files, steps) in [("closed", false, false), ("files-open", true, false), ("steps-open", false, true)] {
            let view = WorkReceiptView(task: build, receipt: receipt, filesOpen: files, stepsOpen: steps)
            heights[name] = try await workReceiptPicture(AnyView(view), to: directory?.appendingPathComponent("work-receipt-\(name).png"))
        }
        let closed = heights["closed"] ?? 0
        try require(closed > 0 && (heights["files-open"] ?? 0) > closed + 30 && (heights["steps-open"] ?? 0) > closed + 200,
                    "opening the files and the steps each shows their rows (\(heights))")
    }

    @MainActor static func workReceiptPicture(_ view: AnyView, to file: URL?) async throws -> CGFloat {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let content = view.darvisPadding(.roomy).frame(width: 460, alignment: .topLeading)
            .background(Color(white: 0.97)).environment(\.colorScheme, .light)
        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize
        hosting.frame.size = size
        guard let file else { return size.height }
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CheckError.failed("no image for \(file.lastPathComponent)") }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try crossReviewUnwrap(bitmap.representation(using: .png, properties: [:]), "PNG for \(file.lastPathComponent)").write(to: file)
        return size.height
    }

    @MainActor static func workReceiptLiveCheck(_ dir: URL, pictures: URL) async throws {
        setbuf(stdout, nil)
        func which(_ name: String) throws -> URL {
            for folder in ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: url.path) { return url }
            }
            throw CheckError.failed("\(name) not installed")
        }
        let project = dir.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try crossReviewGit(project, "init", "-q")
        try "def add(a, b):\n    return a + b\n".write(to: project.appendingPathComponent("calc.py"), atomically: true, encoding: .utf8)
        try "# calc\n\nAdds numbers.\n".write(to: project.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try crossReviewGit(project, "add", ".")
        try crossReviewGit(project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "calc")
        let store = try TaskStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        let host = HostClient(store: store, codexExecutable: try which("codex"), allowedProjects: [project],
                              claudeExecutable: try which("claude"), approvalDirectory: dir)
        let prompt = "이 폴더의 calc.py에 두 수를 곱하는 mul(a, b) 함수를 추가하고, README.md 끝에 'mul(a, b)는 두 수를 곱한다.' 한 줄을 추가해 줘. 이 두 파일 말고는 아무것도 바꾸지 말고, 보드·카드·다른 에이전트 호출 없이 해. Dasks 카드 작업이 아니야." // copy:prompt
        var request = TaskRequest(kind: .codex, prompt: prompt, target: "Codex", projectPath: project.path)
        request.codexPrompt = .init(original: prompt, text: prompt)
        let build = try await host.submitCodex(request)
        print("build task \(build.id)")
        let deadline = Date().addingTimeInterval(900) // pattern-ok:
        var answered: Set<UUID> = []
        while Date() < deadline { // pattern-ok:
            guard let current = await store.get(build.id) else { throw CheckError.failed("build task gone") }
            if let approval = current.pendingApproval, answered.insert(approval.id).inserted {
                print("accept \(approval.kind.rawValue): \(approval.command ?? approval.reason ?? "-")")
                _ = try await host.decideApproval(build.id, submission: .init(approval: approval, decision: .accept))
            }
            if current.status.isTerminal, current.workReceipt != nil, current.crossReview.map({ $0.state != .pending }) ?? true { break }
            try await Task.sleep(for: .seconds(2))
        }
        let done = try crossReviewUnwrap(await store.get(build.id), "build task")
        let receipt = try crossReviewUnwrap(done.workReceipt, "the finished task has a receipt")
        print("status=\(done.status.rawValue) outcome=\(done.agentOutcome?.rawValue ?? "-") review=\(done.crossReview?.state.rawValue ?? "-")")
        print("line 1: \(WorkReceiptView.outcomeLine(done))")
        print("line 2: \(receipt.filesLine) paths=\(receipt.paths ?? []) preRun=\(receipt.preRun ?? []) reason=\(receipt.reason ?? "-")")
        print("line 3: \(WorkReceipt.stepsLine(done.stepLog?.count ?? 0))")
        for step in done.stepLog ?? [] { print("  step \(step.kind.rawValue) \(step.tool) \(step.detail) +\(step.added ?? 0) -\(step.removed ?? 0) \(step.state?.rawValue ?? "-")") }
        try require(receipt.paths == ["README.md", "calc.py"] && receipt.added > 0, "the receipt names both edited files with their lines")
        let reopened = try TaskStore(directory: dir.appendingPathComponent("store", isDirectory: true))
        try require(await reopened.get(build.id)?.workReceipt == receipt, "the receipt is still there after reopening the store")
        let model = DarvisViewModel()
        model.isConnected = true
        model.tasks = [done]
        _ = try await workReceiptPicture(AnyView(TaskCard(model: model, task: done)), to: pictures.appendingPathComponent("1-task-card.png"))
        _ = try await workReceiptPicture(AnyView(WorkReceiptView(task: done, receipt: receipt, filesOpen: true)),
                                         to: pictures.appendingPathComponent("2-files-open.png"))
        _ = try await workReceiptPicture(AnyView(WorkReceiptView(task: done, receipt: receipt, stepsOpen: true)),
                                         to: pictures.appendingPathComponent("3-steps-open.png"))
        print("WORK_RECEIPT_LIVE_OK \(pictures.path)")
    }

    static func workReceiptRun(_ c: WorkReceiptContext, project: URL, prompt: String, mode: AgentMode? = nil,
                               waitForReceipt: Bool = true) async throws -> TaskRecord {
        var request = TaskRequest(kind: .codex, prompt: prompt, target: "Codex", projectPath: project.path)
        request.codexPrompt = .init(original: prompt, text: prompt)
        request.agentMode = mode?.rawValue
        let task = try await c.host.submitCodex(request)
        return try await inputRecord(c.store, id: task.id) { $0.status.isTerminal && (!waitForReceipt || $0.workReceipt != nil) }
    }

    static var workReceiptCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid,shutil,time
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
thread='';cwd=os.getcwd()
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{}}})
 elif method in ['thread/start','thread/resume']:
  cwd=p.get('cwd',cwd);thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn};rm=False
  def step(n,command,code=0):
   item={'id':'cmd-%d'%n,'type':'commandExecution','command':command}
   emit({'method':'item/started','params':dict(params,item=item)})
   emit({'method':'item/completed','params':dict(params,item=dict(item,status='completed',exitCode=code))})
  for part in text.split('|'):
   if part.startswith('STEPS:'):
    for n in range(1,int(part[6:])+1):step(n,'echo step %d'%n,1 if n==70 else 0)
   if part=='SECRET':step(999,'export TOKEN='+'gh'+'p_'+'Zq9x'*9)
   if part.startswith('WRITE:'):
    name,body=part[6:].split('=',1)
    with open(os.path.join(cwd,name),'w') as f:f.write(body+'\n')
   if part=='RMTREE':rm=True
   if part.startswith('SLEEP:'):time.sleep(float(part[6:]))
  if rm:shutil.rmtree(cwd)
  final='했어요.\nDARVIS-OUTCOME: succeeded'
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }
}

extension SelfTest.WorkReceiptContext {
    var toCross: SelfTest.CrossReviewContext {
        SelfTest.CrossReviewContext(root: root, project: project, logs: root.appendingPathComponent("logs"), codex: root, claude: root,
                                    store: store, host: host)
    }
}
