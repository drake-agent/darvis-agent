import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    @MainActor static func autoContinueCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-auto-continue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fixture.py")
        try Data(claudeFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try autoContinueRulesCheck()
        try await autoContinueStoreCheck(root: root)
        try await autoContinueSightCheck(root: root.appendingPathComponent("sight"))
        try await autoContinueClaudeCheck(root: root, script: script)
        try await autoContinueRestartCheck(root: root, script: script)
        try await autoContinueKilledBeforeSendCheck(root: root, script: script)
        try await autoContinueKilledBeforeSpawnCheck(root: root, script: script)
        try await autoContinueProjectHeldCheck(root: root, script: script)
        try await autoContinueCodexCheck(root: root.appendingPathComponent("codex"))
        print("DARVIS_AUTO_CONTINUE_OK")
    }

    private struct ClaudePlace {
        let project: URL, home: URL, store: URL
        init(_ root: URL, _ name: String) throws {
            project = root.appendingPathComponent(name + "/project"); home = root.appendingPathComponent(name + "/home")
            store = root.appendingPathComponent(name + "/store")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        }
        func host(_ store: TaskStore, script: URL) async -> HostClient {
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [project], claudeExecutable: script,
                                  approvalDirectory: self.store, keepGoing: false)
            await host.setClaudeHome(home)
            return host
        }
        func keepTranscript(_ session: String?) throws {
            let folder = home.appendingPathComponent(".claude/projects/-fixture", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}\n".utf8).write(to: folder.appendingPathComponent("\(try need(session, "session")).jsonl"))
        }
        func lines() throws -> [[String: Any]] {
            let text = (try? String(contentsOf: project.appendingPathComponent("requests.jsonl"), encoding: .utf8)) ?? ""
            return try text.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        }
        func nextEnds(_ name: String) throws { try Data().write(to: project.appendingPathComponent(name)) }
    }

    private static func limitStop(_ place: ClaudePlace, host: HostClient) async throws -> TaskRecord {
        let task = try await host.submit(claudeRequest("rate-limit", project: place.project))
        let record = try await waitClaude(task.id, client: host, attempts: 1500)
        try require(record.status == .failed && record.usageLimitResetAt != nil && record.threadID != nil, "the fixture stopped on its limit")
        try place.keepTranscript(record.threadID)
        return record
    }

    private static func children(of id: UUID, in store: TaskStore) async -> [TaskRecord] { await store.all().filter { $0.parentTaskID == id } }

    private static func autoContinueRulesCheck() throws {
        let reset = Date(timeIntervalSince1970: 1_900_000_000)
        func stop(_ minutes: Double) -> TaskRecord {
            var record = TaskRecord(kind: .claude, title: "t", prompt: "p", target: "Claude Code", status: .failed)
            record.threadID = UUID().uuidString.lowercased()
            record.usageLimitResetAt = reset.addingTimeInterval(minutes * 60)
            return record
        }
        let three = [stop(2), stop(0), stop(1)]
        try require(AutoContinue.due(three, now: reset.addingTimeInterval(60), usage: .empty).isEmpty, "nothing before the reset plus the grace")
        let due = AutoContinue.due(three, now: reset.addingTimeInterval(3600), usage: .empty)
        try require(due.map(\.id) == [three[1].id, three[2].id], "two per pass, oldest reset first")
        let full = PlanUsageSnapshot(readings: [UsageReading(agent: .claude, windows: [
            UsageWindow(id: "seven_day", minutes: 10_080, usedPercent: 99, resetsAt: reset.addingTimeInterval(86_400))], readAt: reset.addingTimeInterval(3500))])
        try require(AutoContinue.due(three, now: reset.addingTimeInterval(3600), usage: full).isEmpty, "a fresh near-full read holds the waits")
        let before = PlanUsageSnapshot(readings: [UsageReading(agent: .claude, windows: [
            UsageWindow(id: "five_hour", minutes: 300, usedPercent: 100, resetsAt: reset)], readAt: reset.addingTimeInterval(-60))])
        try require(AutoContinue.due(three, now: reset.addingTimeInterval(600), usage: before).count == 2, "a full window that has reset holds nothing")
        var cancelled = three[0]; cancelled.autoContinueCancelled = true
        var refused = three[1]; refused.autoContinueFailure = "x"
        try require(!cancelled.waitsToContinue && !refused.waitsToContinue && three[2].waitsToContinue, "a cancel or a refusal ends the wait")
        try require(AutoContinue.requestID(for: three[0].id) == AutoContinue.requestID(for: three[0].id)
                    && AutoContinue.requestID(for: three[0].id) != AutoContinue.requestID(for: three[1].id), "one stable request id per task")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10))!
        var line = stop(0); line.usageLimitResetAt = base.addingTimeInterval(5 * 3600)
        try require(AutoContinue.line(line, now: base, calendar: calendar) == "15:02에 이어 하기", "the card line: \(AutoContinue.line(line, now: base, calendar: calendar))")
        let old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(three[0])) as! [String: Any]
        let trimmed = old.filter { !["autoContinueCancelled", "autoContinueFailure", "usageLimitResetAt"].contains($0.key) }
        let decoded = try JSONDecoder().decode(TaskRecord.self, from: JSONSerialization.data(withJSONObject: trimmed))
        try require(decoded.autoContinueCancelled == nil && decoded.autoContinueFailure == nil && !decoded.waitsToContinue, "a record without the keys decodes")
        var parent = stop(0), same = stop(0), later = stop(300)
        same.parentTaskID = parent.id; same.threadID = parent.threadID
        later.parentTaskID = parent.id; later.threadID = parent.threadID
        try require(!AutoContinue.waits(same, in: [parent, same]) && AutoContinue.waits(later, in: [parent, later]),
                    "only a later reset waits again")
        parent.status = .cancelled
        try require(!parent.waitsToContinue, "a stopped (cancelled) run never waits")
        print("PASS: due time, two per pass, plan read gate, stable request id, old records decode, same reset never loops")
    }

    private static func autoContinueStoreCheck(root: URL) async throws {
        let store = try TaskStore(directory: root.appendingPathComponent("marks"))
        let reset = Date().addingTimeInterval(600)
        let stopped = try await store.submit(.init(kind: .claude, prompt: "p", projectPath: root.path))
        _ = try await store.update(stopped.id, generation: 0, status: .running, threadID: UUID().uuidString.lowercased())
        _ = try await store.cancel(stopped.id)
        let ended = try await store.finishExecution(stopped.id, generation: 0, status: .failed, error: "limit", usageLimitResetAt: reset)
        try require(ended.usageLimitResetAt == nil && !ended.waitsToContinue, "a Stop the limit ended first keeps no reset: \(ended.status)")

        func limitStop() async throws -> TaskRecord {
            let task = try await store.submit(.init(kind: .claude, prompt: "p", projectPath: root.path))
            _ = try await store.update(task.id, generation: 0, status: .running, threadID: UUID().uuidString.lowercased())
            return try await store.finishExecution(task.id, generation: 0, status: .failed, error: "limit", usageLimitResetAt: reset)
        }
        let limitFirst = try await limitStop()
        let late = try await store.cancel(limitFirst.id)
        try require(late.autoContinueCancelled == true && !late.waitsToContinue, "a Stop after the saved limit stop ends the wait")
        let cancelledFirst = try await limitStop()
        _ = try await store.cancelAutoContinue(cancelledFirst.id)
        var request = TaskRequest(requestID: AutoContinue.requestID(for: cancelledFirst.id), kind: .claude, prompt: ContinueRun.note,
                                  projectPath: root.path, parentTaskID: cancelledFirst.id)
        try await expectInputRejection { _ = try await store.submitAutoContinue(request, parent: cancelledFirst.id) }
        let continuedFirst = try await limitStop()
        request = TaskRequest(requestID: AutoContinue.requestID(for: continuedFirst.id), kind: .claude, prompt: ContinueRun.note,
                              projectPath: root.path, parentTaskID: continuedFirst.id)
        let child = try await store.submitAutoContinue(request, parent: continuedFirst.id)
        try await expectInputRejection { _ = try await store.cancelAutoContinue(continuedFirst.id) }
        let again = try await store.submitAutoContinue(request, parent: continuedFirst.id)
        let kids = await store.all().filter { $0.parentTaskID == cancelledFirst.id || $0.parentTaskID == continuedFirst.id }
        try require(again.id == child.id && kids.map(\.id) == [child.id], "cancel first: nothing stored; continue first: the cancel is refused")
        print("PASS: a Stop never auto-continues; a cancel and a continue never both win")
    }

    @MainActor private static func autoContinueClaudeCheck(root: URL, script: URL) async throws {
        let place = try ClaudePlace(root, "claude")
        let store = try TaskStore(directory: place.store)
        let host = await place.host(store, script: script)
        let stopped = try await limitStop(place, host: host)
        let reset = try need(stopped.usageLimitResetAt, "reset")
        try require(AutoContinue.waits(stopped, in: await store.all()), "a limit stop waits to continue")
        try require(await host.autoContinuePass(now: reset.addingTimeInterval(60)).isEmpty, "not before the grace")
        let full = PlanUsageSnapshot(readings: [UsageReading(agent: .claude, windows: [
            UsageWindow(id: "seven_day", minutes: 10_080, usedPercent: 97, resetsAt: reset.addingTimeInterval(86_400))], readAt: reset.addingTimeInterval(100))])
        try require(await host.autoContinuePass(now: reset.addingTimeInterval(180), usage: full).isEmpty, "a near-full read holds it")
        try place.nextEnds("next-limit")
        async let one = host.autoContinuePass(now: reset.addingTimeInterval(180))
        async let two = host.autoContinuePass(now: reset.addingTimeInterval(180))
        let (a, b) = await (one, two)
        try require(a.count + b.count == 1, "two passes at once continue it once: \(a.count) \(b.count)")
        let child = try await waitClaude(try need((a + b).first, "child").id, client: host, attempts: 1500)
        try require(child.parentTaskID == stopped.id && child.threadID == stopped.threadID && child.usageLimitResetAt != nil && child.status == .failed,
                    "the continue ran on the same session and stopped on the limit again: \(child.status) \(child.error ?? "")")
        var sent = try place.lines()
        let args = sent.last?["args"] as? [String] ?? []
        try require(sent.count == 2 && sent.last?["prompt"] as? String == ContinueRun.note
                    && args.firstIndex(of: "--resume").map { args[$0 + 1] == stopped.threadID } == true,
                    "one more Claude process, `--resume <same session>`, the note as its prompt")
        let all = await store.all()
        try require(!AutoContinue.waits(stopped, in: all) && AutoContinue.waits(child, in: all), "the first stop is done; the second waits again")
        let again = try need(child.usageLimitResetAt, "second reset")
        try require(await host.autoContinuePass(now: again.addingTimeInterval(60)).isEmpty, "nothing before the second reset")
        let grand = await host.autoContinuePass(now: again.addingTimeInterval(AutoContinue.grace + 1))
        let done = try await waitClaude(try need(grand.first, "grandchild").id, client: host, attempts: 1500)
        try require(grand.count == 1 && done.parentTaskID == child.id && done.threadID == stopped.threadID && done.status == .completed,
                    "the second stop continues once on the same session and completes: \(done.status)")
        let late = await host.autoContinuePass(now: again.addingTimeInterval(86_400))
        let firstKids = await children(of: stopped.id, in: store), secondKids = await children(of: child.id, in: store)
        try require(late.isEmpty && firstKids.count == 1 && secondKids.count == 1, "one continue per limit stop, never again")
        print("PASS: limit stop → waits → continues once on the same session; a second limit stop waits again")

        let failing = try await limitStop(place, host: host)
        try place.nextEnds("next-fail")
        let failed = await host.autoContinuePass(now: try need(failing.usageLimitResetAt, "reset").addingTimeInterval(300))
        let ended = try await waitClaude(try need(failed.first, "continue").id, client: host, attempts: 1500)
        let afterFail = await store.all()
        try require(ended.status == .failed && ended.usageLimitResetAt == nil && !AutoContinue.waits(ended, in: afterFail),
                    "a non-limit failure does not wait: \(ended.error ?? "")")
        sent = try place.lines()
        let noLoop = await host.autoContinuePass(now: Date.distantFuture)
        try require(noLoop.isEmpty && (try place.lines()).count == sent.count, "nothing runs again after a non-limit failure")
        print("PASS: a non-limit failure after a continue does not loop")

        let gone = try await host.submit(claudeRequest("rate-limit", project: place.project))
        let goneStop = try await waitClaude(gone.id, client: host, attempts: 1500)
        let goneDue = try need(goneStop.usageLimitResetAt, "reset").addingTimeInterval(AutoContinue.grace + 60)
        try require(await host.autoContinuePass(now: goneDue).isEmpty, "a refusal starts nothing")
        let retried = await host.autoContinuePass(now: goneDue.addingTimeInterval(60))
        let refused = await store.get(gone.id), goneKids = await children(of: goneStop.id, in: store)
        try require(retried.isEmpty && refused?.autoContinueFailure?.contains("Claude 세션 기록 없음") == true && refused?.waitsToContinue == false
                    && goneKids.isEmpty, "the refusal is kept: \(refused?.autoContinueFailure ?? "nil")")
        try require(refused?.canContinue == true, "이어 하기 by hand stays")
        print("PASS: a refused continue is kept and not tried again")

        let cancelled = try await limitStop(place, host: host)
        let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
        let phone = RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await HostRPC.handle(bytes, client: host) })
        let model = DarvisViewModel()
        model.configure(client: phone, label: "test")
        for _ in 0..<300 where !(model.supportsAutoContinue && model.tasks.contains { $0.id == cancelled.id }) {
            try await Task.sleep(for: .milliseconds(10)); model.refresh()
        }
        let shown = try need(model.tasks.first { $0.id == cancelled.id }, "phone card")
        try require(model.waitsToContinue(shown) && !model.offersContinue(shown) && shown.usageLimitResetAt == cancelled.usageLimitResetAt,
                    "the phone card waits (no 이어 하기 button while it waits)")
        model.cancelAutoContinue(task: shown)
        for _ in 0..<300 where model.cancellingAutoContinueID != nil || model.waitsToContinue(model.tasks.first { $0.id == cancelled.id } ?? shown) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let after = try need(model.tasks.first { $0.id == cancelled.id }, "phone card after")
        try require(model.errorMessage == nil && !model.waitsToContinue(after) && model.autoContinueEnded(after) && model.offersContinue(after),
                    "after the cancel the phone shows the quiet line and 이어 하기 by hand: \(model.errorMessage ?? "")")
        let reopened = try TaskStore(directory: place.store)
        try require(await reopened.get(cancelled.id)?.autoContinueCancelled == true, "the cancel is stored")
        let restarted = await place.host(reopened, script: script)
        let held = await restarted.autoContinuePass(now: Date.distantFuture), cancelledKids = await children(of: cancelled.id, in: reopened)
        try require(held.isEmpty && cancelledKids.isEmpty, "a cancelled wait never continues, after a reload too")
        print("PASS: the phone cancels the wait; the cancel holds across a store reload")
    }

    private static func autoContinueProjectHeldCheck(root: URL, script: URL) async throws {
        let a = try ClaudePlace(root, "held-a"), b = try ClaudePlace(root, "held-b")
        let store = try TaskStore(directory: a.store)
        func host(_ projects: [URL]) async -> HostClient {
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: projects, claudeExecutable: script,
                                  approvalDirectory: a.store, keepGoing: false)
            await host.setClaudeHome(a.home)
            return host
        }
        let both = await host([a.project, b.project])
        let held = [try await limitStop(a, host: both), try await limitStop(a, host: both)]
        let allowed = try await limitStop(b, host: both)
        try a.keepTranscript(allowed.threadID)
        let onlyB = await host([b.project])
        let latest = try need((held + [allowed]).compactMap(\.usageLimitResetAt).max(), "resets")
        let pass = await onlyB.autoContinuePass(now: latest.addingTimeInterval(3600))
        try require(pass.count == 1 && pass.first?.parentTaskID == allowed.id, "the allowed project's stop continues: \(pass.count)")
        let done = try await waitClaude(pass[0].id, client: onlyB, attempts: 1500)
        try require(done.status == .completed, "its continue completes: \(done.status)")
        for stop in held { try require(await store.get(stop.id)?.waitsToContinue == true, "a held stop still waits") }
        print("PASS: stops held by the project gate do not keep an allowed one waiting")
    }

    private static func autoContinueRestartCheck(root: URL, script: URL) async throws {
        let place = try ClaudePlace(root, "restart")
        let first = try TaskStore(directory: place.store)
        let before = await place.host(first, script: script)
        var stops: [TaskRecord] = []
        for _ in 0..<3 { stops.append(try await limitStop(place, host: before)) }
        let latest = try need(stops.compactMap(\.usageLimitResetAt).max(), "resets")
        let store = try TaskStore(directory: place.store)
        let host = await place.host(store, script: script)
        let later = latest.addingTimeInterval(3 * 3600)
        let launch = await host.autoContinuePass(now: later)
        try require(launch.count == 2, "the launch pass continues two: \(launch.count)")
        let wake = await host.autoContinuePass(now: later.addingTimeInterval(30))
        try require(wake.count == 1, "the next pass continues the third: \(wake.count)")
        for record in launch + wake {
            let done = try await waitClaude(record.id, client: host, attempts: 1500)
            try require(done.status == .completed && stops.contains { $0.id == done.parentTaskID && $0.threadID == done.threadID },
                        "each continue ran on its own session: \(done.status)")
        }
        try require(await host.autoContinuePass(now: later.addingTimeInterval(60)).isEmpty, "nothing is left")
        for stop in stops { try require((await children(of: stop.id, in: store)).count == 1, "one continue per stop") }
        try require((try place.lines()).count == 6, "three stops, three continues: \((try place.lines()).count)")
        print("PASS: a restart past the reset continues once each; three overdue waits go two, then one")
    }

    private static func autoContinueKilledBeforeSendCheck(root: URL, script: URL) async throws {
        let place = try ClaudePlace(root, "killed")
        let first = try TaskStore(directory: place.store)
        let before = await place.host(first, script: script)
        let stop = try await limitStop(place, host: before), byHand = try await limitStop(place, host: before)
        func request(_ id: UUID, for parent: TaskRecord) -> TaskRequest {
            TaskRequest(requestID: id, kind: parent.kind, prompt: ContinueRun.prompt(question: nil, answer: nil), target: parent.target,
                        projectPath: parent.projectPath, parentTaskID: parent.id)
        }
        let stored = try await first.submitAutoContinue(request(AutoContinue.requestID(for: stop.id), for: stop), parent: stop.id)
        let hand = try await first.submit(request(UUID(), for: byHand), continuingFall: true)
        try require(stored.status == .queued && hand.status == .queued, "both stored, unsent")
        _ = try TaskStore(directory: place.store)
        let store = try TaskStore(directory: place.store)
        try require(await store.get(hand.id)?.status == .cancelled, "a by-hand continue never sent still ends stopped")
        let host = await place.host(store, script: script)
        let due = try need(AutoContinue.dueAt(stop), "the stop's due time").addingTimeInterval(AutoContinue.overdueAfter + 30)
        let pass = await host.autoContinuePass(now: due)
        try require(pass.count == 1 && pass.first?.parentTaskID == stop.id && pass.first?.requestID == AutoContinue.requestID(for: stop.id),
                    "the stored automatic continue is sent after the restart: \(pass.count)")
        let done = try await waitClaude(pass[0].id, client: host, attempts: 1500)
        try require(done.status == .completed && done.threadID == stop.threadID, "on the same session: \(done.status)")
        try require(await host.autoContinuePass(now: due.addingTimeInterval(30)).isEmpty, "never twice")
        try require((await children(of: stop.id, in: store)).count == 1, "one continue")
        try require((try place.lines()).count == 3, "two stops, one continue sent: \((try place.lines()).count)")
        print("PASS: an automatic continue stored before a kill is sent once after the restart; a by-hand one stays stopped")
    }

    private static func autoContinueKilledBeforeSpawnCheck(root: URL, script: URL) async throws {
        let place = try ClaudePlace(root, "unspawned")
        let first = try TaskStore(directory: place.store)
        let stop = try await limitStop(place, host: await place.host(first, script: script))
        let provider = ProviderRun(executablePath: script.path)
        func running(_ record: TaskRecord, thread: String?, spawned: Bool = false) async throws -> TaskRecord {
            _ = try await first.update(record.id, generation: record.generation, status: .running, provider: provider,
                                       launchPending: PendingLaunch(thread: thread))
            if spawned { try await first.clearLaunchPending(record.id, generation: record.generation) }
            return try need(await first.get(record.id), "stored")
        }
        var continueRequest = TaskRequest(requestID: AutoContinue.requestID(for: stop.id), kind: .claude, prompt: ContinueRun.prompt(question: nil, answer: nil),
                                          target: stop.target, projectPath: stop.projectPath, parentTaskID: stop.id)
        continueRequest.codexPrompt = .init(original: continueRequest.prompt, text: continueRequest.prompt)
        let resumed = try await running(try await first.submitAutoContinue(continueRequest, parent: stop.id), thread: stop.threadID)
        let fresh = try await running(try await first.submit(claudeRequest("never spawned", project: place.project)), thread: nil)
        let started = try await running(try await first.submit(claudeRequest("already spawned", project: place.project)), thread: nil, spawned: true)
        try require(resumed.launchPending != nil && fresh.launchPending != nil && started.launchPending == nil && started.status == .running, "marks as stored")
        let sentBefore = try place.lines().count
        let store = try TaskStore(directory: place.store)
        for id in [resumed.id, fresh.id] {
            let record = try need(await store.get(id), "kept")
            try require(record.status == .queued && record.provider == nil, "a run never spawned goes back to queued: \(record.status)")
        }
        let left = try need(await store.get(started.id), "kept")
        try require(left.status == .unknown && left.progress.hasPrefix(ProviderRun.restartBeforeAccept), "a spawned run stays unknown: \(left.status)")
        let host = await place.host(store, script: script)
        await host.resumeReceived()
        let done = try await waitClaude(resumed.id, client: host, attempts: 1500), alone = try await waitClaude(fresh.id, client: host, attempts: 1500)
        try require(done.status == .completed && done.threadID == stop.threadID && done.launchPending == nil, "the continue on the same session: \(done.status)")
        try require(alone.status == .completed && alone.launchPending == nil, "the new run: \(alone.status)")
        let sent = try place.lines().dropFirst(sentBefore)
        try require(sent.count == 2, "each sent once: \(sent.count)")
        try require(sent.contains { ($0["args"] as? [String])?.contains("--resume") == true && $0["prompt"] as? String == continueRequest.prompt },
                    "the continue resumed its session")
        try require(!sent.contains { $0["prompt"] as? String == "already spawned" }, "nothing of the spawned run is sent again")
        await host.resumeReceived()
        let due = try need(AutoContinue.dueAt(stop), "the stop's due time").addingTimeInterval(30)
        try require(await host.autoContinuePass(now: due).isEmpty, "the pass sends no second continue")
        try require((await children(of: stop.id, in: store)).count == 1, "one continue")
        try await Task.sleep(for: .milliseconds(200))
        try require(try place.lines().count == sentBefore + 2, "never twice")
        print("PASS: a run killed before its process was spawned is sent once after the restart; a spawned one stays unknown")
    }

    private static func autoContinueCodexCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("codex-recovery-fixture")
        try Data(recoveryFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let place = root.appendingPathComponent("interrupted+limit")
        let reset = Date().addingTimeInterval(1800)
        let (store, id) = try await fallenCodex(place, limitReset: reset)
        let stopped = try need(await store.get(id), "record")
        let listed = await store.all()
        try require(stopped.status == .unknown && AutoContinue.waits(stopped, in: listed), "a Codex limit stop waits")
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [place], approvalDirectory: place, keepGoing: false)
        let early = await host.autoContinuePass(now: reset)
        try require(early.isEmpty && (try turnStarts(place)).isEmpty, "nothing before the reset")
        let started = await host.autoContinuePass(now: reset.addingTimeInterval(AutoContinue.grace))
        let child = try await inputRecord(store, id: try need(started.first, "continue").id) { $0.status.isTerminal }
        try require(child.status == .completed && child.threadID == recoveryThread && child.parentTaskID == id,
                    "the continue ran on the same thread: \(child.status) \(child.error ?? "")")
        try require(await store.get(id)?.recoveryCheckedAt != nil, "the saved record was checked first")
        let again = await host.autoContinuePass(now: Date.distantFuture)
        try require(again.isEmpty && (try turnStarts(place)) == [ContinueRun.note],
                    "one turn, the note, never again")
        print("PASS: Codex limit stop → check, then one turn on the same thread")
    }
}
