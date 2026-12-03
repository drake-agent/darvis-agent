import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func triggerReviewCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-trigger-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            let clock = RoutineClock(at("2026-11-06T10:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            let inbox = triggerHome + "/Downloads/inbox"
            world.folder(inbox)
            let rig = triggerRig(root, "r3", clock: clock, world: world)
            _ = try await makeRoutine(rig, "정리 R3")
            _ = try await rig.triggers.create(.folder(path: inbox, glob: nil), routine: "정리 R3")
            let spaced = inbox + "/invoice  final.pdf"
            world.put(spaced, size: 7, modified: clock.now)
            await rig.triggers.folderChanged([spaced])
            clock.advance(31)
            try await settle(rig)
            clock.advance(15)
            let long = inbox + "/" + String(repeating: "보고서", count: 60) + ".pdf"
            world.put(long, size: 8, modified: clock.now)
            await rig.triggers.folderChanged([long])
            clock.advance(31)
            try await settle(rig)
            let inputs = rig.runs.all
            try require(inputs.count == 2 && inputs[0].contains("~/Downloads/inbox/invoice  final.pdf")
                        && inputs[1].contains("~/Downloads/inbox/" + String(repeating: "보고서", count: 60) + ".pdf"),
                        "review R3 a file path reaches the routine unchanged (two spaces kept, long name not cut)")
        }

        do {
            let clock = RoutineClock(at("2026-11-06T11:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            let photos = triggerHome + "/Pictures/inbox"
            world.folder(photos)
            for index in 1...(MacTriggers.maxSeen + 5) { world.put(photos + "/\(index).jpg", size: 1, modified: clock.now) }
            let rig = triggerRig(root, "r2", clock: clock, world: world)
            _ = try await makeRoutine(rig, "사진 R2")
            var refused = false
            do { _ = try await rig.triggers.create(.folder(path: photos, glob: nil), routine: "사진 R2") } catch { refused = true }
            let (state, _, _) = await rig.scheduler.triggerState()
            try require(refused && state.triggers.isEmpty, "review R2 a folder past the seen-key cap is refused at create")
            var capped = MacTriggers.add(MacTrigger(source: .folder(path: photos, glob: nil), routineID: UUID(), routineTitle: "x", createdAt: clock.now),
                                         to: MacTriggerState())
            let id = capped.triggers[0].id
            capped = MacTriggers.baseline(id, keys: (1...(MacTriggers.maxSeen + 2_000)).map { "file|\($0)" }, state: capped, now: clock.now)
            try require(capped.inbox.seen.count == MacTriggers.maxSeen, "review R2 a baseline never stores more than \(MacTriggers.maxSeen) seen keys (\(capped.inbox.seen.count))")
        }
        print("PASS trigger review: file paths unchanged (R3); seen keys capped, a huge folder refused (R2)")
        try await calendarRolloverCase(root: root)
        try await calendarStepBackCase(root: root)
        try await calendarSmallStepBackCase(root: root)
        try await calendarStepBackLateReadCase(root: root)
        try await growingFileCase(root: root)
    }

    static func growingFileCase(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-06T12:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        let desktop = triggerHome + "/Desktop"
        world.folder(desktop)
        let rig = triggerRig(root, "growing", clock: clock, world: world)
        _ = try await makeRoutine(rig, "정리 G")
        _ = try await rig.triggers.create(.folder(path: desktop, glob: nil), routine: "정리 G")
        let recording = desktop + "/rec.mkv"
        for second in 1...60 {
            clock.advance(1)
            world.put(recording, size: Int64(second) * 1_000_000, modified: clock.now)
            await rig.triggers.folderChanged([recording])
        }
        var (state, _, _) = await rig.scheduler.triggerState()
        try require(state.inbox.seen.count == 1, "growing 60 versions of one file being written hold 1 seen key (\(state.inbox.seen.count))")
        await rig.triggers.folderChanged([recording])
        let other = desktop + "/memo.txt"
        world.put(other, size: 3, modified: clock.now)
        await rig.triggers.folderChanged([other])
        (state, _, _) = await rig.scheduler.triggerState()
        try require(state.inbox.seen.count == 2, "growing another file adds its own key (\(state.inbox.seen.count))")
        let inbox = EventInbox.decideLocal(LocalEvent(subscriptionID: "s", key: "file|a|1"), state: EventInboxState(), now: clock.now, maxSeen: 1).1
        let (verdict, next) = EventInbox.decideLocal(LocalEvent(subscriptionID: "s", key: "file|a|2", replaces: "file|a|1"),
                                                     state: inbox, now: clock.now, maxSeen: 1)
        try require(verdict.reason != .inboxFull && next.seen.count == 1, "growing a newer version at the cap is not inbox_full (\(verdict.reason))")
        print("PASS growing file: one seen key per file path, a newer version replaces the old one")
    }

    static func calendarRolloverCase(root: URL) async throws {
        let day: TimeInterval = 86_400
        let clock = RoutineClock(at("2026-11-06T09:00:00+09:00"), zone: seoul)
        let t0 = clock.now
        let world = TriggerWorld()
        world.event("cal-work", MacCalendarItem(id: "quarterly", title: "분기 리뷰", start: t0.addingTimeInterval(100 * day),
                                                modified: t0.addingTimeInterval(-10 * day)))
        world.event("cal-work", MacCalendarItem(id: "weekly", title: "주간 회의", start: t0.addingTimeInterval(110 * day), modified: nil))
        let rig = triggerRig(root, "rollover", clock: clock, world: world)
        _ = try await rig.scheduler.create(title: "일정 변경 정리", schedule: .once(t0.addingTimeInterval(400 * day)),
                                           action: .remind(text: "할 일: 일정 변경 정리"), delivery: .notch)
        _ = try await rig.triggers.create(.calendar(id: "업무", name: "업무", starts: false, changes: true), routine: "일정 변경 정리")

        func storeChanged(at offset: TimeInterval) async throws {
            clock.set(t0.addingTimeInterval(offset))
            await rig.triggers.calendarChanged()
            clock.advance(MacTriggers.debounce + 1)
            try await settle(rig)
        }

        try await storeChanged(at: 41 * day)
        try require(rig.runs.count == 0, "rollover an untouched event entering the 60-day window → 0 runs (\(rig.runs.all))")
        try await storeChanged(at: 51 * day)
        try require(rig.runs.count == 0, "rollover a recurring occurrence with nil modified entering the window → 0 runs (\(rig.runs.all))")

        world.event("cal-work", MacCalendarItem(id: "new", title: "새 미팅", start: t0.addingTimeInterval(60 * day), modified: t0.addingTimeInterval(52 * day)))
        try await storeChanged(at: 52 * day)
        try require(rig.runs.count == 1 && rig.runs.all[0].contains("새 미팅"), "rollover a new event inside the window → 1 run (\(rig.runs.all))")

        world.event("cal-work", MacCalendarItem(id: "quarterly", title: "분기 리뷰", start: t0.addingTimeInterval(100 * day),
                                                modified: t0.addingTimeInterval(53 * day)))
        try await storeChanged(at: 53 * day)
        try require(rig.runs.count == 2 && rig.runs.all[1].contains("분기 리뷰"), "rollover a later edit of the baselined event → 1 run (\(rig.runs.all))")

        world.event("cal-work", MacCalendarItem(id: "exposed", title: "새로 보이는 날 일정", start: t0.addingTimeInterval(117 * day),
                                                modified: t0.addingTimeInterval(54 * day)))
        try await storeChanged(at: 58 * day)
        try require(rig.runs.count == 3 && rig.runs.all[2].contains("새로 보이는 날 일정"),
                    "rollover an event in the newly exposed days edited after the last read → 1 run (\(rig.runs.all))")
        print("PASS calendar rollover: events only sliding into the 60-day window stay quiet; a new event, an edit and a fresh far event run once each")
    }

    static func calendarStepBackCase(root: URL) async throws {
        let day: TimeInterval = 86_400
        let clock = RoutineClock(at("2026-11-21T09:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        world.event("cal-work", MacCalendarItem(id: "edited", title: "어제 회의", start: at("2026-11-20T11:00:00+09:00"),
                                                modified: at("2026-11-15T09:00:00+09:00")))
        world.event("cal-work", MacCalendarItem(id: "untouched", title: "어제 통화", start: at("2026-11-20T10:30:00+09:00"),
                                                modified: at("2026-11-17T09:00:00+09:00")))
        world.event("cal-work", MacCalendarItem(id: "evening", title: "어제 점검", start: at("2026-11-20T10:45:00+09:00"),
                                                modified: at("2026-11-20T17:30:00+09:00")))
        let rig = triggerRig(root, "step-back", clock: clock, world: world)
        _ = try await rig.scheduler.create(title: "일정 변경 정리", schedule: .once(clock.now.addingTimeInterval(400 * day)),
                                           action: .remind(text: "할 일: 일정 변경 정리"), delivery: .notch)
        _ = try await rig.triggers.create(.calendar(id: "업무", name: "업무", starts: false, changes: true), routine: "일정 변경 정리")

        func storeChanged(at time: String) async throws {
            clock.set(at(time))
            await rig.triggers.calendarChanged()
            clock.advance(MacTriggers.debounce + 1)
            try await settle(rig)
        }

        try await storeChanged(at: "2026-11-21T12:00:00+09:00")
        try require(rig.runs.count == 0, "step back the read before the step back → 0 runs (\(rig.runs.all))")
        world.event("cal-work", MacCalendarItem(id: "edited", title: "어제 회의", start: at("2026-11-20T11:00:00+09:00"),
                                                modified: at("2026-11-21T10:05:00+09:00")))
        clock.set(at("2026-11-21T10:00:00+09:00"))
        clock.advance(6 * 60)
        await rig.triggers.calendarChanged()
        clock.advance(MacTriggers.debounce + 1)
        try await settle(rig)
        let runs = rig.runs.all
        try require(runs.count == 1 && runs[0].contains("어제 회의"), "step back an event edited after the step back → 1 run (\(runs))")
        try require(!runs.contains { $0.contains("어제 통화") }, "step back an untouched event entering the window's past edge → 0 runs (\(runs))")
        try require(!runs.contains { $0.contains("어제 점검") }, "step back an event edited before the last read, outside the step → 0 runs (\(runs))")
        print("PASS calendar step back: an edit made after the clock was set back runs once; an untouched event the step back exposes stays quiet")
    }

    static func calendarSmallStepBackCase(root: URL) async throws {
        let clock = RoutineClock(at("2026-11-21T09:00:00+09:00"), zone: seoul)
        let world = TriggerWorld()
        world.event("cal-work", MacCalendarItem(id: "edited", title: "어제 점심", start: at("2026-11-20T12:00:00+09:00"),
                                                modified: at("2026-11-15T09:00:00+09:00")))
        world.event("cal-work", MacCalendarItem(id: "untouched", title: "어제 산책", start: at("2026-11-20T12:00:00+09:00"),
                                                modified: at("2026-11-17T09:00:00+09:00")))
        let rig = triggerRig(root, "small-step-back", clock: clock, world: world)
        _ = try await rig.scheduler.create(title: "일정 변경 정리", schedule: .once(clock.now.addingTimeInterval(400 * 86_400)),
                                           action: .remind(text: "할 일: 일정 변경 정리"), delivery: .notch)
        _ = try await rig.triggers.create(.calendar(id: "업무", name: "업무", starts: false, changes: true), routine: "일정 변경 정리")
        clock.set(at("2026-11-21T12:00:01+09:00"))
        await rig.triggers.calendarChanged()
        clock.advance(3)
        try await settle(rig)
        try require(rig.runs.count == 0, "small step back the read before the step → 0 runs (\(rig.runs.all))")
        world.event("cal-work", MacCalendarItem(id: "edited", title: "어제 점심", start: at("2026-11-20T12:00:00+09:00"),
                                                modified: at("2026-11-21T11:59:56+09:00")))
        clock.set(at("2026-11-21T11:59:55+09:00"))
        clock.advance(4)
        await rig.triggers.calendarChanged()
        clock.advance(MacTriggers.debounce + 1)
        try await settle(rig)
        let runs = rig.runs.all
        try require(runs.count == 1 && runs[0].contains("어제 점심"), "small step back an edit 3 s before a read 2 s (wall) after the last → 1 run (\(runs))")
        try require(!runs.contains { $0.contains("어제 산책") }, "small step back an untouched event the step exposes → 0 runs (\(runs))")
        print("PASS calendar small step back: an edit older than the step itself still runs once; untouched events stay quiet")
    }

    static func calendarStepBackLateReadCase(root: URL) async throws {
        let day: TimeInterval = 86_400
        do {
            let clock = RoutineClock(at("2026-11-21T09:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            world.event("cal-work", MacCalendarItem(id: "far", title: "두 달 뒤 회의", start: at("2027-01-20T12:00:20+09:00"),
                                                    modified: at("2026-11-15T09:00:00+09:00")))
            world.event("cal-work", MacCalendarItem(id: "far-untouched", title: "두 달 뒤 통화", start: at("2027-01-20T12:00:25+09:00"),
                                                    modified: at("2026-11-17T09:00:00+09:00")))
            let rig = triggerRig(root, "step-back-late", clock: clock, world: world)
            _ = try await rig.scheduler.create(title: "일정 변경 정리", schedule: .once(clock.now.addingTimeInterval(400 * day)),
                                               action: .remind(text: "할 일: 일정 변경 정리"), delivery: .notch)
            _ = try await rig.triggers.create(.calendar(id: "업무", name: "업무", starts: false, changes: true), routine: "일정 변경 정리")
            clock.set(at("2026-11-21T12:00:01+09:00"))
            await rig.triggers.calendarChanged()
            clock.advance(3)
            try await settle(rig)
            try require(rig.runs.count == 0, "late read the read before the step → 0 runs (\(rig.runs.all))")
            clock.set(at("2026-11-21T11:59:55+09:00"))
            clock.advance(1)
            world.event("cal-work", MacCalendarItem(id: "far", title: "두 달 뒤 회의", start: at("2027-01-20T12:00:20+09:00"),
                                                    modified: at("2026-11-21T11:59:56+09:00")))
            clock.advance(34)
            await rig.triggers.calendarChanged()
            clock.advance(MacTriggers.debounce + 1)
            try await settle(rig)
            var runs = rig.runs.all
            try require(runs.count == 1 && runs[0].contains("두 달 뒤 회의"), "late read an edit at 11:59:56 read after wall time caught up → 1 run (\(runs))")
            try require(!runs.contains { $0.contains("두 달 뒤 통화") }, "late read an untouched event the window now reaches → 0 runs (\(runs))")
            clock.advance(10)
            await rig.triggers.calendarChanged()
            clock.advance(MacTriggers.debounce + 1)
            try await settle(rig)
            runs = rig.runs.all
            try require(runs.count == 1, "late read the same edit read again → still 1 run (\(runs))")
        }
        do {
            let clock = RoutineClock(at("2026-11-21T09:00:00+09:00"), zone: seoul)
            let world = TriggerWorld()
            world.event("cal-work", MacCalendarItem(id: "edited", title: "어제 점심", start: at("2026-11-20T12:00:00+09:00"),
                                                    modified: at("2026-11-15T09:00:00+09:00")))
            world.event("cal-work", MacCalendarItem(id: "memo", title: "어제 메모", start: at("2026-11-20T12:00:00+09:00"),
                                                    modified: at("2026-11-21T11:55:00+09:00")))
            world.event("cal-work", MacCalendarItem(id: "untouched", title: "어제 산책", start: at("2026-11-20T12:00:00+09:00"),
                                                    modified: at("2026-11-17T09:00:00+09:00")))
            let rig = triggerRig(root, "step-back-prompt", clock: clock, world: world)
            _ = try await rig.scheduler.create(title: "일정 변경 정리", schedule: .once(clock.now.addingTimeInterval(400 * day)),
                                               action: .remind(text: "할 일: 일정 변경 정리"), delivery: .notch)
            _ = try await rig.triggers.create(.calendar(id: "업무", name: "업무", starts: false, changes: true), routine: "일정 변경 정리")
            clock.set(at("2026-11-21T12:00:01+09:00"))
            await rig.triggers.calendarChanged()
            clock.advance(3)
            try await settle(rig)
            try require(rig.runs.count == 0, "prompt read the read before the step → 0 runs (\(rig.runs.all))")
            clock.set(at("2026-11-21T11:59:55+09:00"))
            clock.advance(1)
            world.event("cal-work", MacCalendarItem(id: "edited", title: "어제 점심", start: at("2026-11-20T12:00:00+09:00"),
                                                    modified: at("2026-11-21T11:59:56+09:00")))
            clock.advance(3)
            await rig.triggers.calendarChanged()
            clock.advance(MacTriggers.debounce + 1)
            try await settle(rig)
            let runs = rig.runs.all
            try require(runs.count == 1 && runs[0].contains("어제 점심"), "prompt read an edit at 11:59:56 after the step → 1 run (\(runs))")
            try require(!runs.contains { $0.contains("어제 메모") }, "prompt read an event edited before the last read → 0 runs (\(runs))")
            try require(!runs.contains { $0.contains("어제 산책") }, "prompt read an untouched event the step exposes → 0 runs (\(runs))")
        }
        print("PASS calendar step back late read: an edit after a few-second step runs once however late it is read; older edits stay quiet")
    }
}
