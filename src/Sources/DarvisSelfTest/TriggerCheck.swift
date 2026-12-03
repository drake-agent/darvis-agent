import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func triggersCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-triggers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await triggerFolderCases(root: root)
        try await triggerSelfAndBurstCases(root: root)
        try await triggerLimitAndPauseCases(root: root)
        try await triggerCalendarCase(root: root)
        try await triggerCICase(root: root)
        try await triggerCardCase(root: root)
        try await triggerRefusedCase(root: root)
        try await triggerOverlapCase(root: root)
        try triggerRunGuardCase()
        try await triggerStoredStateCase(root: root)
        print("TRIGGERS OK")
    }

    final class TriggerWorld: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [String: MacFolderEntry] = [:]
        private var folders: Set<String> = []
        private var events: [String: [MacCalendarItem]] = [:]
        private var saved: Set<String> = []
        private var prs: [String: MacPRRead] = [:]
        private var board: [MacCardRow]? = []
        private(set) var prReads = 0
        private(set) var boardReads = 0

        func folder(_ path: String) { lock.withLock { _ = folders.insert(path) } }
        func put(_ path: String, size: Int64, modified: Date) { lock.withLock { files[path] = MacFolderEntry(path: path, size: size, modified: modified) } }
        func event(_ calendar: String, _ item: MacCalendarItem) {
            lock.withLock { events[calendar, default: []].removeAll { $0.id == item.id && $0.start == item.start }; events[calendar, default: []].append(item) }
        }
        func markSaved(_ id: String) { lock.withLock { _ = saved.insert(id) } }
        func pr(_ key: String, _ read: MacPRRead) { lock.withLock { prs[key] = read } }
        func setBoard(_ rows: [MacCardRow]?) { lock.withLock { board = rows } }
        var reads: (pr: Int, board: Int) { lock.withLock { (prReads, boardReads) } }

        var sources: TriggerSources {
            TriggerSources(
                folder: { [self] path in
                    lock.withLock {
                        guard folders.contains(path) else { return nil }
                        return files.values.filter { URL(fileURLWithPath: $0.path).deletingLastPathComponent().path == path }
                    }
                },
                entry: { [self] path in lock.withLock { files[path] } },
                calendarAccess: { true },
                calendars: { [MacCalendarInfo(id: "cal-work", title: "업무")] },
                calendarEvents: { [self] id, from, to in lock.withLock { (events[id] ?? []).filter { $0.start >= from && $0.start <= to } } },
                darvisSavedEvent: { [self] id in lock.withLock { saved.contains(id) } },
                readPR: { [self] repo, number in lock.withLock { prReads += 1; return prs["\(repo)#\(number)"] ?? .failed } },
                readBoard: { [self] in lock.withLock { boardReads += 1; return board } })
        }
    }

    final class TriggerRuns: @unchecked Sendable {
        private let lock = NSLock()
        private var inputs: [String] = []
        private var running = 0
        private(set) var most = 0
        func begin(_ input: String) { lock.withLock { inputs.append(input); running += 1; most = max(most, running) } }
        func end() { lock.withLock { running -= 1 } }
        var all: [String] { lock.withLock { inputs } }
        var count: Int { lock.withLock { inputs.count } }
        var maxConcurrent: Int { lock.withLock { most } }
    }

    struct TriggerRig {
        let scheduler: RoutineScheduler
        let triggers: EventTriggers
        let clock: RoutineClock
        let world: TriggerWorld
        let runs: TriggerRuns
        let directory: URL
    }

    static let triggerHome = "/Users/alex"

    static func triggerRig(_ root: URL, _ name: String, clock: RoutineClock, world: TriggerWorld = TriggerWorld(),
                           runs: TriggerRuns = TriggerRuns(), gates: RoutineGates? = nil) -> TriggerRig {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let store = RoutineStore(directory: directory)
        let scheduler = RoutineScheduler(store: store, now: { clock.now }, timeZone: { clock.timeZone }, allowTestIntervals: true,
                                         run: { routine, _ in
                                             let input: String
                                             switch routine.action {
                                             case .remind(let text): input = text
                                             case .ask(let prompt), .agent(let prompt, _): input = prompt
                                             }
                                             runs.begin(input)
                                             await gates?.wait()
                                             runs.end()
                                             return RoutineRunResult(outcome: .ok, text: "끝")
                                         },
                                         deliver: { _, _ in })
        let triggers = EventTriggers(scheduler: scheduler, sources: world.sources, now: { clock.now }, home: triggerHome,
                                     elapsed: { clock.elapsed })
        return TriggerRig(scheduler: scheduler, triggers: triggers, clock: clock, world: world, runs: runs, directory: directory)
    }

    static func makeRoutine(_ rig: TriggerRig, _ title: String) async throws -> Routine {
        try await rig.scheduler.create(title: title, schedule: .once(rig.clock.now.addingTimeInterval(30 * 86_400)),
                                       action: .remind(text: "할 일: \(title)"), delivery: .notch)
    }

    static func settle(_ rig: TriggerRig) async throws {
        await rig.triggers.pump()
        try await until("trigger runs ended") {
            let snapshot = await rig.scheduler.snapshot()
            return snapshot.inFlight.isEmpty && snapshot.runs.allSatisfy { $0.endedAt != nil }
        }
    }

    static func lastCode(_ rig: TriggerRig, _ id: UUID) async -> String? {
        await rig.triggers.snapshot().log.last { $0.triggerID == id }?.code
    }

    static func folderPath(_ trigger: MacTrigger) throws -> String {
        guard case .folder(let path, _) = trigger.source else { throw CheckError.failed("not a folder trigger") }
        return path
    }

    static func triggerFolderCases(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-05T10:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        let inbox = triggerHome + "/Downloads/inbox"
        world.folder(inbox)
        world.put(inbox + "/old.pdf", size: 10, modified: clock.now.addingTimeInterval(-3_600))
        var rig = triggerRig(root, "t1", clock: clock, world: world)
        let routine = try await makeRoutine(rig, "정리 루틴")
        let trigger = try await rig.triggers.create(.folder(path: "~/Downloads/inbox", glob: nil), routine: "정리 루틴")
        let path = try folderPath(trigger)
        try require(path == inbox && trigger.routineID == routine.id, "T1 setup: trigger stored on the resolved folder")

        clock.advance(5)
        let aModified = clock.now
        world.put(inbox + "/a.pdf", size: 100, modified: aModified)
        await rig.triggers.folderChanged([inbox + "/a.pdf"])
        clock.advance(31)
        try await settle(rig)
        try require(rig.runs.count == 1 && rig.runs.all[0].contains("~/Downloads/inbox/a.pdf") && rig.runs.all[0].contains("[트리거 · 폴더 inbox]"),
                    "T1 new matching file → exactly 1 run, input names the path (\(rig.runs.all))")
        print("PASS T1 folder: a new file starts its routine once with the path in the input")

        clock.advance(20)
        await rig.triggers.folderChanged([inbox + "/a.pdf"])
        let again = await rig.triggers.offer([MacTriggerEvent(triggerID: trigger.id, key: MacTriggers.fileKey(path: inbox + "/a.pdf", size: 100,
                                                                                                                modified: aModified),
                                                              kind: .file, text: inbox + "/a.pdf")])
        clock.advance(31)
        try await settle(rig)
        let runsBefore = rig.runs.count
        rig = triggerRig(root, "t1", clock: clock, world: world, runs: rig.runs)
        await rig.scheduler.launch()
        await rig.triggers.launch()
        let afterRestart = await rig.triggers.offer([MacTriggerEvent(triggerID: trigger.id, key: MacTriggers.fileKey(path: inbox + "/a.pdf", size: 100,
                                                                                                                       modified: aModified),
                                                                     kind: .file, text: inbox + "/a.pdf")])
        await rig.triggers.folderChanged([inbox + "/a.pdf"])
        clock.advance(31)
        try await settle(rig)
        try require(again == [.duplicate] && afterRestart == [.duplicate] && runsBefore == 1 && rig.runs.count == 1,
                    "T2 the same file again and after a restart → duplicate, 0 runs (\(again), \(afterRestart), runs \(rig.runs.count))")
        print("PASS T2 duplicate: the same file never runs twice, also after a restart")

        clock.advance(15)
        world.put(inbox + "/a.pdf", size: 140, modified: clock.now)
        await rig.triggers.folderChanged([inbox + "/a.pdf"])
        clock.advance(31)
        try await settle(rig)
        try require(rig.runs.count == 2, "T3 the same file changed later → 1 more run (runs \(rig.runs.count))")
        print("PASS T3 changed file: a real later change runs again")

        clock.advance(15)
        let junk = [".hidden", ".DS_Store", "b.download", "c.crdownload", "d.part", "e.tmp", "~$f.docx"]
        for name in junk { world.put(inbox + "/" + name, size: 1, modified: clock.now) }
        await rig.triggers.folderChanged(junk.map { inbox + "/" + $0 })
        clock.advance(31)
        try await settle(rig)
        try require(rig.runs.count == 2, "T4 hidden, .DS_Store and temp/partial names → 0 runs (runs \(rig.runs.count))")
        print("PASS T4 hidden and partial files never fire")

        await rig.triggers.folderChanged([inbox + "/old.pdf"])
        clock.advance(31)
        try await settle(rig)
        try require(rig.runs.count == 2 && !rig.runs.all.contains { $0.contains("old.pdf") }, "T5 files already there at create → 0 runs")
        print("PASS T5 baseline: files already in the folder never fire")
    }

    static func triggerSelfAndBurstCases(root: URL) async throws {
        do {
            let clock = RoutineClock(at("2026-11-05T11:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            let inbox = triggerHome + "/inbox6"
            world.folder(inbox)
            let gates = RoutineGates()
            let rig = triggerRig(root, "t6", clock: clock, world: world, gates: gates)
            _ = try await makeRoutine(rig, "정리")
            let trigger = try await rig.triggers.create(.folder(path: inbox, glob: nil), routine: "정리")
            world.put(inbox + "/in.txt", size: 5, modified: clock.now)
            await rig.triggers.folderChanged([inbox + "/in.txt"])
            clock.advance(31)
            await rig.triggers.pump()
            try await until("T6 run started") { rig.runs.count == 1 }
            clock.advance(2)
            world.put(inbox + "/during.txt", size: 5, modified: clock.now)
            await rig.triggers.folderChanged([inbox + "/during.txt"])
            let during = await lastCode(rig, trigger.id)
            gates.release()
            try await settle(rig)
            clock.advance(10)
            world.put(inbox + "/after10.txt", size: 5, modified: clock.now)
            await rig.triggers.folderChanged([inbox + "/after10.txt"])
            let after10 = await lastCode(rig, trigger.id)
            clock.advance(1)
            world.put(inbox + "/after11.txt", size: 5, modified: clock.now)
            await rig.triggers.folderChanged([inbox + "/after11.txt"])
            clock.advance(31)
            try await settle(rig)
            try require(during == "self_event" && after10 == "self_event" && rig.runs.count == 2 && rig.runs.all[1].contains("after11.txt")
                        && !rig.runs.all.joined().contains("during.txt") && !rig.runs.all.joined().contains("after10.txt"),
                        "T6 a change during the run or ≤10 s after → self_event; 11 s after → 1 run (\(String(describing: during)), \(String(describing: after10)), \(rig.runs.count))")
            print("PASS T6 self change: Darvis's own writes never start a run")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T12:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            let inbox = triggerHome + "/inbox7"
            world.folder(inbox)
            let rig = triggerRig(root, "t7", clock: clock, world: world)
            _ = try await makeRoutine(rig, "사진 정리")
            _ = try await rig.triggers.create(.folder(path: inbox, glob: nil), routine: "사진 정리")
            for index in 1...50 {
                let path = inbox + String(format: "/p%02d.jpg", index)
                world.put(path, size: Int64(index), modified: clock.now)
                await rig.triggers.folderChanged([path])
                clock.advance(0.1)
            }
            clock.advance(31)
            try await settle(rig)
            let input = rig.runs.all.first ?? ""
            let listed = (1...50).filter { input.contains(String(format: "p%02d.jpg", $0)) }.count
            try require(rig.runs.count == 1 && listed == 20 && input.contains("외 30개"),
                        "T7 50 files in 5 s → 1 run listing 20 names + 외 30개 (runs \(rig.runs.count), listed \(listed): \(input))")
            print("PASS T7 burst: 50 files make one run that lists 20 and counts the rest")
        }
    }

    static func triggerLimitAndPauseCases(root: URL) async throws {
        do {
            let clock = RoutineClock(at("2026-11-05T13:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            let inbox = triggerHome + "/inbox8"
            world.folder(inbox)
            let rig = triggerRig(root, "t8", clock: clock, world: world)
            _ = try await makeRoutine(rig, "동기화 정리")
            let trigger = try await rig.triggers.create(.folder(path: inbox, glob: nil), routine: "동기화 정리")
            for index in 1...7 {
                let path = inbox + "/s\(index).txt"
                world.put(path, size: 1, modified: clock.now)
                await rig.triggers.folderChanged([path])
                clock.advance(31)
                try await settle(rig)
                clock.advance(15)
            }
            let log = await rig.triggers.snapshot().log.filter { $0.triggerID == trigger.id }
            try require(rig.runs.count == 6 && log.contains { $0.code == "rate_limited" } && !rig.runs.all.joined().contains("s7.txt"),
                        "T8 7th start within an hour → rate_limited, logged, 0 runs (runs \(rig.runs.count))")
            print("PASS T8 rate limit: the 7th start in an hour is logged and not run")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T15:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            let inbox = triggerHome + "/inbox9"
            world.folder(inbox)
            let rig = triggerRig(root, "t9", clock: clock, world: world)
            _ = try await makeRoutine(rig, "정리 9")
            let trigger = try await rig.triggers.create(.folder(path: inbox, glob: nil), routine: "정리 9")
            _ = try await rig.triggers.pause(trigger.id)
            world.put(inbox + "/while-paused.txt", size: 3, modified: clock.now)
            await rig.triggers.folderChanged([inbox + "/while-paused.txt"])
            let paused = await lastCode(rig, trigger.id)
            clock.advance(31)
            try await settle(rig)
            _ = try await rig.triggers.resume(trigger.id)
            await rig.triggers.folderChanged([inbox + "/while-paused.txt"])
            await rig.triggers.rescanFolders()
            clock.advance(31)
            try await settle(rig)
            try require(paused == "paused" && rig.runs.count == 0, "T9 paused → 0 runs; after resume 0 backfill (\(String(describing: paused)), runs \(rig.runs.count))")
            print("PASS T9 pause: nothing runs while paused and nothing is backfilled")
        }
    }

    static func triggerCalendarCase(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-05T09:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        let t0 = clock.now
        world.event("cal-work", MacCalendarItem(id: "before", title: "이미 지난 회의", start: t0.addingTimeInterval(-60), modified: t0.addingTimeInterval(-9_000)))
        let rig = triggerRig(root, "t10", clock: clock, world: world)
        _ = try await makeRoutine(rig, "회의 준비")
        let trigger = try await rig.triggers.create(.calendar(id: "업무", name: "업무", starts: true, changes: false), routine: "회의 준비")
        world.event("cal-work", MacCalendarItem(id: "standup", title: "스탠드업", start: t0.addingTimeInterval(60), modified: t0.addingTimeInterval(-9_000)))
        world.event("cal-work", MacCalendarItem(id: "slept", title: "놓친 회의", start: t0.addingTimeInterval(200), modified: t0.addingTimeInterval(-9_000)))
        world.event("cal-work", MacCalendarItem(id: "darvis-made", title: "Darvis가 만든 일정", start: t0.addingTimeInterval(390), modified: t0))
        world.markSaved("darvis-made")
        clock.set(t0.addingTimeInterval(70))
        await rig.triggers.tickCalendar()
        try await settle(rig)
        let startRuns = rig.runs.count
        clock.set(t0.addingTimeInterval(400))
        await rig.triggers.tickCalendar()
        try await settle(rig)
        let log = await rig.triggers.snapshot().log.filter { $0.triggerID == trigger.id }
        try require(startRuns == 1 && rig.runs.all[0].contains("스탠드업") && rig.runs.count == 1
                    && log.contains { $0.code == "missed" } && log.contains { $0.code == "self_event" }
                    && !rig.runs.all.joined().contains("이미 지난 회의"),
                    "T10 start → 1 run at its time; Darvis-saved → 0; seen >2 min late → missed (runs \(rig.runs.all), log \(log.map(\.code)))")
        print("PASS T10 calendar: a start runs once, Darvis's own event and a late start do not")
    }

    static func prView(head: String, state: String = "OPEN", checks: [(String, String?)]) -> MacPRRead {
        let rollup = checks.map { name, conclusion -> String in
            "{\"__typename\":\"CheckRun\",\"name\":\"\(name)\",\"status\":\"\(conclusion == nil ? "IN_PROGRESS" : "COMPLETED")\",\"conclusion\":\"\(conclusion ?? "")\",\"detailsUrl\":\"https://github.com/o/r/actions/runs/1/job/2\"}"
        }.joined(separator: ",")
        let view = "{\"number\":5,\"url\":\"https://github.com/o/r/pull/5\",\"state\":\"\(state)\",\"author\":{\"login\":\"example-org\"},\"headRefName\":\"feat\",\"headRefOid\":\"\(head)\",\"statusCheckRollup\":[\(rollup)]}"
        guard let pr = PRState.parse(view: view, inline: "[]") else { return .failed }
        return pr.isOpen ? .open(pr) : .closed
    }

    static func triggerCICase(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-05T16:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        world.pr("o/r#5", prView(head: "aaa1111", checks: [("mac", nil)]))
        let rig = triggerRig(root, "t11", clock: clock, world: world)
        _ = try await makeRoutine(rig, "CI 고치기")
        let trigger = try await rig.triggers.create(.ci(repo: "o/r", number: 5), routine: "CI 고치기")
        world.pr("o/r#5", prView(head: "aaa1111", checks: [("mac", "FAILURE")]))
        await rig.triggers.poll(force: true)
        clock.advance(31)
        try await settle(rig)
        let first = rig.runs.count
        clock.advance(60)
        await rig.triggers.poll(force: true)
        clock.advance(31)
        try await settle(rig)
        let same = rig.runs.count
        world.pr("o/r#5", prView(head: "bbb2222", checks: [("mac", "FAILURE")]))
        clock.advance(60)
        await rig.triggers.poll(force: true)
        clock.advance(31)
        try await settle(rig)
        let newHead = rig.runs.count
        world.pr("o/r#5", prView(head: "bbb2222", state: "MERGED", checks: [("mac", "FAILURE")]))
        clock.advance(60)
        await rig.triggers.poll(force: true)
        let readsAtEnd = world.reads.pr
        clock.advance(60)
        await rig.triggers.poll(force: true)
        await rig.triggers.poll(force: true)
        let ended = await rig.triggers.triggers().first { $0.id == trigger.id }
        try require(first == 1 && same == 1 && newHead == 2 && ended?.ended == true && ended?.lastResult == .ended && world.reads.pr == readsAtEnd
                    && rig.runs.all[0].contains("mac (FAILURE)"),
                    "T11 ci: fail at head → 1; same → 0; new head → 1; closed → ended, no more polls (\(first),\(same),\(newHead), reads \(readsAtEnd)/\(world.reads.pr))")
        print("PASS T11 ci: one run per failed check per head; a merged PR ends the trigger")
    }

    static func triggerCardCase(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-05T17:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        world.setBoard([MacCardRow(id: "darvis.t-a", title: "카드 A", status: "doing", updated: "u1"),
                        MacCardRow(id: "darvis.t-b", title: "카드 B", status: "review", updated: "u1")])
        let rig = triggerRig(root, "t12", clock: clock, world: world)
        _ = try await makeRoutine(rig, "리뷰 보기")
        let trigger = try await rig.triggers.create(.card(match: "darvis.", status: "review"), routine: "리뷰 보기")
        await rig.triggers.poll(force: true)
        clock.advance(60)
        world.setBoard([MacCardRow(id: "darvis.t-a", title: "카드 A", status: "review", updated: "u2"),
                        MacCardRow(id: "darvis.t-b", title: "카드 B", status: "review", updated: "u1")])
        await rig.triggers.poll(force: true)
        clock.advance(31)
        try await settle(rig)
        let entered = rig.runs.count
        clock.advance(60)
        await rig.triggers.poll(force: true)
        clock.advance(31)
        try await settle(rig)
        let same = rig.runs.count
        world.setBoard([MacCardRow(id: "darvis.t-a", title: "카드 A", status: "doing", updated: "u3"),
                        MacCardRow(id: "darvis.t-b", title: "카드 B", status: "review", updated: "u1")])
        clock.advance(60)
        await rig.triggers.poll(force: true)
        world.setBoard([MacCardRow(id: "darvis.t-a", title: "카드 A", status: "review", updated: "u4", actor: EventTriggers.darvisBoardActor),
                        MacCardRow(id: "darvis.t-b", title: "카드 B", status: "review", updated: "u1")])
        clock.advance(60)
        await rig.triggers.poll(force: true)
        let selfCode = await lastCode(rig, trigger.id)
        clock.advance(31)
        try await settle(rig)
        world.setBoard(nil)
        clock.advance(60)
        await rig.triggers.poll(force: true)
        clock.advance(31)
        try await settle(rig)
        let status = await rig.triggers.snapshot().status[trigger.id]
        try require(entered == 1 && rig.runs.all[0].contains("darvis.t-a") && same == 1 && selfCode == "self_event" && rig.runs.count == 1
                    && status == EventTriggers.boardDown && !rig.runs.all.joined().contains("darvis.t-b"),
                    "T12 card → review 1; same updated 0; Darvis's actor self_event 0; board down 0 + status (\(entered),\(same),\(String(describing: selfCode)),\(String(describing: status)))")
        print("PASS T12 dasks: a card entering review runs once; Darvis's own move and a down board do not")
    }

    static func triggerRefusedCase(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-05T18:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        let inbox = triggerHome + "/inbox13"
        world.folder(inbox)
        let rig = triggerRig(root, "t13", clock: clock, world: world)
        _ = try await makeRoutine(rig, "정리 13")
        let trigger = try await rig.triggers.create(.folder(path: inbox, glob: nil), routine: "정리 13")
        let secretName = "password-backup-hunter2.txt"
        let controlName = "evil\u{1b}[31mred.txt"
        world.put(inbox + "/" + secretName, size: 9, modified: clock.now)
        world.put(inbox + "/" + controlName, size: 9, modified: clock.now)
        await rig.triggers.folderChanged([inbox + "/" + secretName, inbox + "/" + controlName])
        clock.advance(31)
        try await settle(rig)
        let log = await rig.triggers.snapshot().log.filter { $0.triggerID == trigger.id }
        let file = String(decoding: (try? Data(contentsOf: rig.directory.appendingPathComponent("routines.json"))) ?? Data(), as: UTF8.self)
        let logText = log.map { $0.detail + $0.trigger }.joined()
        try require(rig.runs.count == 0 && log.filter { $0.code == "refused" }.count == 2
                    && !file.contains("hunter2") && !file.contains("evil") && !logText.contains("hunter2") && !logText.contains("evil"),
                    "T13 secret-looking or control-character text → refused, 0 runs, not in the store or log (\(log.map(\.code)))")
        print("PASS T13 refused: secret-looking or control-character event text never runs or is stored")
    }

    static func triggerOverlapCase(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-05T19:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        let inbox = triggerHome + "/inbox14"
        world.folder(inbox)
        world.setBoard([MacCardRow(id: "darvis.t-z", title: "카드 Z", status: "doing", updated: "u1")])
        let gates = RoutineGates()
        let rig = triggerRig(root, "t14", clock: clock, world: world, gates: gates)
        _ = try await makeRoutine(rig, "같은 루틴")
        _ = try await rig.triggers.create(.card(match: "darvis.t-z", status: "review"), routine: "같은 루틴")
        _ = try await rig.triggers.create(.folder(path: inbox, glob: nil), routine: "같은 루틴")
        await rig.triggers.poll(force: true)
        world.setBoard([MacCardRow(id: "darvis.t-z", title: "카드 Z", status: "review", updated: "u2")])
        clock.advance(60)
        await rig.triggers.poll(force: true)
        clock.advance(31)
        await rig.triggers.pump()
        try await until("T14 first run started") { rig.runs.count == 1 }
        world.put(inbox + "/new.txt", size: 2, modified: clock.now)
        await rig.triggers.folderChanged([inbox + "/new.txt"])
        clock.advance(31)
        await rig.triggers.pump()
        await rig.triggers.pump()
        let whileRunning = rig.runs.count
        gates.release()
        try await until("T14 first run ended") { await rig.scheduler.snapshot().inFlight.isEmpty }
        try await settle(rig)
        try require(whileRunning == 1 && rig.runs.count == 2 && rig.runs.all[1].contains("new.txt") && rig.runs.maxConcurrent == 1,
                    "T14 routine running → the event's run starts after it ends; never two at once (\(whileRunning), \(rig.runs.count), max \(rig.runs.maxConcurrent))")
        print("PASS T14 overlap: an event waits for the running routine and then runs once")
    }
}

extension SelfTest {
    static func triggerRunGuardCase() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = at("2026-11-06T00:00:00Z")
        let routine = Routine(title: "정리 15", schedule: .once(day.addingTimeInterval(30 * 86_400)), action: .remind(text: "할 일: 정리 15"),
                              createdAt: day)
        func make(_ name: String) -> MacTrigger {
            MacTrigger(source: .folder(path: triggerHome + "/" + name, glob: nil), routineID: routine.id, routineTitle: routine.title, createdAt: day)
        }
        var state = MacTriggerState()
        var serial = 0
        func fire(_ trigger: MacTrigger, at now: Date) throws -> MacTriggerClaim {
            serial += 1
            let event = MacTriggerEvent(triggerID: trigger.id, key: "file|f\(serial)|1", kind: .file, text: triggerHome + "/f\(serial).txt")
            let (verdict, next) = MacTriggers.offer(event, state: state, routines: [routine], now: now, home: triggerHome, isSensitive: { _ in false })
            state = next
            let due = now.addingTimeInterval(31)
            guard verdict == .accepted, let batch = MacTriggers.due(state, now: due).first(where: { $0.triggerID == trigger.id }) else {
                throw CheckError.failed("T15 event \(serial) not accepted (\(verdict))")
            }
            return MacTriggers.claim(batch.id, state: &state, routines: [routine], now: due, calendar: calendar)
        }
        func runningBatch(_ trigger: MacTrigger) -> String? {
            state.inbox.triggers.last { $0.subscriptionID == trigger.subscriptionID && $0.status == .running }?.id
        }
        func fail(_ trigger: MacTrigger, at now: Date) throws {
            guard let id = runningBatch(trigger) else { throw CheckError.failed("T15 no running batch") }
            MacTriggers.finished(id, succeeded: false, detail: "exit 1", state: &state, now: now)
        }
        func started(_ claim: MacTriggerClaim) -> Bool { if case .start = claim { true } else { false } }

        let broken = make("inbox15a")
        state = MacTriggers.add(broken, to: state)
        try require(started(try fire(broken, at: day.addingTimeInterval(3600))), "T15 first run starts")
        let fail1 = day.addingTimeInterval(3700)
        try fail(broken, at: fail1)
        try require(try fire(broken, at: fail1.addingTimeInterval(20)) == .consumed(code: "backoff"), "T15 51 s after the 1st failure → backoff")
        try require(started(try fire(broken, at: fail1.addingTimeInterval(40))), "T15 71 s after the 1st failure → runs")
        let fail2 = fail1.addingTimeInterval(120)
        try fail(broken, at: fail2)
        try require(try fire(broken, at: fail2.addingTimeInterval(260)) == .consumed(code: "backoff"), "T15 291 s after the 2nd failure → backoff")
        try require(started(try fire(broken, at: fail2.addingTimeInterval(280))), "T15 311 s after the 2nd failure → runs")
        try fail(broken, at: fail2.addingTimeInterval(400))
        let codes = state.log.filter { $0.triggerID == broken.id }.map(\.code)
        let pausedRow = state.triggers.first { $0.id == broken.id }
        try require(codes.last == "auto_paused" && pausedRow?.paused == true && pausedRow?.lastResult == .paused,
                    "T15 3rd failure in a row → auto_paused, trigger paused (\(codes.suffix(3)))")
        let event = MacTriggerEvent(triggerID: broken.id, key: "file|after-pause|1", kind: .file, text: triggerHome + "/after-pause.txt")
        try require(MacTriggers.offer(event, state: state, routines: [routine], now: fail2.addingTimeInterval(500), home: triggerHome,
                                      isSensitive: { _ in false }).0 == .paused, "T15 an event after auto-pause → paused, no run")
        print("PASS T15a run guard: backoff after the 1st and 2nd failure, auto-pause after the 3rd")

        let busy = make("inbox15b")
        state = MacTriggers.add(busy, to: state)
        var answers: [MacTriggerClaim] = []
        for index in 0..<25 {
            let now = day.addingTimeInterval(Double(index) * 50 * 60)
            answers.append(try fire(busy, at: now))
            if let id = runningBatch(busy) { MacTriggers.finished(id, succeeded: true, detail: "끝", state: &state, now: now.addingTimeInterval(40)) }
        }
        try require(answers.prefix(24).allSatisfy(started) && answers[24] == .consumed(code: "daily_cap")
                    && state.log.last { $0.triggerID == busy.id }?.code == "daily_cap",
                    "T15 the 25th start in one day → daily_cap, logged (\(answers.filter(started).count) started)")
        print("PASS T15b daily cap: the 25th start in a day is logged and not run")

        let hung = make("inbox15c")
        state = MacTriggers.add(hung, to: state)
        let hungStart = day.addingTimeInterval(23 * 3600)
        try require(started(try fire(hung, at: hungStart)), "T15 hung run starts")
        guard let hungID = runningBatch(hung) else { throw CheckError.failed("T15 hung run not running") }
        state = MacTriggers.remove({ $0.id == hung.id }, state: state, now: hungStart.addingTimeInterval(60))
        let early = MacTriggers.launch(state: state, now: hungStart.addingTimeInterval(31 + 1799))
        let late = MacTriggers.launch(state: state, now: hungStart.addingTimeInterval(31 + 1801))
        let earlyRow = early.inbox.triggers.first { $0.id == hungID }
        let lateRow = late.inbox.triggers.first { $0.id == hungID }
        try require(earlyRow?.status == .running && lateRow?.status == .failed && lateRow?.failureReason == EventInbox.timeoutReason,
                    "T15 past the run time cap → failed as timeout, not before (\(String(describing: earlyRow?.status)), \(String(describing: lateRow?.status)))")
        print("PASS T15c run time cap: a run past 30 minutes expires as a timeout at launch")
    }

    static func triggerStoredStateCase(root: URL) async throws {
        let folderID = UUID(uuidString: "6F1C2A3B-0000-4000-8000-000000000001")!
        let cardID = UUID(uuidString: "6F1C2A3B-0000-4000-8000-000000000004")!
        let routineID = UUID(uuidString: "6F1C2A3B-0000-4000-8000-000000000002")!
        let logID = UUID(uuidString: "6F1C2A3B-0000-4000-8000-000000000003")!
        let seenNew = "50abeff77bfcfc384f7222c879a7315835aa7f5e57760fead8670487e5755dc2"
        let seenOld = "b2876958999c0fe14751e9a3070eeb4416c2c573c6aae9d57205e92c64ee4eec"
        let fixture = """
        {"routines": [], "runs": [], "macTriggers": {
          "triggers": [
            {"id": "\(folderID)", "source": {"folder": {"path": "/Users/alex/Downloads/inbox", "glob": "*.pdf"}}, "routineID": "\(routineID)",
             "routineTitle": "정리", "paused": false, "ended": false, "createdAt": "2026-11-01T00:00:00Z", "lastFired": "2026-11-20T00:30:30Z",
             "lastResult": "failed", "lastRunEnded": "2026-11-20T01:01:00Z"},
            {"id": "\(cardID)", "source": {"card": {"match": "darvis.", "status": "review"}}, "routineID": "\(routineID)",
             "routineTitle": "정리", "paused": true, "ended": false, "createdAt": "2026-11-02T00:00:00Z", "lastResult": "paused"}],
          "inbox": {
            "seen": {"\(seenNew)": "2026-11-20T01:05:00Z", "\(seenOld)": "2026-11-19T10:00:00Z"},
            "subscriptions": [
              {"id": "mac-\(folderID)", "source": "mac", "targetID": "\(folderID)", "eventTypes": [], "selfActors": [], "debounce": 30,
               "enabled": true, "state": {"active": {}}},
              {"id": "mac-\(cardID)", "source": "mac", "targetID": "\(cardID)", "eventTypes": [], "selfActors": [], "debounce": 30,
               "enabled": true, "state": {"paused": {"reason": "user"}}},
              {"id": "S1", "source": "github", "targetID": "example-org/darvis#89", "eventTypes": ["issue_comment", "check_run"],
               "selfActors": ["example-org"], "debounce": 30, "enabled": true, "state": {"ended": {}}}],
            "triggers": [
              {"id": "mac-\(folderID)-7", "subscriptionID": "mac-\(folderID)", "firstDeliveryID": "local", "count": 2,
               "createdAt": "2026-11-20T01:05:00Z", "status": "open"},
              {"id": "mac-\(folderID)-6", "subscriptionID": "mac-\(folderID)", "firstDeliveryID": "local", "count": 1,
               "createdAt": "2026-11-20T00:30:00Z", "startedAt": "2026-11-20T00:30:30Z", "status": "failed", "failureReason": "timeout",
               "closedAt": "2026-11-20T01:01:00Z"},
              {"id": "mac-\(cardID)-5", "subscriptionID": "mac-\(cardID)", "firstDeliveryID": "local", "count": 1,
               "createdAt": "2026-11-19T09:00:00Z", "status": "cancelled", "failureReason": "rate_limited", "closedAt": "2026-11-19T09:00:31Z"},
              {"id": "S1-1", "subscriptionID": "S1", "firstDeliveryID": "d-1", "count": 1, "createdAt": "2026-11-18T09:00:00Z",
               "startedAt": "2026-11-18T09:00:05Z", "status": "succeeded", "closedAt": "2026-11-18T09:03:00Z"}],
            "history": [
              {"time": "2026-11-18T09:00:00Z", "source": "github", "deliveryID": "d-1", "reason": "accepted", "subscriptionID": "S1"},
              {"time": "2026-11-18T09:10:00Z", "source": "github", "deliveryID": "d-2", "reason": "bad_signature"},
              {"time": "2026-11-18T09:11:00Z", "source": "github", "reason": "stale"},
              {"time": "2026-11-18T09:12:00Z", "source": "github", "deliveryID": "d-3", "reason": "unknown_source"},
              {"time": "2026-11-18T09:13:00Z", "source": "github", "deliveryID": "d-4", "reason": "too_large"},
              {"time": "2026-11-18T09:14:00Z", "source": "github", "reason": "no_delivery_id"},
              {"time": "2026-11-20T01:05:00Z", "source": "mac", "reason": "accepted", "subscriptionID": "mac-\(folderID)"},
              {"time": "2026-11-20T01:05:10Z", "source": "mac", "reason": "coalesced", "subscriptionID": "mac-\(folderID)"},
              {"time": "2026-11-20T01:05:20Z", "source": "mac", "reason": "duplicate", "subscriptionID": "mac-\(folderID)"},
              {"time": "2026-11-20T01:05:30Z", "source": "mac", "reason": "self_event", "subscriptionID": "mac-\(folderID)"},
              {"time": "2026-11-19T08:00:00Z", "source": "mac", "reason": "paused", "subscriptionID": "mac-\(cardID)"},
              {"time": "2026-11-19T08:01:00Z", "source": "mac", "reason": "bad_payload", "subscriptionID": "mac-\(folderID)"},
              {"time": "2026-11-19T08:02:00Z", "source": "mac", "reason": "no_subscription", "subscriptionID": "mac-gone"},
              {"time": "2026-11-19T08:03:00Z", "source": "mac", "reason": "ended", "subscriptionID": "S1"},
              {"time": "2026-11-19T08:04:00Z", "source": "mac", "reason": "inbox_full", "subscriptionID": "mac-\(folderID)"}],
            "runGuards": {
              "mac-\(folderID)": {"starts": ["2026-11-20T00:30:30Z"], "consecutiveFailures": 1, "lastFailureAt": "2026-11-20T01:01:00Z"},
              "S1": {"starts": ["2026-11-18T09:00:05Z"], "consecutiveFailures": 0}},
            "triggerSerial": 7},
          "batches": [{"id": "mac-\(folderID)-7", "triggerID": "\(folderID)", "label": "새 파일", "items": ["~/Downloads/inbox/a.pdf",
                       "~/Downloads/inbox/b.pdf"], "total": 2, "firstAt": "2026-11-20T01:05:00Z", "dueAt": "2026-11-20T01:05:30Z"}],
          "log": [{"id": "\(logID)", "time": "2026-11-20T01:05:00Z", "triggerID": "\(folderID)", "trigger": "폴더 inbox", "code": "accepted",
                   "detail": "~/Downloads/inbox/a.pdf"}]}}
        """
        func t(_ text: String) -> Date { at(text) }
        var expected = MacTriggerState()
        expected.triggers = [
            MacTrigger(id: folderID, source: .folder(path: "/Users/alex/Downloads/inbox", glob: "*.pdf"), routineID: routineID, routineTitle: "정리",
                       createdAt: t("2026-11-01T00:00:00Z"), lastFired: t("2026-11-20T00:30:30Z"), lastResult: .failed,
                       lastRunEnded: t("2026-11-20T01:01:00Z")),
            MacTrigger(id: cardID, source: .card(match: "darvis.", status: "review"), routineID: routineID, routineTitle: "정리", paused: true,
                       createdAt: t("2026-11-02T00:00:00Z"), lastResult: .paused)]
        expected.inbox.seen = [seenNew: t("2026-11-20T01:05:00Z"), seenOld: t("2026-11-19T10:00:00Z")]
        expected.inbox.subscriptions = [
            EventSubscription(id: "mac-\(folderID)", source: "mac", targetID: folderID.uuidString, eventTypes: [], selfActors: [], enabled: true),
            EventSubscription(id: "mac-\(cardID)", source: "mac", targetID: cardID.uuidString, eventTypes: [], selfActors: [], enabled: true,
                              state: .paused(reason: "user")),
            EventSubscription(id: "S1", source: "github", targetID: "example-org/darvis#89", eventTypes: ["issue_comment", "check_run"],
                              selfActors: ["example-org"], enabled: true, state: .ended)]
        expected.inbox.triggers = [
            EventTrigger(id: "mac-\(folderID)-7", subscriptionID: "mac-\(folderID)", firstDeliveryID: "local", count: 2, createdAt: t("2026-11-20T01:05:00Z")),
            EventTrigger(id: "mac-\(folderID)-6", subscriptionID: "mac-\(folderID)", firstDeliveryID: "local", count: 1, createdAt: t("2026-11-20T00:30:00Z"),
                         startedAt: t("2026-11-20T00:30:30Z"), status: .failed, failureReason: "timeout", closedAt: t("2026-11-20T01:01:00Z")),
            EventTrigger(id: "mac-\(cardID)-5", subscriptionID: "mac-\(cardID)", firstDeliveryID: "local", count: 1, createdAt: t("2026-11-19T09:00:00Z"),
                         status: .cancelled, failureReason: "rate_limited", closedAt: t("2026-11-19T09:00:31Z")),
            EventTrigger(id: "S1-1", subscriptionID: "S1", firstDeliveryID: "d-1", count: 1, createdAt: t("2026-11-18T09:00:00Z"),
                         startedAt: t("2026-11-18T09:00:05Z"), status: .succeeded, closedAt: t("2026-11-18T09:03:00Z"))]
        func row(_ time: String, _ source: String, _ delivery: String?, _ reason: EventReason, _ subscription: String?) -> EventHistoryEntry {
            EventHistoryEntry(time: t(time), source: source, deliveryID: delivery, reason: reason, subscriptionID: subscription)
        }
        let folderSub = "mac-\(folderID)"
        expected.inbox.history = [
            row("2026-11-18T09:00:00Z", "github", "d-1", .accepted, "S1"),
            row("2026-11-18T09:10:00Z", "github", "d-2", .badSignature, nil),
            row("2026-11-18T09:11:00Z", "github", nil, .stale, nil),
            row("2026-11-18T09:12:00Z", "github", "d-3", .unknownSource, nil),
            row("2026-11-18T09:13:00Z", "github", "d-4", .tooLarge, nil),
            row("2026-11-18T09:14:00Z", "github", nil, .noDeliveryID, nil),
            row("2026-11-20T01:05:00Z", "mac", nil, .accepted, folderSub),
            row("2026-11-20T01:05:10Z", "mac", nil, .coalesced, folderSub),
            row("2026-11-20T01:05:20Z", "mac", nil, .duplicate, folderSub),
            row("2026-11-20T01:05:30Z", "mac", nil, .selfEvent, folderSub),
            row("2026-11-19T08:00:00Z", "mac", nil, .paused, "mac-\(cardID)"),
            row("2026-11-19T08:01:00Z", "mac", nil, .badPayload, folderSub),
            row("2026-11-19T08:02:00Z", "mac", nil, .noSubscription, "mac-gone"),
            row("2026-11-19T08:03:00Z", "mac", nil, .ended, "S1"),
            row("2026-11-19T08:04:00Z", "mac", nil, .inboxFull, folderSub)]
        var folderGuard = EventRunGuard()
        folderGuard.starts = [t("2026-11-20T00:30:30Z")]
        folderGuard.consecutiveFailures = 1
        folderGuard.lastFailureAt = t("2026-11-20T01:01:00Z")
        var githubGuard = EventRunGuard()
        githubGuard.starts = [t("2026-11-18T09:00:05Z")]
        expected.inbox.runGuards = [folderSub: folderGuard, "S1": githubGuard]
        expected.inbox.triggerSerial = 7
        expected.log = [MacTriggerLogEntry(id: logID, time: t("2026-11-20T01:05:00Z"), triggerID: folderID, trigger: "폴더 inbox", code: "accepted",
                                           detail: "~/Downloads/inbox/a.pdf")]

        let directory = root.appendingPathComponent("t16", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(fixture.utf8).write(to: directory.appendingPathComponent("routines.json"))
        let store = RoutineStore(directory: directory)
        let health = await store.health()
        guard health == .ok, var decoded = await store.state().macTriggers else {
            throw CheckError.failed("T16 base-build routines file did not load (\(health))")
        }
        let batch = decoded.batches.first
        try require(decoded.batches.count == 1 && batch?.id == "mac-\(folderID)-7" && batch?.triggerID == folderID && batch?.label == "새 파일"
                    && batch?.items == ["~/Downloads/inbox/a.pdf", "~/Downloads/inbox/b.pdf"] && batch?.total == 2
                    && batch?.firstAt == t("2026-11-20T01:05:00Z") && batch?.dueAt == t("2026-11-20T01:05:30Z"), "T16 batch decoded")
        expected.batches = decoded.batches
        try require(decoded == expected, "T16 decoded MacTriggerState equals the expected value")

        let copy = root.appendingPathComponent("t16-copy", isDirectory: true)
        let saved = decoded
        try await RoutineStore(directory: copy).apply { $0 = RoutineState(macTriggers: saved) }
        let reloaded = await RoutineStore(directory: copy).state().macTriggers
        try require(reloaded == decoded, "T16 saved and loaded again → equal")

        let calendar = Calendar(identifier: .gregorian)
        try require(MacTriggers.isSeen(folderID, key: "file|a.pdf|1", state: decoded, now: t("2026-11-20T01:06:00Z")), "T16 stored seen key still matches")
        let openID = "mac-\(folderID)-7"
        try require(EventInbox.mayStart(triggerID: openID, state: decoded.inbox, now: t("2026-11-20T01:01:30Z"), calendar: calendar).0
                    == .backoff(retryAt: t("2026-11-20T01:02:00Z")), "T16 stored failure → backoff")
        let (decision, after) = EventInbox.mayStart(triggerID: openID, state: decoded.inbox, now: t("2026-11-20T01:06:00Z"), calendar: calendar)
        decoded.inbox = after
        try require(decision == .allowed && after.triggers.first { $0.id == openID }?.status == .running, "T16 stored open trigger starts")
        print("PASS T16 stored state: a routines file from the build with the webhook inbox loads, saves and runs unchanged")
    }
}
