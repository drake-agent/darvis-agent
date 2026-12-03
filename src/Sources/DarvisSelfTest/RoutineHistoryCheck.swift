import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func routineHistoryCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-routine-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await routineGraceCases(root: root)
        try await routineSkipReasonCases(root: root)
        try await routineHistoryStoreCases(root: root)
        print("ROUTINE HISTORY OK")
    }

    final class ControlHost: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [UUID: TaskRecord] = [:]
        var submitError: String?
        var ids: [UUID] { lock.withLock { Array(records.keys) } }
        func set(_ id: UUID, _ change: (inout TaskRecord) -> Void) { lock.withLock { if var r = records[id] { change(&r); records[id] = r } } }
        var host: RoutineHost {
            RoutineHost(submit: { [self] request, _ in
                if let message = lock.withLock({ submitError }) { throw DarvisError.unsupported(message) }
                let record = TaskRecord(kind: request.kind, title: "routine", prompt: request.prompt, target: request.target,
                                        projectPath: request.projectPath, status: .running)
                lock.withLock { records[record.id] = record }
                return record
            }, cancel: { [self] id in set(id) { $0.status = .cancelled } },
               record: { [self] id in lock.withLock { records[id] } },
               changes: { AsyncStream { _ in } }, allowedProjects: { [] })
        }
    }

    static func routineGraceCases(root: URL) async throws {
        do {
            let clock = RoutineClock(at("2026-11-05T08:00:00+09:00"), zone: seoul)
            let r = await rig(root, "h1", clock: clock)
            let daily = try await r.scheduler.create(title: "아침", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "점검"), delivery: .notch)
            try require(daily.graceMinutes == nil && daily.grace == 12 * 3600, "H1 the default grace is 12 h")
            clock.set(at("2026-11-05T20:00:00+09:00"))
            await r.scheduler.wake()
            try await idle(r)
            let rows = await runs(r, daily.id)
            try require(r.calls.count("run") == 1 && rows.count == 1 && rows[0].outcome == .ok
                        && rows[0].scheduledFor == at("2026-11-05T09:00:00+09:00") && rows[0].endedAt != nil,
                        "H1 within grace: one ok run for the 09:00 slot (\(rows.map(\.outcome)))")
            try require(rows[0].detail.contains("늦게 실행"), "H1 the late run says so: \(rows[0].detail)")
            print("PASS H1 grace inside runs once on wake")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T08:00:00+09:00"), zone: seoul)
            let r = await rig(root, "h2", clock: clock)
            let daily = try await r.scheduler.create(title: "아침", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "점검"), delivery: .notch)
            clock.set(at("2026-11-05T22:00:00+09:00"))
            await r.scheduler.wake()
            let rows = await runs(r, daily.id)
            try require(r.calls.all.isEmpty && rows.count == 1 && rows[0].outcome == .missed && rows[0].missedCount == 1,
                        "H2 outside grace: no run, one missed row")
            try require(r.delivered.all == ["아침|놓친 루틴: 아침 (1번)"], "H2 one missed notice: \(r.delivered.all)")
            try require(await current(r, daily.id)?.nextFire == at("2026-11-06T09:00:00+09:00"), "H2 nextFire moves on")
            print("PASS H2 grace outside is stored missed")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T08:00:00+09:00"), zone: seoul)
            let r = await rig(root, "h3", clock: clock)
            let daily = try await r.scheduler.create(title: "짧게", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), delivery: .notch)
            let set = try await r.scheduler.setGrace(daily.id, minutes: 60)
            try require(set.graceMinutes == 60 && set.grace == 3600, "H3 setGrace stores minutes")
            for bad in [0, 2_881, -5] {
                do { _ = try await r.scheduler.setGrace(daily.id, minutes: bad); throw CheckError.failed("H3 grace \(bad) allowed") }
                catch is CheckError { throw CheckError.failed("H3 grace \(bad) allowed") } catch {}
            }
            clock.set(at("2026-11-05T11:00:00+09:00"))
            await r.scheduler.tick()
            let rows = await runs(r, daily.id)
            try require(r.calls.all.isEmpty && rows.map(\.outcome) == [.missed], "H3 2 h late with a 1 h grace is missed")
            try require(try await r.scheduler.setGrace(daily.id, minutes: nil).graceMinutes == nil, "H3 nil goes back to the default")
            print("PASS H3 per-routine grace")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
            let r = await rig(root, "h4", clock: clock)
            let hourly = try await r.scheduler.create(title: "매시", schedule: .every(minutes: 60), action: .remind(text: "h"), delivery: .notch)
            clock.set(at("2026-11-05T15:30:00Z"))
            await r.scheduler.wake()
            await r.scheduler.tick()
            await r.scheduler.wake()
            try await idle(r)
            await r.scheduler.tick()
            var rows = await runs(r, hourly.id)
            let missed = rows.filter { $0.outcome == .missed }, ran = rows.filter { $0.outcome == .ok }
            try require(r.calls.count("run") == 1 && ran.count == 1 && ran[0].scheduledFor == at("2026-11-05T15:00:00Z"),
                        "H4 one run, for the latest slot (\(rows.map(\.outcome)))")
            try require(missed.count == 1 && missed[0].missedCount == 4 && missed[0].scheduledFor == at("2026-11-05T11:00:00Z"),
                        "H4 the 4 earlier slots are one missed row")
            try require(r.delivered.count("매시|") == 1, "H4 only the run is delivered")
            let ordered = RoutineRun.history(rows, routineID: hourly.id, limit: 10)
            try require(ordered.first?.outcome == .ok && ordered.last?.outcome == .missed,
                        "H4 the run comes before the missed row written with it (\(ordered.map(\.outcome)))")
            let reopened = await rig(root, "h4", clock: clock)
            await reopened.scheduler.launch()
            await reopened.scheduler.tick()
            try await idle(reopened)
            rows = await runs(reopened, hourly.id)
            try require(reopened.calls.all.isEmpty && rows.count == 2, "H4 a restart never runs the same slot again")
            print("PASS H4 latest slot runs once; no double run after wake or restart")
        }
        do {
            var every = Routine(title: "긴 공백", schedule: .every(minutes: 15), action: .remind(text: "x"), createdAt: at("2026-11-05T10:00:00Z"))
            let first = try need(every.next(after: at("2026-11-05T10:00:00Z"), in: seoul))
            every.nextFire = first
            let now = first.addingTimeInterval(100_000 * 900 + 1)
            let slots = every.dueSlots(from: first, to: now, in: seoul)
            try require(now.timeIntervalSince(slots.latest) == 1 && slots.count == 100_001,
                        "H4b the latest slot is 1 s old (\(now.timeIntervalSince(slots.latest)) s, \(slots.count) slots)")
            let small = every.dueSlots(from: first, to: first.addingTimeInterval(3 * 900 + 30), in: seoul)
            try require(small.count == 4 && small.latest == first.addingTimeInterval(3 * 900), "H4b a short gap counts each slot")
            print("PASS H4b exact latest slot after a very long gap")
        }
    }

    static func routineSkipReasonCases(root: URL) async throws {
        let start = at("2026-11-05T10:00:00Z")
        do {
            let clock = RoutineClock(start, zone: seoul)
            let gates = RoutineGates()
            let r = await rig(root, "h5", clock: clock, gates: gates)
            let every = try await r.scheduler.create(title: "바쁨", schedule: .every(minutes: 15), action: .remind(text: "x"), delivery: .notch)
            clock.advance(15 * 60); await r.scheduler.tick()
            try await until("H5 first run") { r.calls.count("run") == 1 }
            clock.advance(15 * 60); await r.scheduler.tick()
            gates.release()
            try await idle(r)
            let rows = await runs(r, every.id)
            try require(rows.map(\.outcome) == [.ok, .skippedOverlap] && rows[1].endedAt != nil, "H5 busy is recorded: \(rows.map(\.outcome))")

            let usageNow = start
            let atLimit = PlanUsageSnapshot(readings: [UsageReading(agent: .codex, windows: [UsageWindow(id: "w", minutes: 10_080, usedPercent: 97,
                                                                    resetsAt: usageNow.addingTimeInterval(3600))], readAt: usageNow)])
            let control = ControlHost()
            let executor = RoutineExecutor(host: control.host, pollInterval: .milliseconds(20), usage: { atLimit }, now: { usageNow })
            let l = await rig(root, "h5-limit", clock: RoutineClock(start, zone: seoul), host: control.host,
                              run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let agent = try await l.scheduler.create(title: "한도", schedule: .every(minutes: 15), action: .remind(text: "x"), delivery: .notch)
            try await l.store.apply { state in
                if let i = state.routines.firstIndex(where: { $0.id == agent.id }) { state.routines[i].action = .agent(prompt: "p", projectPath: "/tmp") }
            }
            l.clock.advance(15 * 60); await l.scheduler.tick()
            try await idle(l)
            let limitRows = await runs(l, agent.id)
            try require(limitRows.map(\.outcome) == [.skippedLimit] && limitRows[0].detail.contains("한도") && control.ids.isEmpty,
                        "H5 the usage-limit skip is recorded and nothing is submitted: \(limitRows.map(\.detail))")
            print("PASS H5 busy and usage-limit skips are rows")
        }
        do {
            let control = ControlHost()
            control.submitError = "Codex: Not logged in. Run codex login"
            let executor = RoutineExecutor(host: control.host, pollInterval: .milliseconds(20))
            let clock = RoutineClock(start, zone: seoul)
            let r = await rig(root, "h6", clock: clock, host: control.host, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let ask = try await r.scheduler.create(title: "로그인", schedule: .every(minutes: 15), action: .ask(prompt: "p"), delivery: .notch)
            clock.advance(15 * 60); await r.scheduler.tick()
            try await idle(r)
            var rows = await runs(r, ask.id)
            try require(rows.map(\.outcome) == [.skippedLogin] && rows[0].detail.contains("로그인 필요") && rows[0].outcome.isProblem,
                        "H6 a signed-out submit is a login skip: \(rows.map(\.detail))")
            control.submitError = nil
            clock.advance(15 * 60); await r.scheduler.tick()
            try await until("H6 task submitted") { control.ids.count == 1 }
            control.set(control.ids[0]) { $0.status = .failed; $0.error = "401 Unauthorized" }
            try await idle(r)
            rows = await runs(r, ask.id)
            try require(rows.map(\.outcome) == [.skippedLogin, .skippedLogin] && rows[1].taskID == control.ids[0],
                        "H6 a task that failed for a missing login is a login skip with its task id: \(rows.map(\.outcome))")
            clock.advance(15 * 60); await r.scheduler.tick()
            try await until("H6 second task submitted") { control.ids.count == 2 }
            let second = try need(control.ids.first { $0 != rows[1].taskID })
            control.set(second) { $0.status = .unknown; $0.error = "Codex: Not logged in. Run codex login" }
            try await idle(r)
            clock.advance(15 * 60); await r.scheduler.tick()
            try await until("H6 third task submitted") { control.ids.count == 3 }
            let third = try need(control.ids.first { $0 != rows[1].taskID && $0 != second })
            control.set(third) { $0.status = .unknown; $0.error = ProviderRun.unconfirmedStart + "\nunauthorized" }
            try await idle(r)
            rows = await runs(r, ask.id)
            try require(rows.map(\.outcome) == [.skippedLogin, .skippedLogin, .skippedLogin, .failed],
                        "H6 an unknown end for a login is a login skip; an unconfirmed start is not: \(rows.map(\.outcome))")
            try require(RoutineLogin.reason("PR #401 merge failed") == nil && RoutineLogin.reason("로그인이 필요해요") != nil,
                        "H6 only login phrases count")
            print("PASS H6 login-needed skips are rows")
        }
        do {
            let control = ControlHost()
            let executor = RoutineExecutor(host: control.host, pollInterval: .milliseconds(20))
            let clock = RoutineClock(start, zone: seoul)
            let r = await rig(root, "h7", clock: clock, host: control.host, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let ask = try await r.scheduler.create(title: "질문", schedule: .every(minutes: 15), action: .ask(prompt: "p"), delivery: .notch)
            clock.advance(15 * 60); await r.scheduler.tick()
            try await until("H7 task recorded") { (await runs(r, ask.id)).first?.taskID != nil }
            let taskID = control.ids[0]
            control.set(taskID) { $0.status = .awaitingInput }
            await r.scheduler.tick()
            var row = try need(await runs(r, ask.id).first)
            try require(row.outcome == .waiting && row.endedAt == nil && row.outcome.title == "답 기다리는 중", "H7 a waiting task marks the row")
            control.set(taskID) { $0.status = .running }
            await r.scheduler.tick()
            row = try need(await runs(r, ask.id).first)
            try require(row.outcome == .failed && row.detail == RoutineRun.unfinishedDetail, "H7 an answered question clears the mark")
            control.set(taskID) { $0.status = .awaitingApproval }
            await r.scheduler.tick()
            try require(await runs(r, ask.id).first?.outcome == .waiting, "H7 an approval wait counts too")
            control.set(taskID) { $0.status = .completed; $0.result = "끝" }
            try await idle(r)
            await r.scheduler.tick()
            row = try need(await runs(r, ask.id).first)
            try require(row.outcome == .ok && row.endedAt != nil, "H7 the final outcome replaces the mark and a later tick keeps it")
            let cut = RoutineStore(directory: root.appendingPathComponent("h7-cut", isDirectory: true))
            let routine = Routine(title: "끊김", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), createdAt: start)
            try await cut.apply { state in
                state.routines = [routine]
                state.runs = [RoutineRun(routineID: routine.id, routineTitle: routine.title, scheduledFor: start, startedAt: start,
                                         outcome: .waiting, detail: RoutineRun.unfinishedDetail)]
            }
            let reopened = RoutineScheduler(store: RoutineStore(directory: root.appendingPathComponent("h7-cut", isDirectory: true)), now: { start },
                                            run: { _, _ in RoutineRunResult(outcome: .ok, text: "") }, deliver: { _, _ in })
            await reopened.launch()
            let closed = try need(await reopened.snapshot().runs.first)
            try require(closed.outcome == .failed && closed.endedAt != nil, "H7 a waiting row cut off by a quit is closed failed")
            print("PASS H7 waiting on a question is a row state")
        }
    }

    static func routineHistoryStoreCases(root: URL) async throws {
        let start = at("2026-11-05T10:00:00Z")
        do {
            let store = RoutineStore(directory: root.appendingPathComponent("h8", isDirectory: true))
            let a = UUID(), b = UUID()
            try await store.apply { state in
                for i in 0..<60 {
                    let when = start.addingTimeInterval(Double(i) * 60)
                    state.runs.append(RoutineRun(routineID: a, routineTitle: "a", scheduledFor: when, startedAt: when, endedAt: when, outcome: .ok, detail: "\(i)"))
                }
                for i in 0..<5 {
                    let when = start.addingTimeInterval(Double(i) * 60)
                    state.runs.append(RoutineRun(routineID: b, routineTitle: "b", scheduledFor: when, startedAt: when, endedAt: when, outcome: .ok, detail: "\(i)"))
                }
            }
            let rows = await store.state().runs
            let kept = rows.filter { $0.routineID == a }
            try require(RoutineStore.maxRunsPerRoutine == 50 && kept.count == 50 && Set(kept.map(\.detail)) == Set((10..<60).map(String.init))
                        && rows.filter { $0.routineID == b }.count == 5, "H8 50 newest rows per routine are kept")
            print("PASS H8 history cap")
        }
        do {
            let directory = root.appendingPathComponent("h9", isDirectory: true)
            let store = RoutineStore(directory: directory)
            let id = UUID(), task = UUID()
            let all: [RoutineOutcome] = [.ok, .needsYou, .failed, .missed, .skippedOverlap, .cancelled, .skippedLimit, .skippedLogin, .waiting]
            try await store.apply { state in
                for (i, outcome) in all.enumerated() {
                    let when = start.addingTimeInterval(Double(i))
                    state.runs.append(RoutineRun(routineID: id, routineTitle: "r", scheduledFor: when, startedAt: when, endedAt: when,
                                                 outcome: outcome, taskID: i == 0 ? task : nil, detail: outcome.title))
                }
            }
            let reread = await RoutineStore(directory: directory).state().runs.sorted { $0.startedAt < $1.startedAt }
            try require(reread.map(\.outcome) == all && reread[0].taskID == task, "H9 every outcome and the task id survive a restart")
            let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("routines.json"))) as? [String: Any]
            let stored = (raw?["runs"] as? [[String: Any]] ?? []).map { ($0["outcome"] as? String ?? "", $0["status"] as? String) }
            let older: Set<String> = ["ok", "needsYou", "failed", "missed", "skippedOverlap", "cancelled"]
            try require(stored.count == all.count && stored.allSatisfy { older.contains($0.0) }
                        && stored.contains { $0.0 == "skippedOverlap" && $0.1 == "skippedLogin" }
                        && stored.contains { $0.0 == "failed" && $0.1 == "waiting" },
                        "H9 on disk every outcome is one an older build decodes: \(stored)")
            var routine = Routine(title: "g", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), createdAt: start, graceMinutes: 90)
            let data = try JSONEncoder.routines.encode(routine)
            try require(try JSONDecoder.routines.decode(Routine.self, from: data).graceMinutes == 90, "H9 grace round-trips")
            routine.graceMinutes = nil
            let legacy = try JSONEncoder.routines.encode(routine)
            try require(!(String(data: legacy, encoding: .utf8) ?? "").contains("graceMinutes")
                        && (try JSONDecoder.routines.decode(Routine.self, from: legacy)).grace == 12 * 3600, "H9 no grace key reads as 12 h")
            print("PASS H9 restart persistence")
        }
    }
}
