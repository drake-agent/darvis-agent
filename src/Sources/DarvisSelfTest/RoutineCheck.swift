import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func routinesCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-routines-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try routineScheduleCases()
        try await routineSleepAndZoneCases(root: root)
        try await routineOverlapPauseCases(root: root)
        try await routineDeleteAndTimeoutCases(root: root)
        try await routineToolCases(root: root)
        try await routineHostCases(root: root)
        try await routineStoreFailureCases(root: root)
        try await routineCapAndRestartCases(root: root)
        try await routineStandingRuleCase(root: root)
        try await routineReviewCases(root: root)
        print("ROUTINES OK")
    }

    static func routineReviewCases(root: URL) async throws {
        do {
            let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
            let r = await rig(root, "review-r1", clock: clock)
            let tools = ConversationTools(routines: r.scheduler)
            let first = try await r.scheduler.create(title: "같은 이름", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "a"), delivery: .notch)
            let made = RoutineLog()
            let answer = try await tools.performConfirmed(.routine(.delete("같은 이름")), confirm: { _ in
                try? await r.scheduler.delete(first.id)
                if let second = try? await r.scheduler.create(title: "같은 이름", schedule: .daily(hour: 10, minute: 0), action: .remind(text: "b"), delivery: .notch) {
                    made.add(second.id.uuidString)
                }
                _ = try? await tools.performConfirmed(.routine(.delete("같은 이름")), confirm: { _ in .declined })
                return .accepted
            })
            let left = await r.scheduler.routines()
            try require(left.map(\.id.uuidString) == made.all && answer == "그런 루틴이 없어요",
                        "review-R1 an accepted confirmation acts only on the id it named; B made meanwhile stays (\(answer))")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
            let r = await rig(root, "review-r4", clock: clock)
            let tools = ConversationTools(routines: r.scheduler)
            let a = try await r.scheduler.create(title: "same", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "a"), delivery: .notch)
            let inner = RoutineLog(), asked = RoutineLog()
            let outer = try await tools.performConfirmed(.routine(.delete("same")), confirm: { _ in
                _ = try? await r.scheduler.create(title: "same", schedule: .daily(hour: 10, minute: 0), action: .remind(text: "b"), delivery: .notch)
                let line = (try? await tools.performConfirmed(.routine(.delete("same")), confirm: { _ in asked.add("inner"); return .declined })) ?? "error"
                inner.add(line)
                return .declined
            })
            let left = await r.scheduler.routines()
            try require(left.count == 2 && left.contains { $0.id == a.id } && asked.all.isEmpty && inner.all.first?.contains(a.id.uuidString) == true
                        && outer == ConversationTools.declined, "review-R4 a 2-match delete asks nothing and deletes nothing; A stays after its own decline")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
            let log = RoutineLog()
            let fake = FakeRoutineHost(log: log, cancelDelay: .seconds(3_600))
            let executor = RoutineExecutor(host: fake.host, pollInterval: .milliseconds(20), timeout: .milliseconds(200), cancelWait: .milliseconds(50))
            let r = await rig(root, "review-r2", clock: clock, host: fake.host, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let ask = try await r.scheduler.create(title: "안 끝남", schedule: .every(minutes: 15), action: .ask(prompt: "x"), delivery: .notch)
            try await r.scheduler.test(ask.id)
            let name = "review-R2 after the timeout the run stays in flight until its host task ends; no second task starts"
            try await until("\(name): the timeout cancels the host task") { log.count("cancel") >= 1 }
            let held = ContinuousClock.now + .milliseconds(300)
            var flying = true
            while flying && ContinuousClock.now < held {
                flying = await r.scheduler.snapshot().inFlight.contains(ask.id)
                try await Task.sleep(for: .milliseconds(20))
            }
            if flying { flying = await r.scheduler.snapshot().inFlight.contains(ask.id) }
            try require(flying, "\(name): the run left inFlight after the cancel")
            var refused = false
            do { try await r.scheduler.test(ask.id) } catch { refused = true }
            try require(refused, "\(name): a second test was not refused")
            try require(log.count("submit") == 1, "\(name): \(log.count("submit")) submits, not 1")
        }
        do {
            let clock = RoutineClock(at("2026-11-04T23:00:00Z"), zone: newYork)
            let directory = root.appendingPathComponent("review-r3", isDirectory: true)
            var daily = Routine(title: "서울 9시", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "9시"), createdAt: at("2026-11-04T00:00:00Z"))
            daily.nextFire = at("2026-11-05T00:00:00Z")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try ProtectedFile.replace(directory.appendingPathComponent("routines.json"), with: try JSONEncoder.routines.encode(RoutineState(routines: [daily])), protectionClass: ProtectedFile.untilFirstUnlock)
            let r = await rig(root, "review-r3", clock: clock)
            await r.scheduler.launch()
            let next = await current(r, daily.id)?.nextFire
            try require(next == at("2026-11-05T14:00:00Z") && r.calls.all.isEmpty,
                        "review-R3 launch recomputes a Seoul 09:00 to 09:00 New York (got \(iso(next, .gmt)))")
        }
    }

    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    static let newYork = TimeZone(identifier: "America/New_York")!

    static func at(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: text) else { fatalError("bad fixture date \(text)") }
        return date
    }

    static func iso(_ date: Date?, _ zone: TimeZone) -> String {
        guard let date else { return "nil" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = zone
        return formatter.string(from: date)
    }

    static func routineScheduleCases() throws {
        func routine(_ schedule: RoutineSchedule, created: Date = at("2026-11-01T00:00:00Z")) -> Routine {
            Routine(title: "검사", schedule: schedule, action: .remind(text: "알림"), createdAt: created)
        }
        let daily = routine(.daily(hour: 9, minute: 0))
        try require(daily.next(after: at("2026-11-05T08:59:00+09:00"), in: seoul) == at("2026-11-05T09:00:00+09:00"),
                    "R1 daily 09:00 Seoul after 08:59 → same day 09:00")
        try require(daily.next(after: at("2026-11-05T09:00:00+09:00"), in: seoul) == at("2026-11-06T09:00:00+09:00"),
                    "R1 daily 09:00 Seoul after 09:00 → next day 09:00 (strictly after)")

        let weekly = routine(.weekly(weekdays: [2, 5], hour: 18, minute: 0))
        try require(weekly.next(after: at("2026-11-05T18:00:00+09:00"), in: seoul) == at("2026-11-09T18:00:00+09:00"),
                    "R2 weekly Mon+Thu 18:00: after Thu 18:00 → Mon 18:00 across the week end")
        try require(weekly.next(after: at("2026-11-07T10:00:00+09:00"), in: seoul) == at("2026-11-09T18:00:00+09:00"),
                    "R2 weekly Mon+Thu 18:00: Saturday → Monday")
        try require(weekly.next(after: at("2026-11-09T18:30:00+09:00"), in: seoul) == at("2026-11-12T18:00:00+09:00"),
                    "R2 weekly Mon+Thu 18:00: after Mon 18:30 → Thu")

        let springForward = routine(.daily(hour: 2, minute: 30))
        let spring = springForward.next(after: at("2026-03-08T00:00:00-05:00"), in: newYork)
        try require(spring == at("2026-03-08T03:00:00-04:00"), "R3 New York 02:30 on spring-forward day fires at 03:00 (got \(iso(spring, newYork)))")
        try require(springForward.next(after: spring!, in: newYork) == at("2026-03-09T02:30:00-04:00"),
                    "R3 spring-forward: fires once that day, next is 03-09 02:30")
        let fallBack = routine(.daily(hour: 1, minute: 30))
        let firstFall = fallBack.next(after: at("2026-11-01T00:00:00-04:00"), in: newYork)
        try require(firstFall == at("2026-11-01T01:30:00-04:00"), "R3 New York 01:30 on fall-back day fires at the first 01:30 (EDT)")
        let secondFall = fallBack.next(after: firstFall!, in: newYork)
        try require(secondFall == at("2026-11-02T01:30:00-05:00"),
                    "R3 fall-back: the repeated 01:30 (EST) does not fire again, next is 11-02 (got \(iso(secondFall, newYork)))")

        let created = at("2026-11-05T10:00:00Z")
        let hourly = routine(.every(minutes: 60), created: created)
        try require(hourly.next(after: created, in: seoul) == at("2026-11-05T11:00:00Z"), "R4 every(60) next = +60 min")
        try require(hourly.next(after: at("2026-11-05T11:00:00Z"), in: seoul) == at("2026-11-05T12:00:00Z"), "R4 every(60) then +60 min again")
        let odd = routine(.every(minutes: 15), created: at("2026-11-05T10:00:20Z"))
        try require(odd.next(after: at("2026-11-05T10:00:20Z"), in: seoul) == at("2026-11-05T10:16:00Z"),
                    "R4 every rounds up to the next whole minute")
        try require((try? Routine.validate(.every(minutes: 14), allowTestInterval: false)) == nil
                    && (try? Routine.validate(.every(minutes: 1441), allowTestInterval: false)) == nil
                    && (try? Routine.validate(.every(minutes: 1), allowTestInterval: true)) != nil,
                    "R4 every is 15…1440 minutes for users; 1 only with the test interval")
        let once = routine(.once(at("2026-11-05T18:00:00+09:00")))
        try require(once.next(after: at("2026-11-05T17:00:00+09:00"), in: seoul) == at("2026-11-05T18:00:00+09:00")
                    && once.next(after: at("2026-11-05T18:00:00+09:00"), in: seoul) == nil, "R4 once returns its instant only if after")
        try require(daily.missedCount(from: at("2026-11-05T09:00:00+09:00"), to: at("2026-11-05T14:00:00+09:00"), in: seoul) == 1
                    && daily.missedCount(from: at("2026-11-05T09:00:00+09:00"), to: at("2026-11-07T10:00:00+09:00"), in: seoul) == 3,
                    "R4 missedCount counts the stored occurrence and every one after it up to now")
        let summary = Routine(title: "Darvis 셀프테스트 돌리고 알려 줘", schedule: .daily(hour: 9, minute: 0),
                              action: .agent(prompt: "x", projectPath: "/p"), createdAt: created).summary(in: seoul)
        try require(summary == "매일 09:00 · Darvis 셀프테스트 돌리고 알려 줘 · 노치로 알려요", "summary line: \(summary)")
        let onceSummary = Routine(title: "PR 확인", schedule: .once(at("2026-10-29T18:00:00+09:00")), action: .ask(prompt: "x"),
                                  delivery: .callWindow, createdAt: created).summary(in: seoul)
        try require(onceSummary == "한 번 · 10월 29일 18:00 · PR 확인 · 통화 창으로 알려요", "once summary: \(onceSummary)")
        let everySummary = Routine(title: "점검", schedule: .every(minutes: 60), action: .ask(prompt: "x"), createdAt: created).summary(in: seoul)
        try require(everySummary == "1시간마다 · 점검 · 노치로 알려요", "every summary: \(everySummary)")
    }

    final class RoutineClock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date
        private var zone: TimeZone
        private var ticks: TimeInterval = 0
        init(_ date: Date, zone: TimeZone) { self.date = date; self.zone = zone }
        var now: Date { lock.withLock { date } }
        var timeZone: TimeZone { lock.withLock { zone } }
        var elapsed: TimeInterval { lock.withLock { ticks } }
        func set(_ value: Date) { lock.withLock { date = value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds); ticks += seconds } }
        func setZone(_ value: TimeZone) { lock.withLock { zone = value } }
    }

    final class RoutineLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.withLock { items.append(item) } }
        var all: [String] { lock.withLock { items } }
        func count(_ prefix: String) -> Int { all.filter { $0.hasPrefix(prefix) }.count }
    }

    final class RoutineGates: @unchecked Sendable {
        private let lock = NSLock()
        private var open = false
        func release() { lock.withLock { open = true } }
        func wait() async { while !lock.withLock({ open }) { try? await Task.sleep(for: .milliseconds(10)) } }
    }

    final class FailSwitch: @unchecked Sendable {
        private let lock = NSLock()
        private var failing = false
        private(set) var attempts = 0
        var fail: Bool { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
        lazy var writer: RoutineStore.Writer = { [unowned self] data, url in
            let failing = self.lock.withLock { self.attempts += 1; return self.failing }
            if failing { throw CocoaError(.fileWriteNoPermission) }
            try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
        }
    }

    static func need<T>(_ value: T?, _ label: String = "value present") throws -> T {
        guard let value else { throw CheckError.failed("missing: \(label)") }
        return value
    }

    static func until(_ label: String, seconds: Double = 10, _ condition: @Sendable () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("timed out: \(label)")
    }

    struct RoutineRig {
        let store: RoutineStore
        let scheduler: RoutineScheduler
        let clock: RoutineClock
        let delivered: RoutineLog
        let calls: RoutineLog
        let directory: URL
    }

    static func rig(_ root: URL, _ name: String, clock: RoutineClock, gates: RoutineGates? = nil, host: RoutineHost? = nil,
                    writer: RoutineStore.Writer? = nil, run: RoutineScheduler.Run? = nil,
                    cancelWait: Duration = .seconds(30)) async -> RoutineRig {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let store = RoutineStore(directory: directory, writer: writer)
        let delivered = RoutineLog(), calls = RoutineLog()
        let executor: RoutineScheduler.Run = run ?? { routine, _ in
            calls.add("run \(routine.title)")
            await gates?.wait()
            if case .remind(let text) = routine.action { return RoutineRunResult(outcome: .ok, text: text) }
            return RoutineRunResult(outcome: .ok, text: "끝: \(routine.title)")
        }
        let scheduler = RoutineScheduler(store: store, host: host, now: { clock.now }, timeZone: { clock.timeZone },
                                         allowTestIntervals: true, cancelWait: cancelWait, cancelPoll: .milliseconds(20),
                                         run: { routine, onTask in await executor(routine, onTask) },
                                         deliver: { routine, text in delivered.add("\(routine.title)|\(text)") })
        return RoutineRig(store: store, scheduler: scheduler, clock: clock, delivered: delivered, calls: calls, directory: directory)
    }

    static func runs(_ rig: RoutineRig, _ id: UUID) async -> [RoutineRun] {
        await rig.store.state().runs.filter { $0.routineID == id }.sorted { $0.startedAt < $1.startedAt }
    }

    static func current(_ rig: RoutineRig, _ id: UUID) async -> Routine? {
        await rig.store.state().routines.first { $0.id == id }
    }

    static func idle(_ rig: RoutineRig) async throws {
        try await until("scheduler idle") { await rig.scheduler.snapshot().inFlight.isEmpty }
    }

    static func routineSleepAndZoneCases(root: URL) async throws {
        do {
            let clock = RoutineClock(at("2026-11-05T08:00:00+09:00"), zone: seoul)
            let r = await rig(root, "r5", clock: clock)
            let daily = try await r.scheduler.create(title: "아침 점검", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "점검"), delivery: .notch)
            try require(daily.nextFire == at("2026-11-05T09:00:00+09:00"), "R5 nextFire stored at create")
            clock.set(at("2026-11-05T22:00:00+09:00"))
            await r.scheduler.tick()
            let rows = await runs(r, daily.id)
            try require(rows.count == 1 && rows[0].outcome == .missed && rows[0].missedCount == 1 && rows[0].endedAt != nil,
                        "R5 one missed run with missedCount 1 (the stored occurrence counts)")
            try require(r.calls.all.isEmpty, "R5 no run started")
            try require(r.delivered.all == ["아침 점검|놓친 루틴: 아침 점검 (1번)"], "R5 the missed notice is delivered once")
            let after = await current(r, daily.id)
            try require(after?.nextFire == at("2026-11-06T09:00:00+09:00"), "R5 nextFire is in the future")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T08:50:00+09:00"), zone: seoul)
            let r = await rig(root, "r6", clock: clock)
            let daily = try await r.scheduler.create(title: "아침", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "좋은 아침"), delivery: .notch)
            clock.set(at("2026-11-05T09:30:00+09:00"))
            await r.scheduler.tick()
            await r.scheduler.tick()
            await r.scheduler.wake()
            try await idle(r)
            await r.scheduler.tick()
            let rows = await runs(r, daily.id)
            try require(r.calls.count("run") == 1 && rows.count == 1 && rows[0].outcome == .ok, "R6 exactly one run")
            try require(rows[0].detail.contains("좋은 아침") && rows[0].detail.contains("늦게"), "R6 a run more than 2 min late says so in its detail")
            try require(r.delivered.count("아침|") == 1, "R6 delivered once")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T08:30:00+09:00"), zone: seoul)
            let r = await rig(root, "r7", clock: clock)
            let daily = try await r.scheduler.create(title: "아홉 시", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "9시"), delivery: .notch)
            let instant = at("2026-11-06T12:00:00Z")
            let once = try await r.scheduler.create(title: "한 번", schedule: .once(instant), action: .remind(text: "한 번"), delivery: .notch)
            clock.setZone(newYork)
            await r.scheduler.timeZoneChanged()
            let moved = await current(r, daily.id)
            try require(moved?.nextFire == at("2026-11-05T09:00:00-05:00"), "R7 daily 09:00 recomputed to 09:00 New York")
            try require(await current(r, once.id)?.nextFire == instant, "R7 the once instant is unchanged")
            try require(r.calls.all.isEmpty, "R7 nothing fired on the zone change")
            clock.set(at("2026-11-05T09:00:05-05:00"))
            await r.scheduler.tick(); await r.scheduler.tick()
            try await idle(r)
            try require(r.calls.count("run 아홉 시") == 1, "R7 the New York 09:00 fires once")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T08:00:00+09:00"), zone: seoul)
            let r = await rig(root, "r7b", clock: clock)
            let daily = try await r.scheduler.create(title: "서울 아홉 시", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "9시"), delivery: .notch)
            clock.set(at("2026-11-05T09:00:05+09:00"))
            clock.setZone(newYork)
            await r.scheduler.timeZoneChanged()
            try await idle(r)
            await r.scheduler.tick()
            let r7bRows = await runs(r, daily.id)
            try require(r.calls.count("run") == 1 && r7bRows.count == 1, "R7b exactly one run for that occurrence")
            try require(await current(r, daily.id)?.nextFire == at("2026-11-05T09:00:00-05:00"), "R7b then nextFire = next 09:00 New York")
        }
    }

    static func routineOverlapPauseCases(root: URL) async throws {
        let start = at("2026-11-05T10:00:00Z")
        do {
            let clock = RoutineClock(start, zone: seoul)
            let gates = RoutineGates()
            let r = await rig(root, "r8", clock: clock, gates: gates)
            let every = try await r.scheduler.create(title: "15분", schedule: .every(minutes: 15), action: .ask(prompt: "확인"), delivery: .notch)
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await until("R8 run started") { r.calls.count("run") == 1 }
            clock.advance(15 * 60)
            await r.scheduler.tick()
            let rows = await runs(r, every.id)
            try require(rows.contains { $0.outcome == .skippedOverlap && $0.endedAt != nil } && r.calls.count("run") == 1,
                        "R8 a due occurrence during its run stores skippedOverlap; executor called once")
            try require(await current(r, every.id)?.nextFire == start.addingTimeInterval(45 * 60), "R8 nextFire advanced past the skipped occurrence")
            gates.release()
            try await idle(r)
            try require((await runs(r, every.id)).contains { $0.outcome == .ok }, "R8 the first run still finishes ok")
        }
        do {
            let clock = RoutineClock(start, zone: seoul)
            let gates = RoutineGates()
            let r = await rig(root, "r9", clock: clock, gates: gates)
            let every = try await r.scheduler.create(title: "멈춤", schedule: .every(minutes: 15), action: .ask(prompt: "확인"), delivery: .notch)
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await until("R9 run started") { r.calls.count("run") == 1 }
            _ = try await r.scheduler.pause(every.id)
            gates.release()
            try await idle(r)
            try require((await runs(r, every.id)).last?.outcome == .ok, "R9 the run in flight finishes ok after pause")
            clock.advance(5 * 3600)
            await r.scheduler.tick()
            try require(r.calls.count("run") == 1, "R9 a paused routine never starts")
            do { try await r.scheduler.test(every.id); throw CheckError.failed("R9 test of a paused routine allowed") }
            catch is CheckError { throw CheckError.failed("R9 test of a paused routine allowed") } catch {}
            print("PASS: R9 a paused routine refuses Test")
            let resumed = try await r.scheduler.resume(every.id)
            try require(!resumed.paused && (resumed.nextFire ?? .distantPast) > clock.now, "R9 resume sets nextFire after now")
            await r.scheduler.tick()
            try await idle(r)
            try require(r.calls.count("run") == 1, "R9 resume does not backfill the paused time")
        }
        do {
            let clock = RoutineClock(start, zone: seoul)
            let gates = RoutineGates()
            let r = await rig(root, "r11", clock: clock, gates: gates)
            let daily = try await r.scheduler.create(title: "테스트", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "테스트 알림"), delivery: .notch)
            let before = daily.nextFire
            try await r.scheduler.test(daily.id)
            try await until("R11 run started") { r.calls.count("run") == 1 }
            do { try await r.scheduler.test(daily.id); throw CheckError.failed("R11 second test allowed") }
            catch is CheckError { throw CheckError.failed("R11 second test allowed") } catch {}
            print("PASS: R11 Test is refused while a run is in flight")
            gates.release()
            try await idle(r)
            let rows = await runs(r, daily.id)
            try require(rows.count == 1 && rows[0].test && rows[0].outcome == .ok, "R11 Test stores a test: true run")
            try require(await current(r, daily.id)?.nextFire == before, "R11 Test does not change nextFire")
        }
    }

    final class FakeRoutineHost: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [UUID: TaskRecord] = [:]
        let log: RoutineLog
        let cancelDelay: Duration
        let projects: [String]
        init(log: RoutineLog, cancelDelay: Duration = .milliseconds(300), projects: [String] = []) {
            self.log = log; self.cancelDelay = cancelDelay; self.projects = projects
        }
        func status(_ id: UUID) -> TaskStatus? { lock.withLock { records[id]?.status } }
        var submitted: [TaskRecord] { lock.withLock { Array(records.values) } }
        var host: RoutineHost {
            RoutineHost(submit: { [self] request, standing in
                var record = TaskRecord(kind: request.kind, title: "routine", prompt: request.prompt, target: request.target,
                                        projectPath: request.projectPath, status: .running)
                record.progress = standing ? "standing" : "no-standing"
                lock.withLock { records[record.id] = record }
                log.add("submit \(record.id)")
                return record
            }, cancel: { [self] id in
                log.add("cancel \(id)")
                Task {
                    try? await Task.sleep(for: cancelDelay)
                    log.add("terminal \(id)")
                    lock.withLock { records[id]?.status = .cancelled }
                }
            }, record: { [self] id in lock.withLock { records[id] } },
               changes: { AsyncStream { _ in } }, allowedProjects: { [self] in projects })
        }
    }

    static func routineDeleteAndTimeoutCases(root: URL) async throws {
        let start = at("2026-11-05T10:00:00Z")
        do {
            let clock = RoutineClock(start, zone: seoul)
            let log = RoutineLog()
            let fake = FakeRoutineHost(log: log)
            let executor = RoutineExecutor(host: fake.host, pollInterval: .milliseconds(50))
            let switcher = FailSwitch()
            let writer: RoutineStore.Writer = { data, url in
                let count = (try? JSONDecoder.routines.decode(RoutineState.self, from: data))?.routines.count ?? -1
                log.add("write routines=\(count)")
                try switcher.writer(data, url)
            }
            let r = await rig(root, "r10", clock: clock, host: fake.host, writer: writer, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let every = try await r.scheduler.create(title: "질문", schedule: .every(minutes: 15), action: .ask(prompt: "PR 확인"), delivery: .notch)
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await until("R10 task submitted") { (await runs(r, every.id)).first?.taskID != nil }
            let taskID = try need((await runs(r, every.id)).first?.taskID)
            try await r.scheduler.delete(every.id)
            let entries = log.all
            let cancelAt = entries.firstIndex(of: "cancel \(taskID)")
            let terminalAt = entries.firstIndex(of: "terminal \(taskID)")
            let removedAt = entries.lastIndex(of: "write routines=0")
            try require(cancelAt != nil, "R10 HostClient.cancel is called with the run's taskID")
            try require(terminalAt != nil && removedAt != nil && terminalAt! < removedAt!, "R10 the host record is terminal before the routine is removed")
            let rows = await runs(r, every.id)
            let gone = await current(r, every.id) == nil
            try require(rows.count == 1 && rows[0].outcome == .cancelled && gone, "R10 the run is stored cancelled; the routine is gone")
            let deliveredBefore = r.delivered.all.count
            try await Task.sleep(for: .milliseconds(300))
            clock.advance(24 * 3600)
            await r.scheduler.tick()
            let laterRows = await runs(r, every.id)
            try require(r.delivered.all.count == deliveredBefore && laterRows.count == 1, "R10 nothing fires or is delivered afterwards")
        }
        do {
            let clock = RoutineClock(start, zone: seoul)
            let log = RoutineLog()
            let fake = FakeRoutineHost(log: log, cancelDelay: .milliseconds(200))
            let executor = RoutineExecutor(host: fake.host, pollInterval: .milliseconds(50), timeout: .seconds(1))
            let r = await rig(root, "r10b", clock: clock, host: fake.host, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let every = try await r.scheduler.create(title: "오래", schedule: .every(minutes: 15), action: .ask(prompt: "오래 걸림"), delivery: .notch)
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await until("R10b submitted") { log.count("submit") == 1 }
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try require(log.count("submit") == 1, "R10b the next occurrence does not start while the timed-out run is still in flight")
            try await idle(r)
            let first = await runs(r, every.id).filter { $0.outcome != .skippedOverlap }
            try require(log.count("cancel") == 1 && fake.submitted.allSatisfy { $0.status == .cancelled }, "R10b the host record is cancelled")
            try require(first.count == 1 && first[0].outcome == .failed && first[0].detail.contains("20분 안에 끝나지 않았어요"), "R10b the run is stored failed")
            let finished = try need(first[0].endedAt)
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await until("R10b next run") { log.count("submit") == 2 }
            let second = await runs(r, every.id).filter { $0.outcome != .skippedOverlap }.last
            try require((second?.startedAt ?? .distantPast) >= finished, "R10b the next occurrence starts only after that")
        }
    }

    final class FakeRoutines: RoutineControlling, @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Routine] = []
        var projects: [String] = []
        var created: Int { lock.withLock { items.count } }
        func create(title: String, schedule: RoutineSchedule, action: RoutineAction, delivery: RoutineDelivery) async throws -> Routine {
            let routine = Routine(title: title, schedule: schedule, action: action, delivery: delivery, createdAt: Date())
            lock.withLock { items.append(routine) }
            return routine
        }
        func routines() async -> [Routine] { lock.withLock { items } }
        func currentRoutines() -> [Routine] { lock.withLock { items } }
        func pause(_ id: UUID) async throws -> Routine { throw DarvisError.invalidRequest }
        func resume(_ id: UUID) async throws -> Routine { throw DarvisError.invalidRequest }
        func delete(_ id: UUID) async throws { lock.withLock { items.removeAll { $0.id == id } } }
        func test(_ id: UUID) async throws {}
        func allowedProjects() async -> [String] { projects }
    }

    static func createArguments(_ overrides: [String: Any] = [:]) -> [String: Any] {
        var arguments: [String: Any] = ["title": "Darvis 셀프테스트 돌리고 알려 줘", "schedule": "daily", "at": "09:00", "weekdays": [Int](),
                                        "minutes": 0, "action": "remind", "text": "셀프테스트 돌릴 시간", "project": "", "deliver": "notch"]
        for (key, value) in overrides { arguments[key] = value }
        return arguments
    }

    static func routineToolCases(root: URL) async throws {
        func names(_ definitions: [[String: Any]]) -> Set<String> { Set(definitions.compactMap { $0["name"] as? String }) }
        let fake = FakeRoutines()
        let tools = ConversationTools(routines: fake)
        let call = try ConversationTools.parse("create_routine", arguments: createArguments())
        let answer = try await tools.performConfirmed(call, confirm: nil)
        try require(answer == "매일 09:00 · Darvis 셀프테스트 돌리고 알려 줘 · 노치로 알려요" && fake.created == 1,
                    "R12 create_routine returns the exact summary line (\(answer))")
        let iphone = try await tools.performConfirmed(try ConversationTools.parse("create_routine", arguments: createArguments(["deliver": "iphone"])), confirm: nil)
        try require(iphone == "아이폰으로 보내기는 아직 못 해요. 노치나 통화 창으로 알려 드릴게요." && fake.created == 1,
                    "R12 deliver: iphone → the refusal line, nothing created")
        do { _ = try await tools.performConfirmed(try ConversationTools.parse("create_routine", arguments: createArguments(["at": "25:00"])), confirm: nil)
             throw CheckError.failed("R12 bad time accepted") }
        catch is CheckError { throw CheckError.failed("R12 bad time accepted") }
        catch { try require(!error.localizedDescription.isEmpty && fake.created == 1, "R12 bad arguments → a Korean reason, nothing created") }
        let plain = ConversationTools()
        try require(names(plain.lunaDefinitions).isDisjoint(with: ConversationTools.routineNames)
                    && names(plain.mcpDefinitions).isDisjoint(with: ConversationTools.routineNames), "R12 routine tools are absent when routines is nil")
        try require(names(tools.lunaDefinitions).isSuperset(of: ConversationTools.routineNames)
                    && names(tools.mcpDefinitions).isSuperset(of: ConversationTools.routineNames), "R12 routine tools are offered with a RoutineControlling")

        let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
        let r = await rig(root, "r22", clock: clock)
        let routineTools = ConversationTools(routines: r.scheduler)
        let asked = RoutineLog()
        func delete(_ target: String, answer: ConversationConfirmation, meanwhile: (@Sendable () async -> Void)? = nil) async throws -> String {
            try await routineTools.performConfirmed(.routine(.delete(target)), confirm: { approval in
                asked.add(approval.command ?? "")
                await meanwhile?()
                return answer
            })
        }
        let none = try await delete("없는 루틴", answer: .accepted)
        try require(none == "그런 루틴이 없어요" && asked.all.isEmpty, "R22 0 matches → no confirmation, nothing changed")
        let twinA = try await r.scheduler.create(title: "쌍둥이", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "a"), delivery: .notch)
        let twinB = try await r.scheduler.create(title: "쌍둥이", schedule: .daily(hour: 10, minute: 0), action: .remind(text: "b"), delivery: .notch)
        let two = try await delete("쌍둥이", answer: .accepted)
        let afterTwo = await r.scheduler.routines()
        try require(asked.all.isEmpty && two.contains(twinA.id.uuidString) && two.contains(twinB.id.uuidString)
                    && afterTwo.count == 2, "R22 2 matches → a line listing both ids, no confirmation, nothing changed")
        let pauseTwo = try await routineTools.performConfirmed(.routine(.pause("쌍둥이")), confirm: nil)
        let afterPause = await r.scheduler.routines()
        try require(pauseTwo.contains(twinA.id.uuidString) && afterPause.allSatisfy { !$0.paused },
                    "R22 pause_routine by a 2-match title → nothing changed")
        let single = try await r.scheduler.create(title: "하나", schedule: .daily(hour: 11, minute: 0), action: .remind(text: "c"), delivery: .notch)
        _ = try await delete("하나", answer: .declined)
        let afterDecline = await r.scheduler.routines()
        try require(asked.all == ["루틴 지우기: \(single.summary)"] && afterDecline.contains { $0.id == single.id },
                    "R22 exactly 1 match → one confirmation naming its summary; declined → kept")
        let created = RoutineLog()
        _ = try await delete("하나", answer: .accepted, meanwhile: {
            if let twin = try? await r.scheduler.create(title: "하나", schedule: .daily(hour: 12, minute: 0), action: .remind(text: "d"), delivery: .notch) {
                created.add(twin.id.uuidString)
            }
        })
        let left = await r.scheduler.routines()
        try require(!left.contains { $0.id == single.id } && left.contains { $0.id.uuidString == created.all.first },
                    "R22 accepted → removed by id; a routine created meanwhile with the same title stays")
    }

    static func confirmingHost(_ root: URL, _ name: String, window: TimeInterval, calls: RoutineLog) throws -> (HostClient, TaskStore) {
        let tools = ConversationTools(confirmationWindow: window) { call in calls.add("\(call)"); return "입력 완료" }
        let conversation = LocalConversation(responder: { _, _, _, _ in
            try await tools.performConfirmed(.write("안녕 Darvis"), confirm: ConversationTools.confirmation)
        }, weather: { _ in throw DarvisError.invalidRequest })
        let store = try TaskStore(directory: root.appendingPathComponent(name))
        return (HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root.appendingPathComponent(name)), store)
    }

    static var routineCodexFixture: String { #"""
#!/usr/bin/python3
import json,sys
def emit(v): print(json.dumps(v),flush=True)
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method=='thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method=='turn/start':
        emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
        emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':'turn','delta':'셀프테스트 통과'}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'completed'}}})
"""# }

    static func routineHostCases(root: URL) async throws {
        let start = at("2026-11-05T10:00:00Z")
        do {
            let calls = RoutineLog()
            let (host, store) = try confirmingHost(root, "r13-host", window: 1.5, calls: calls)
            let executor = RoutineExecutor(host: RoutineHost.live(client: host, store: store), pollInterval: .milliseconds(100))
            let clock = RoutineClock(start, zone: seoul)
            let r = await rig(root, "r13", clock: clock, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let ask = try await r.scheduler.create(title: "편집기", schedule: .every(minutes: 15), action: .ask(prompt: "텍스트 편집기에 인사 써 줘"), delivery: .notch)
            try await r.scheduler.test(ask.id)
            try await idle(r)
            let row = try need(await runs(r, ask.id).last)
            try require(calls.all.isEmpty, "R13 the tool's perform is never called when nobody answers")
            try require(row.detail.contains(ConversationTools.expired), "R13 the run's detail contains the expiry text (\(row.detail))")
            try require(row.outcome == .needsYou && row.askedApproval?.contains("텍스트 편집기에 입력") == true, "R13 the run is stored needsYou with askedApproval")
            try require(r.delivered.all.last?.split(separator: "|", maxSplits: 1).last?.hasPrefix("확인 요청이 있었어요") == true,
                        "R13 the delivery starts with 확인 요청이 있었어요")
            let record = try need(await store.get(try need(row.taskID)))
            try require(record.prompt.hasPrefix("[루틴 · 편집기] "), "R13 the turn's prompt carries the routine prefix")
        }
        do {
            let calls = RoutineLog()
            let conversation = LocalConversation(responder: { _, _, _, _ in
                guard let confirm = ConversationTools.confirmation else { return "확인 창 없음" }
                for _ in 0..<2 {
                    var approval = CodexApprovalRequest(kind: .browser, command: "클릭: 저장 버튼", cwd: CallApproval.screenTarget,
                                                        reason: "루틴 검사", expiresAt: Date().addingTimeInterval(60))
                    approval.standing = "click|com.apple.TextEdit|저장"
                    guard try await confirm(approval) == .accepted else { return "거절됨" }
                    calls.add("click")
                }
                return "두 번 눌렀어요"
            }, weather: { _ in throw DarvisError.invalidRequest })
            let store = try TaskStore(directory: root.appendingPathComponent("r15-host"))
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root.appendingPathComponent("r15-host"))
            let executor = RoutineExecutor(host: RoutineHost.live(client: host, store: store), pollInterval: .milliseconds(100))
            let clock = RoutineClock(start, zone: seoul)
            let r = await rig(root, "r15", clock: clock, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let ask = try await r.scheduler.create(title: "두 번", schedule: .every(minutes: 15), action: .ask(prompt: "텍스트 편집기에 인사 써 줘"), delivery: .notch)
            for (index, decision) in [CodexApprovalDecision.acceptForSession, .decline].enumerated() {
                try await r.scheduler.test(ask.id)
                try await until("R15 run \(index + 1) taskID") { let rows = await runs(r, ask.id); return rows.count == index + 1 && rows.last?.taskID != nil }
                let taskID = try need(await runs(r, ask.id).last?.taskID)
                try await until("R15 run \(index + 1) asks") { await store.get(taskID)?.pendingApproval != nil }
                let approval = try need(await store.get(taskID)?.pendingApproval)
                print("PASS: R15 run \(index + 1) raises its own confirmation")
                _ = try await host.decideApproval(taskID, submission: .init(approval: approval, decision: decision))
                try await idle(r)
            }
            try require(calls.all.count == 2, "R15 run 1's 이 작업 동안 계속 covered only run 1's second click; run 2 asked again")
        }
        do {
            let project = root.appendingPathComponent("r16-project", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let script = root.appendingPathComponent("r16-codex")
            try Data(routineCodexFixture.utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let store = try TaskStore(directory: root.appendingPathComponent("r16-host"))
            let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: root.appendingPathComponent("r16-rules"))
            var live = RoutineHost.live(client: host, store: store)
            live.changes = { AsyncStream { _ in } }
            let executor = RoutineExecutor(host: live, pollInterval: .milliseconds(200))
            let clock = RoutineClock(start, zone: seoul)
            let r = await rig(root, "r16", clock: clock, host: live, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let tools = ConversationTools(routines: r.scheduler)
            let answer = try await tools.performConfirmed(try ConversationTools.parse("create_routine", arguments: createArguments([
                "action": "agent", "text": "Darvis 셀프테스트를 돌리고 결과를 알려 줘", "project": project.path])), confirm: nil)
            try require(answer.hasPrefix("매일 09:00 · "), "R16 create_routine makes an agent routine in an allowed project (\(answer))")
            let refused = try? await tools.performConfirmed(try ConversationTools.parse("create_routine", arguments: createArguments([
                "action": "agent", "project": root.appendingPathComponent("elsewhere").path])), confirm: nil)
            let made = await r.scheduler.routines()
            try require(refused == nil && made.count == 1, "R16 a project outside allowedProjects is refused")
            let agent = try need(await r.scheduler.routines().first)
            try await r.scheduler.test(agent.id)
            try await idle(r)
            let row = try need(await runs(r, agent.id).last)
            let records = await store.all().filter { $0.kind == .codex }
            try require(records.count == 1 && records[0].projectPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                        == project.resolvingSymlinksInPath().path, "R16 one .codex record with that projectPath")
            try require(row.outcome == .ok && row.detail.contains("셀프테스트 통과"), "R16 run ok, the result is in its detail (\(row.outcome) \(row.detail))")
            try require(r.delivered.all.last?.contains("셀프테스트 통과") == true, "R16 the result is delivered")
            print("PASS: R16 the run finished with no change notification (store polling)")
        }
        do {
            let project = root.appendingPathComponent("r17-project", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let script = root.appendingPathComponent("r17-codex")
            try Data(approvalFixture.utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let store = try TaskStore(directory: project)
            let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: root.appendingPathComponent("r17-rules"))
            var live = RoutineHost.live(client: host, store: store)
            live.changes = { AsyncStream { _ in } }
            let executor = RoutineExecutor(host: live, pollInterval: .seconds(3))
            let clock = RoutineClock(start, zone: seoul)
            let r = await rig(root, "r17", clock: clock, host: live, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
            let agent = try await r.scheduler.create(title: "빠른 승인", schedule: .daily(hour: 9, minute: 0),
                                                     action: .agent(prompt: "command", projectPath: project.path), delivery: .notch)
            try await r.scheduler.test(agent.id)
            try await until("R17 approval") { await store.all().contains { $0.pendingApproval != nil } }
            let waiting = try need(await store.all().first { $0.pendingApproval != nil })
            _ = try await host.decideApproval(waiting.id, submission: .init(approval: waiting.pendingApproval!, decision: .accept))
            try await until("R17 record terminal") { await store.get(waiting.id)?.status.isTerminal == true }
            try await idle(r)
            let row = try need(await runs(r, agent.id).last)
            try require(row.askedApproval != nil && row.outcome == .needsYou, "R17 askedApproval is still set from approvalHistory")
        }
    }

    static func routineStoreFailureCases(root: URL) async throws {
        do {
            let directory = root.appendingPathComponent("r14", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("routines.json")
            let bytes = Data("{\"routines\": [ not json".utf8)
            try bytes.write(to: file)
            let store = RoutineStore(directory: directory)
            let state = await store.state()
            let health = await store.health()
            try require(state.routines.isEmpty && state.runs.isEmpty && health == .damaged, "R14 a damaged file opens empty")
            do { _ = try await store.apply { $0.routines.append(Routine(title: "x", schedule: .daily(hour: 1, minute: 0), action: .remind(text: "x"), createdAt: Date())) }
                 throw CheckError.failed("R14 write allowed") }
            catch is CheckError { throw CheckError.failed("R14 write allowed") } catch {}
            try require(try Data(contentsOf: file) == bytes, "R14 file bytes unchanged, writes refused")
        }
        let start = at("2026-11-05T08:00:00+09:00")
        do {
            let clock = RoutineClock(start, zone: seoul)
            let switcher = FailSwitch()
            let r = await rig(root, "r18", clock: clock, writer: switcher.writer)
            let daily = try await r.scheduler.create(title: "저장 실패", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), delivery: .notch)
            let file = r.directory.appendingPathComponent("routines.json")
            let onDisk = try Data(contentsOf: file)
            clock.set(at("2026-11-05T09:01:00+09:00"))
            switcher.fail = true
            await r.scheduler.tick()
            try await Task.sleep(for: .milliseconds(100))
            try require(r.calls.all.isEmpty, "R18 the executor is never called")
            try require(await current(r, daily.id)?.nextFire == daily.nextFire && (try Data(contentsOf: file)) == onDisk, "R18 nextFire unchanged in memory and on disk")
            try require(r.delivered.all == ["저장 실패|루틴 기록 저장 실패: 저장 실패 · 루틴을 멈췄어요"], "R18 one 루틴 기록 저장 실패 notice")
            switcher.fail = false
            do { _ = try await r.scheduler.create(title: "y", schedule: .daily(hour: 1, minute: 0), action: .remind(text: "y"), delivery: .notch)
                 throw CheckError.failed("R18 later write allowed") }
            catch is CheckError { throw CheckError.failed("R18 later write allowed") } catch {}
            await r.scheduler.tick()
            try require(r.calls.all.isEmpty && (try Data(contentsOf: file)) == onDisk, "R18 every later write is refused")
            let reopened = await rig(root, "r18", clock: clock)
            await reopened.scheduler.tick()
            try await idle(reopened)
            await reopened.scheduler.tick()
            try require(reopened.calls.count("run") == 1, "R18 reopening the untouched file: the occurrence is still due and runs exactly once")
        }
        do {
            let clock = RoutineClock(start, zone: seoul)
            let switcher = FailSwitch()
            let r = await rig(root, "r18b", clock: clock, writer: switcher.writer)
            let daily = try await r.scheduler.create(title: "놓침 실패", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), delivery: .notch)
            clock.set(at("2026-11-05T22:00:00+09:00"))
            switcher.fail = true
            await r.scheduler.tick()
            let missedRows = await runs(r, daily.id)
            let missedFire = await current(r, daily.id)?.nextFire
            try require(missedRows.isEmpty && missedFire == daily.nextFire
                        && r.delivered.all == ["놓침 실패|루틴 기록 저장 실패: 놓침 실패 · 루틴을 멈췄어요"], "R18 a failed missed write: no row, no advance")
        }
        do {
            let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
            let switcher = FailSwitch()
            let gates = RoutineGates()
            let r = await rig(root, "r18c", clock: clock, gates: gates, writer: switcher.writer)
            let every = try await r.scheduler.create(title: "겹침 실패", schedule: .every(minutes: 15), action: .ask(prompt: "x"), delivery: .notch)
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await until("R18c run") { r.calls.count("run") == 1 }
            let fire = await current(r, every.id)?.nextFire
            clock.advance(15 * 60)
            switcher.fail = true
            await r.scheduler.tick()
            let overlapRows = await runs(r, every.id)
            let overlapFire = await current(r, every.id)?.nextFire
            try require(!overlapRows.contains { $0.outcome == .skippedOverlap } && overlapFire == fire,
                        "R18 a failed skippedOverlap write: no row, no advance")
            gates.release()
            try await idle(r)
        }
        let failure = "루틴을 저장하지 못했어요. 바뀐 것은 없어요."
        for step in ["create", "pause", "resume", "delete"] {
            let clock = RoutineClock(start, zone: seoul)
            let switcher = FailSwitch()
            let r = await rig(root, "r19-\(step)", clock: clock, writer: switcher.writer)
            let routine = try await r.scheduler.create(title: "실패 \(step)", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), delivery: .notch)
            if step == "resume" { _ = try await r.scheduler.pause(routine.id) }
            let file = r.directory.appendingPathComponent("routines.json")
            let bytes = try Data(contentsOf: file)
            let memory = await r.store.state()
            switcher.fail = true
            var message = ""
            do {
                switch step {
                case "create": _ = try await r.scheduler.create(title: "새것", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), delivery: .notch)
                case "pause": _ = try await r.scheduler.pause(routine.id)
                case "resume": _ = try await r.scheduler.resume(routine.id)
                default: try await r.scheduler.delete(routine.id)
                }
            } catch { message = error.localizedDescription }
            try require(message == failure, "R19 \(step): the Korean failure line is returned (\(message))")
            try require(await r.store.state() == memory && (try Data(contentsOf: file)) == bytes, "R19 \(step): in-memory list and file unchanged")
            switcher.fail = false
            do { _ = try await r.scheduler.create(title: "다음", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "x"), delivery: .notch)
                 throw CheckError.failed("R19 \(step): store not blocked") }
            catch is CheckError { throw CheckError.failed("R19 \(step): store not blocked") } catch {}
            let fresh = RoutineStore(directory: r.directory)
            _ = try await fresh.apply { $0.routines.append(Routine(title: "새 창", schedule: .daily(hour: 1, minute: 0), action: .remind(text: "x"), createdAt: Date())) }
            try require(await fresh.state().routines.count == memory.routines.count + 1, "R19 \(step): a new store on that file accepts writes")
        }
    }

    static func routineCapAndRestartCases(root: URL) async throws {
        do {
            let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
            let gates = RoutineGates()
            let r = await rig(root, "r20", clock: clock, gates: gates)
            let a = try await r.scheduler.create(title: "긴 A", schedule: .every(minutes: 15), action: .ask(prompt: "a"), delivery: .notch)
            let b = try await r.scheduler.create(title: "긴 B", schedule: .every(minutes: 15), action: .ask(prompt: "b"), delivery: .notch)
            let others = (0..<25).map { _ in UUID() }
            let future = clock.now.addingTimeInterval(86_400)
            _ = try await r.store.apply { state in
                for index in 0..<RoutineStore.maxRuns {
                    let time = future.addingTimeInterval(Double(index))
                    state.runs.append(RoutineRun(routineID: others[index % 25], routineTitle: "지운 루틴", scheduledFor: time, startedAt: time, endedAt: time, outcome: .ok, detail: "ok"))
                }
            }
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await until("R20 both in flight") { r.calls.count("run") == 2 }
            let inFlight = Set(await r.store.state().runs.filter { $0.endedAt == nil }.map(\.id))
            try require(inFlight.count == 2, "R20 two pre-run rows in flight")
            for _ in 0..<(RoutineStore.maxRunsPerRoutine + 5) { clock.advance(15 * 60); await r.scheduler.tick() }
            let state = await r.store.state()
            try require(inFlight.isSubset(of: Set(state.runs.map(\.id))), "R20 the 2 in-flight rows are never evicted")
            try require(state.runs.count == RoutineStore.maxRuns + 2 && state.runs.filter { $0.routineID == a.id }.count <= RoutineStore.maxRunsPerRoutine, "R20 caps: all finished + 2 in flight, the per-routine cap (\(state.runs.count) rows, \(state.runs.filter { $0.routineID == a.id }.count) for A)")
            try require(state.runs.filter { others.contains($0.routineID) }.count == RoutineStore.maxRuns && !state.runs.contains { $0.outcome == .skippedOverlap },
                        "R20 only the oldest finished rows are dropped")
            _ = try await r.store.apply { state in state.runs.removeAll { others.contains($0.routineID) && $0.startedAt < future.addingTimeInterval(10) } }
            gates.release()
            try await idle(r)
            let done = await r.store.state().runs.filter { inFlight.contains($0.id) }
            try require(done.count == 2 && done.allSatisfy { $0.outcome == .ok && $0.endedAt != nil }
                        && Set(done.map(\.routineID)) == [a.id, b.id], "R20 each finish updates its own row")
        }
        for failingLaunch in [false, true] {
            let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
            let directory = root.appendingPathComponent("r21-\(failingLaunch)", isDirectory: true)
            let created = clock.now.addingTimeInterval(-3_600)
            let due = clock.now.addingTimeInterval(-60)
            var agentA = Routine(title: "에이전트 A", schedule: .every(minutes: 15), action: .agent(prompt: "a", projectPath: "/tmp/a"), createdAt: created)
            var agentB = Routine(title: "에이전트 B", schedule: .every(minutes: 15), action: .agent(prompt: "b", projectPath: "/tmp/b"), createdAt: created)
            var remind = Routine(title: "알림 C", schedule: .every(minutes: 15), action: .remind(text: "c"), createdAt: created)
            agentA.nextFire = due; agentB.nextFire = due; remind.nextFire = due
            let earlier = clock.now.addingTimeInterval(-1_000)
            let cut = RoutineRun.unfinishedDetail
            let state = RoutineState(routines: [agentA, agentB, remind], runs: [
                RoutineRun(routineID: agentA.id, routineTitle: agentA.title, scheduledFor: earlier, startedAt: earlier, outcome: .failed, taskID: UUID(), detail: cut),
                RoutineRun(routineID: agentB.id, routineTitle: agentB.title, scheduledFor: earlier, startedAt: earlier, outcome: .failed, detail: cut),
                RoutineRun(routineID: remind.id, routineTitle: remind.title, scheduledFor: earlier, startedAt: earlier, outcome: .failed, detail: cut)])
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try ProtectedFile.replace(directory.appendingPathComponent("routines.json"), with: try JSONEncoder.routines.encode(state), protectionClass: ProtectedFile.untilFirstUnlock)
            let switcher = FailSwitch()
            switcher.fail = failingLaunch
            let r = await rig(root, "r21-\(failingLaunch)", clock: clock, writer: switcher.writer)
            await r.scheduler.launch()
            try await idle(r)
            if failingLaunch {
                try require(r.calls.all.isEmpty, "R21 a failing write at launch: no run of any routine starts")
                continue
            }
            let disk = try JSONDecoder.routines.decode(RoutineState.self, from: Data(contentsOf: directory.appendingPathComponent("routines.json")))
            let pausedA = disk.routines.first { $0.id == agentA.id }, pausedB = disk.routines.first { $0.id == agentB.id }
            try require(pausedA?.paused == true && pausedB?.paused == true && pausedA?.note == RoutineScheduler.launchPauseNote,
                        "R21 both .agent routines (taskID set and taskID nil) are paused on disk with the note")
            try require(r.delivered.count("에이전트 A|루틴 멈춤: 에이전트 A · 앱 종료로 이전 실행 확인 필요") == 1
                        && r.delivered.count("에이전트 B|루틴 멈춤") == 1, "R21 one 루틴 멈춤 notice per paused routine")
            let rowA = disk.runs.first { $0.routineID == agentA.id }
            try require(rowA?.outcome == .failed && rowA?.detail == cut, "R21 the cut-off row reads failed 앱 종료로 끝나지 않음")
            try require(disk.routines.first { $0.id == remind.id }?.paused == false && r.calls.all == ["run 알림 C"], "R21 the .remind routine is not paused and runs once")
            for _ in 0..<3 { clock.advance(15 * 60); await r.scheduler.tick(); try await idle(r) }
            try require(r.calls.count("run 에이전트") == 0, "R21 no run of a paused .agent routine at any later tick")
            _ = try await r.scheduler.resume(agentA.id)
            try require(await current(r, agentA.id)?.note == nil, "R21 Resume clears the note")
            clock.advance(15 * 60)
            await r.scheduler.tick()
            try await idle(r)
            try require(r.calls.count("run 에이전트 A") == 1, "R21 after Resume the .agent routine runs at its next occurrence")
        }
    }

    static func routineStandingRuleCase(root: URL) async throws {
        let project = root.appendingPathComponent("r23-project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("r23-codex")
        try Data(approvalFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: project)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: project)
        try await host.addApprovalRule(kind: .command, command: "swift", folder: project)
        let typed = try await host.submit(.init(kind: .codex, prompt: "command", projectPath: project.path))
        let control = try await inputRecord(store, id: typed.id) { $0.status.isTerminal || $0.pendingApproval != nil }
        try require(control.status == .completed && control.approvalHistory?.first?.automatic == true, "R23 control: a typed .codex task auto-accepts by the rule")
        try? FileManager.default.removeItem(at: project.appendingPathComponent("effect"))
        let executor = RoutineExecutor(host: RoutineHost.live(client: host, store: store), pollInterval: .milliseconds(100))
        let clock = RoutineClock(at("2026-11-05T10:00:00Z"), zone: seoul)
        let r = await rig(root, "r23", clock: clock, host: RoutineHost.live(client: host, store: store), run: { routine, onTask in await executor.run(routine, onTask: onTask) })
        let agent = try await r.scheduler.create(title: "규칙 없음", schedule: .daily(hour: 9, minute: 0),
                                                 action: .agent(prompt: "command", projectPath: project.path), delivery: .notch)
        try await r.scheduler.test(agent.id)
        try await until("R23 routine task") { (await runs(r, agent.id)).last?.taskID != nil }
        let taskID = try need(await runs(r, agent.id).last?.taskID)
        let waiting = try await inputRecord(store, id: taskID) { $0.status.isTerminal || $0.pendingApproval != nil }
        try require(waiting.pendingApproval != nil && !(waiting.approvalHistory ?? []).contains { $0.automatic == true },
                    "R23 the routine run raises pendingApproval with no automatic entry")
        _ = try await host.decideApproval(taskID, submission: .init(approval: waiting.pendingApproval!, decision: .decline))
        try await idle(r)
        let row = try need(await runs(r, agent.id).last)
        try require(await store.get(taskID)?.status == .completed && !FileManager.default.fileExists(atPath: project.appendingPathComponent("effect").path),
                    "R23 declined: the fake script completes and its effect file is not written")
        try require(row.outcome == .needsYou && row.askedApproval != nil, "R23 the run is stored needsYou with askedApproval")
    }
}
