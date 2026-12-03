import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost

enum LeaseTag { @TaskLocal static var current = "-" }

actor LeaseRecordingDriver: ComputerDriver {
    struct Event: Sendable { let tag: String; let kind: String; let at: ContinuousClock.Instant }
    private(set) var events: [Event] = []
    let mapping = ScreenMapping(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), imageWidth: 1440, imageHeight: 900)
    private func record(_ kind: String) { events.append(Event(tag: LeaseTag.current, kind: kind, at: ContinuousClock.now)) }

    func accessibilityTrusted() async -> Bool { true }
    func openAccessibilitySettings() async {}
    func screenRecordingAllowed() async -> Bool { true }
    func requestScreenRecording() async {}
    func capture(maximumLongSide: Int) async throws -> ScreenCapture { ScreenCapture(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), mapping: mapping) }
    func elements(at point: CGPoint) async -> [ComputerElement]? { [ComputerElement(role: "AXStaticText", texts: ["글"])] }
    func focusedElement() async -> ComputerElement? { ComputerElement(role: "AXTextField") }
    func click(_ point: CGPoint) async throws { record("click") }
    func type(_ chunk: String) async throws { record("type") }
    func press(_ key: ComputerKey) async throws { record("press") }
    func openApp(_ name: String) async throws -> String { record("open"); return name }
    func recognizeText() async throws -> [ScreenTextLine] { [ScreenTextLine(text: "첫 줄", rect: CGRect(x: 10, y: 10, width: 100, height: 20))] }
    func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws { record("scroll") }
}

extension SelfTest {
    static let leaseBusyA = "다른 작업(작업A)이 화면을 쓰고 있어 기다리다 멈췄어요."
    static let leaseCancelled = "멈춘 작업이라 화면을 더 쓰지 않아요."
    static let leaseFreshLook = "멈춘 뒤 화면이 바뀌었을 수 있어요. 먼저 look_at_screen으로 다시 보세요."
    static let leaseStopped = "멈추라고 하셔서 남은 동작은 하지 않았어요."
    static let leaseLongText = String(repeating: "abcdefghij", count: 16)

    struct LeaseRun: Sendable {
        let text: String
        let success: Bool
        let started: ContinuousClock.Instant
        let ended: ContinuousClock.Instant
        var seconds: Double { Self.seconds(ended - started) }
        static func seconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
    }

    static func leaseOwner(_ id: String, _ label: String? = nil, parent: String? = nil) -> ScreenWorkOwner {
        ScreenWorkOwner(id: id, parentID: parent, label: label ?? "작업\(id)")
    }

    static func leaseControl(_ driver: LeaseRecordingDriver, waitLimit: Duration = .milliseconds(400), idleRelease: Duration = .seconds(5)) -> ComputerControl {
        ComputerControl(driver: driver, lease: ScreenInputLease(waitLimit: waitLimit, idleRelease: idleRelease),
                        typingPause: .milliseconds(20), lookSettle: .zero)
    }

    static func leaseRun(_ control: ComputerControl, _ owner: ScreenWorkOwner, _ call: ComputerCall) async -> LeaseRun {
        let started = ContinuousClock.now
        do {
            let outcome = try await LeaseTag.$current.withValue(owner.id) {
                try await control.perform(call, prompt: "화면 작업", confirm: nil, owner: owner)
            }
            return LeaseRun(text: outcome.text, success: outcome.success, started: started, ended: ContinuousClock.now)
        } catch {
            return LeaseRun(text: error.localizedDescription, success: false, started: started, ended: ContinuousClock.now)
        }
    }

    static func leaseInterleaved(_ tags: [String]) -> Bool {
        var finished = Set<String>()
        var current: String?
        for tag in tags where tag != current {
            if finished.contains(tag) { return true }
            if let current { finished.insert(current) }
            current = tag
        }
        return false
    }

    static func screenLeaseCheck() async throws {
        var failed: [String] = []
        func row(_ number: Int, _ ok: Bool, expected: @autoclosure () -> String, got: @autoclosure () -> String) {
            if ok { print("PASS L\(number)") } else { print("FAIL L\(number) expected=\(expected()) got=\(got())"); failed.append("L\(number)") }
            fflush(stdout)
        }
        let a = leaseOwner("A"), b = leaseOwner("B")

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver, waitLimit: .seconds(2))
            _ = await leaseRun(control, a, .look)
            let typing = Task { await leaseRun(control, a, .type(leaseLongText)) }
            try await Task.sleep(for: .milliseconds(50))
            let clicking = Task { () async -> LeaseRun in
                _ = await leaseRun(control, b, .look)
                return await leaseRun(control, b, .click(x: 200, y: 200))
            }
            let typed = await typing.value
            control.endWork("A")
            let clicked = await clicking.value
            let events = await driver.events
            let log = events.map { "\($0.tag) \($0.kind)" }
            let expected = Array(repeating: "A type", count: 10) + ["B click"]
            row(1, log == expected && typed.success && clicked.success && !leaseInterleaved(events.map(\.tag)),
                expected: expected.joined(separator: ","), got: "\(log.joined(separator: ",")) A=\(typed.text) B=\(clicked.text)")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver)
            _ = await leaseRun(control, a, .look)
            let first = await leaseRun(control, a, .click(x: 100, y: 100))
            let second = await leaseRun(control, a, .type("hi"))
            let count = await driver.events.count
            row(2, first.success && second.success && second.seconds < 0.1 && count == 2,
                expected: "both succeed, second < 0.1 s, 2 events",
                got: "\(first.success)/\(second.success) \(second.seconds) s \(count) events (\(second.text))")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver)
            _ = await leaseRun(control, a, .look)
            _ = await leaseRun(control, a, .click(x: 100, y: 100))
            _ = await leaseRun(control, b, .look)
            let waited = await leaseRun(control, b, .click(x: 200, y: 200))
            let bEvents = await driver.events.filter { $0.tag == "B" }.count
            row(3, !waited.success && waited.text == leaseBusyA && bEvents == 0 && waited.seconds >= 0.4 && waited.seconds < 3,
                expected: "\(leaseBusyA) 0 B events 0.4–3 s", got: "\(waited.text) \(bEvents) B events \(waited.seconds) s")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver, waitLimit: .seconds(2), idleRelease: .milliseconds(300))
            _ = await leaseRun(control, a, .look)
            _ = await leaseRun(control, a, .click(x: 100, y: 100))
            _ = await leaseRun(control, b, .look)
            let clicked = await leaseRun(control, b, .click(x: 200, y: 200))
            let events = await driver.events
            let aClick = events.first { $0.tag == "A" }?.at, bClick = events.first { $0.tag == "B" }?.at
            let gap = aClick.flatMap { a in bClick.map { LeaseRun.seconds($0 - a) } } ?? -1
            row(4, clicked.success && gap >= 0.3, expected: "B success, B click ≥ 0.3 s after A's", got: "\(clicked.text) gap \(gap) s")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver)
            let typing = Task { await leaseRun(control, a, .type(leaseLongText)) }
            try await Task.sleep(for: .milliseconds(100))
            control.stop()
            let stopReturned = ContinuousClock.now
            let typed = await typing.value
            let types = await driver.events.filter { $0.kind == "type" }
            let late = types.filter { $0.at > stopReturned }.count
            let before = await driver.events.count
            let key = await leaseRun(control, a, .key(.return))
            let after = await driver.events.count
            row(5, typed.text == leaseStopped && !typed.success && types.count < 10 && late <= 1
                    && !key.success && key.text == leaseCancelled && after == before,
                expected: "\(leaseStopped), < 10 types, ≤ 1 late; key → \(leaseCancelled), 0 new events",
                got: "\(typed.text), \(types.count) types, \(late) late; key → \(key.text), \(after - before) new events")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver, waitLimit: .seconds(2))
            _ = await leaseRun(control, a, .look)
            _ = await leaseRun(control, a, .click(x: 100, y: 100))
            _ = await leaseRun(control, b, .look)
            let waiting = Task { await leaseRun(control, b, .click(x: 200, y: 200)) }
            try await Task.sleep(for: .milliseconds(100))
            control.stop()
            let stopped = ContinuousClock.now
            let waited = await waiting.value
            let bEvents = await driver.events.filter { $0.tag == "B" }.count
            let delay = LeaseRun.seconds(waited.ended - stopped)
            row(6, !waited.success && waited.text == leaseCancelled && bEvents == 0 && delay < 0.3,
                expected: "\(leaseCancelled) within 0.3 s, 0 B events", got: "\(waited.text) after \(delay) s, \(bEvents) B events")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver)
            let c = leaseOwner("C"), d = leaseOwner("D")
            _ = await leaseRun(control, c, .look)
            control.stop()
            let click = await leaseRun(control, d, .click(x: 300, y: 300))
            let scroll = await leaseRun(control, d, .scroll(x: 300, y: 300, direction: .down, pages: 1))
            let stale = await driver.events.count
            _ = await leaseRun(control, d, .look)
            let fresh = await leaseRun(control, d, .click(x: 300, y: 300))
            let clicks = await driver.events.filter { $0.kind == "click" }.count
            let total = await driver.events.count
            row(7, !click.success && click.text == leaseFreshLook && !scroll.success && scroll.text == leaseFreshLook && stale == 0
                    && fresh.success && clicks == 1 && total == 1,
                expected: "click/scroll → \(leaseFreshLook), 0 events; after look 1 click",
                got: "click → \(click.text); scroll → \(scroll.text); \(stale) stale events; fresh → \(fresh.text), \(clicks) clicks, \(total) events")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver)
            let q = leaseOwner("q", "작업Q", parent: "turn-1"), r = leaseOwner("r", "작업R", parent: "q"), u = leaseOwner("u", "작업U")
            _ = await leaseRun(control, q, .look)
            let held = await leaseRun(control, q, .click(x: 100, y: 100))
            _ = await leaseRun(control, r, .look)
            control.endWork("turn-1")
            let qType = await leaseRun(control, q, .type("x"))
            let rClick = await leaseRun(control, r, .click(x: 120, y: 120))
            _ = await leaseRun(control, u, .look)
            let uClick = await leaseRun(control, u, .click(x: 140, y: 140))
            let log = await driver.events.map { "\($0.tag) \($0.kind)" }
            row(8, held.success && qType.text == leaseCancelled && rClick.text == leaseCancelled && uClick.success && log == ["q click", "u click"],
                expected: "Q type/R click → \(leaseCancelled); U success; events q click,u click",
                got: "Q → \(qType.text); R → \(rClick.text); U → \(uClick.text); \(log.joined(separator: ","))")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver)
            _ = await leaseRun(control, a, .look)
            _ = await leaseRun(control, a, .click(x: 100, y: 100))
            control.endWork("A")
            _ = await leaseRun(control, b, .look)
            let clicked = await leaseRun(control, b, .click(x: 200, y: 200))
            row(9, clicked.success && clicked.seconds < 0.1, expected: "B success < 0.1 s", got: "\(clicked.text) \(clicked.seconds) s")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver, waitLimit: .seconds(2))
            _ = await leaseRun(control, a, .look)
            _ = await leaseRun(control, a, .click(x: 100, y: 100))
            let look = await leaseRun(control, b, .look)
            let read = await leaseRun(control, b, .readText)
            row(10, look.success && look.seconds < 0.6 && !read.text.contains("기다리다 멈췄어요") && !read.text.contains(leaseCancelled),
                expected: "look success < 0.6 s; readText not busy", got: "look \(look.text) \(look.seconds) s; read \(read.text)")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = leaseControl(driver)
            _ = await leaseRun(control, a, .look)
            _ = await leaseRun(control, a, .click(x: 100, y: 100))
            let fast = FakeFastDriver()
            fast.menu = [.init(id: 1, path: ["파일", "새 탭"])]
            let executor = FastIntentExecutor(driver: fast, verifyWindow: 0.4, poll: .milliseconds(20), lease: control.screenLease)
            let blocked = await executor.run(.newItem(.chrome, .tab))
            let blockedActions = fast.pressed.count + fast.clicked.count
            control.endWork("A")
            let freed = await executor.run(.newItem(.chrome, .tab))
            let freedActions = fast.pressed.count + fast.clicked.count
            var blockedNote = ""
            if case .failed(let note) = blocked { blockedNote = note }
            row(11, blockedNote.contains("작업A") && blockedActions == 0 && freedActions >= 1,
                expected: ".failed containing 작업A, 0 actions; after endWork ≥ 1 action",
                got: "\(blocked) \(blockedActions) actions; then \(freed) \(freedActions) actions")
        }

        do {
            let planted = leaseInterleaved(["A", "B", "A"]), clean = leaseInterleaved(["A", "A", "B"])
            row(12, planted && !clean, expected: "interleaved / ok", got: "\(planted ? "interleaved" : "ok") / \(clean ? "interleaved" : "ok")")
        }

        do {
            let driver = LeaseRecordingDriver()
            let control = ComputerControl(driver: driver, lease: ScreenInputLease(waitLimit: .milliseconds(400), idleRelease: .seconds(5)),
                                          typingPause: .milliseconds(150), lookSettle: .zero)
            _ = await leaseRun(control, a, .look)
            let first = await leaseRun(control, a, .click(x: 100, y: 100))
            let second = await leaseRun(control, a, .type("hi"))
            let count = await driver.events.count
            row(13, first.success && second.success && second.seconds < 0.1 && count == 2,
                expected: "both succeed, second < 0.1 s with a 150 ms typing pause, 2 events",
                got: "\(first.success)/\(second.success) \(second.seconds) s \(count) events (\(second.text))")
        }

        guard failed.isEmpty else {
            print("SCREEN-LEASE FAIL \(13 - failed.count)/13 (\(failed.joined(separator: ", ")))")
            fflush(stdout)
            throw CheckError.failed("screen lease: \(failed.joined(separator: ", "))")
        }
        print("SCREEN-LEASE PASS 13/13")
        fflush(stdout)
    }
}
