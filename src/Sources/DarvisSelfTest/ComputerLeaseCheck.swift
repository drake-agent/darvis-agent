import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost

final class PresenceFakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private let base = ContinuousClock.now
    private var offset: Duration = .zero
    func now() -> ContinuousClock.Instant { lock.withLock { base + offset } }
    func advance(_ duration: Duration) { lock.withLock { offset += duration } }
}

final class FakePresenceSource: HumanPresenceSource, @unchecked Sendable {
    private let lock = NSLock()
    private var deliver: (@Sendable (HumanSignal) -> Void)?
    private let installs: Bool
    init(installs: Bool = true) { self.installs = installs }
    func start(_ deliver: @escaping @Sendable (HumanSignal) -> Void) {
        lock.withLock { self.deliver = deliver }
        deliver(.watching(installs))
    }
    func send(_ signal: HumanSignal) { lock.withLock { deliver }?(signal) }
}

final class FakeDeadlineTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [(id: UUID, duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = []
    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = lock.withLock { () -> Bool in
                    guard !Task.isCancelled else { return true }
                    pending.append((id, duration, continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let gone = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
                return pending.remove(at: index).continuation
            }
            gone?.resume(throwing: CancellationError())
        }
    }
    var durations: [Duration] { lock.withLock { pending.map(\.duration) } }
    func fire(_ duration: Duration) -> Bool {
        let due = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            guard let index = pending.firstIndex(where: { $0.duration == duration }) else { return nil }
            return pending.remove(at: index).continuation
        }
        due?.resume()
        return due != nil
    }
}

final class PresenceRecordingDriver: ComputerDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var posted: [String] = []
    private var hook: (@Sendable (String, Int) -> Void)?
    private var hung: CheckedContinuation<Void, Never>?
    private var hangNext: String?
    private var lateFinished = false
    let mapping = ScreenMapping(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), imageWidth: 1440, imageHeight: 900)

    var events: [String] { lock.withLock { posted } }
    func count(_ kind: String) -> Int { events.filter { $0 == kind }.count }
    func onEvent(_ hook: (@Sendable (String, Int) -> Void)?) { lock.withLock { self.hook = hook } }
    func hang(_ kind: String) { lock.withLock { hangNext = kind; lateFinished = false } }
    var isHanging: Bool { lock.withLock { hung != nil } }
    var lateReturned: Bool { lock.withLock { lateFinished } }
    func resumeHung() { lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { hung = nil }; return hung }?.resume() }

    private func post(_ kind: String) throws {
        try ScreenPostGate.allow()
        let (hook, count) = lock.withLock { () -> ((@Sendable (String, Int) -> Void)?, Int) in
            posted.append(kind)
            return (self.hook, posted.filter { $0 == kind }.count)
        }
        hook?(kind, count)
    }

    private func maybeHang(_ kind: String) async {
        let hangs = lock.withLock { () -> Bool in
            guard hangNext == kind else { return false }
            hangNext = nil
            return true
        }
        guard hangs else { return }
        await withCheckedContinuation { continuation in lock.withLock { hung = continuation } }
    }

    private func finishedLate() { lock.withLock { lateFinished = true } }

    func accessibilityTrusted() async -> Bool { true }
    func openAccessibilitySettings() async {}
    func screenRecordingAllowed() async -> Bool { true }
    func requestScreenRecording() async {}
    func capture(maximumLongSide: Int) async throws -> ScreenCapture {
        await maybeHang("capture")
        defer { finishedLate() }
        return ScreenCapture(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), mapping: mapping)
    }
    func elements(at point: CGPoint) async -> [ComputerElement]? { [ComputerElement(role: "AXStaticText", texts: ["글"])] }
    func focusedElement() async -> ComputerElement? { ComputerElement(role: "AXTextField") }
    func click(_ point: CGPoint) async throws { _ = try await guardedClick(point) }
    func guardedClick(_ point: CGPoint) async throws -> ClickReceiver {
        await maybeHang("click")
        defer { finishedLate() }
        try post("move")
        try post("click")
        return .clear
    }
    func type(_ chunk: String) async throws { try post("type") }
    func press(_ key: ComputerKey) async throws { try post("press") }
    func openApp(_ name: String) async throws -> String { try post("open"); return name }
    func recognizeText() async throws -> [ScreenTextLine] { [ScreenTextLine(text: "첫 줄", rect: CGRect(x: 10, y: 10, width: 100, height: 20))] }
    func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws { try post("scroll") }
}

extension SelfTest {
    static let presenceStopText = "사람이 Mac을 쓰고 있어 멈췄어요. 화면을 다시 본 뒤 이어서 할게요."
    static let presenceUnknownText = "결과를 몰라요. 화면을 다시 보고 확인할게요."
    static let presenceUnwatchedText = "사람 입력을 감시할 수 없어 화면 조작을 하지 않아요."
    static let presenceFreshLook = "멈춘 뒤 화면이 바뀌었을 수 있어요. 먼저 look_at_screen으로 다시 보세요."
    static let foreignPID: Int64 = 4242
    static var presenceOwnPID: Int64 { Int64(ProcessInfo.processInfo.processIdentifier) }

    struct PresenceRig {
        let driver = PresenceRecordingDriver()
        let clock = PresenceFakeClock()
        let timer = FakeDeadlineTimer()
        let source: FakePresenceSource
        let lease: ScreenInputLease
        let control: ComputerControl
        let watch: HumanPresenceWatch

        init(installs: Bool = true) {
            source = FakePresenceSource(installs: installs)
            let clock = clock
            lease = ScreenInputLease(waitLimit: .milliseconds(400), idleRelease: .seconds(30), quietPeriod: .seconds(120),
                                     requiresWatch: true, now: { clock.now() })
            let timer = timer
            control = ComputerControl(driver: driver, lease: lease, typingPause: .zero, lookSettle: .zero,
                                      deadlines: ComputerDeadlines(input: .seconds(10), look: .seconds(15), sleep: { try await timer.sleep($0) }))
            watch = HumanPresenceWatch(lease: lease)
            watch.start(source)
        }

        func run(_ owner: ScreenWorkOwner, _ call: ComputerCall) async -> (text: String, success: Bool) {
            do {
                let outcome = try await control.perform(call, prompt: "화면 작업", confirm: nil, owner: owner)
                return (outcome.text, outcome.success)
            } catch { return (error.localizedDescription, false) }
        }
    }

    static func presenceWait(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if ready() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return ready()
    }

    static let presenceStuck = "still running 5 s after its deadline fired (stuck)"

    static func presenceResult(_ call: Task<(text: String, success: Bool), Never>) async -> (text: String, success: Bool)? {
        await withDeadline(.seconds(5), fallback: nil) { await Optional(call.value) }
    }

    static func computerLeaseCheck() async throws {
        var failed: [String] = [], total = 0
        func row(_ name: String, _ ok: Bool, expected: @autoclosure () -> String, got: @autoclosure () -> String) {
            total += 1
            if ok { print("PASS \(name)") } else { print("FAIL \(name) expected=\(expected()) got=\(got())"); failed.append(name) }
            fflush(stdout)
        }
        let owner = ScreenWorkOwner(id: "turn-1", parentID: nil, label: "대화")
        let foreign = foreignPID, own = presenceOwnPID

        do {
            let rig = PresenceRig()
            let before = rig.lease.epoch
            rig.driver.onEvent { [clock = rig.clock, source = rig.source] kind, n in
                guard kind == "type", n == 1 else { return }
                clock.advance(.seconds(1))
                source.send(.pointerMove(travel: 10, pid: foreign))
            }
            let typed = await rig.run(owner, .type(String(repeating: "abcdefgh", count: 8)))
            let after = rig.lease.epoch
            row("1a type stop", rig.driver.count("type") == 1 && !typed.success && typed.text == presenceStopText && after == before + 1,
                expected: "1 type event, stop text, epoch +1", got: "\(rig.driver.count("type")) \(typed.text) epoch \(before)->\(after)")
        }
        do {
            let rig = PresenceRig()
            _ = await rig.run(owner, .look)
            rig.driver.onEvent { [source = rig.source] kind, n in
                guard kind == "scroll", n == 1 else { return }
                source.send(.scroll(pid: foreign))
            }
            let scrolled = await rig.run(owner, .scroll(x: 300, y: 300, direction: .down, pages: 1))
            row("1b scroll stop", rig.driver.count("scroll") == 1 && scrolled.text == presenceStopText,
                expected: "1 scroll event, stop text", got: "\(rig.driver.count("scroll")) \(scrolled.text)")
        }
        do {
            let rig = PresenceRig()
            _ = await rig.run(owner, .look)
            rig.driver.onEvent { [source = rig.source] kind, _ in
                guard kind == "move" else { return }
                source.send(.key(pid: foreign))
            }
            let clicked = await rig.run(owner, .click(x: 100, y: 100))
            row("1c key before click", rig.driver.count("click") == 0 && clicked.text == presenceStopText,
                expected: "0 clicks, stop text", got: "\(rig.driver.count("click")) \(clicked.text)")
        }

        do {
            let rig = PresenceRig()
            let before = rig.lease.epoch
            rig.driver.onEvent { [clock = rig.clock, source = rig.source] kind, n in
                guard kind == "type" else { return }
                switch n {
                case 1: source.send(.pointerMove(travel: 10, pid: foreign))
                case 2: source.send(.pointerMove(travel: 40, pid: own)); source.send(.key(pid: own)); source.send(.scroll(pid: own))
                case 3: clock.advance(.seconds(1)); source.send(.pointerMove(travel: 5, pid: foreign))
                default: break
                }
            }
            let typed = await rig.run(owner, .type(String(repeating: "abcdefgh", count: 8)))
            row("2 no stop", typed.success && rig.driver.count("type") == 4 && rig.lease.epoch == before,
                expected: "4 type events, success, same epoch", got: "\(rig.driver.count("type")) \(typed.text) epoch \(before)->\(rig.lease.epoch)")
        }

        for (name, block) in [("lock", HumanBlock.locked), ("session", .sessionInactive), ("display", .displaysAsleep)] {
            let rig = PresenceRig()
            _ = await rig.run(owner, .look)
            rig.driver.onEvent { [source = rig.source] kind, n in
                guard kind == "scroll", n == 1 else { return }
                source.send(.blocked(block, true))
            }
            let scrolled = await rig.run(owner, .scroll(x: 300, y: 300, direction: .down, pages: 1))
            rig.driver.onEvent(nil)
            rig.clock.advance(.seconds(200))
            let whileBlocked = await rig.run(owner, .key(.tab))
            rig.source.send(.blocked(block, false))
            rig.clock.advance(.seconds(119))
            let early = await rig.lease.acquire(owner)
            rig.clock.advance(.seconds(1))
            let onTime = await rig.lease.acquire(owner)
            rig.lease.release(owner.id)
            rig.source.send(.blocked(block, true))
            rig.source.send(.blocked(block, false))
            rig.clock.advance(.seconds(100))
            rig.source.send(.key(pid: foreign))
            rig.clock.advance(.seconds(119))
            let reset = await rig.lease.acquire(owner)
            rig.clock.advance(.seconds(1))
            let later = await rig.lease.acquire(owner)
            var granted = false, laterGranted = false
            if case .granted = onTime { granted = true }
            if case .granted = later { laterGranted = true }
            let ok = rig.driver.count("scroll") == 1 && scrolled.text == presenceStopText && whileBlocked.text == presenceStopText
                && rig.driver.count("press") == 0 && early == .refused(presenceStopText) && granted
                && reset == .refused(presenceStopText) && laterGranted
            row("3 \(name)", ok, expected: "1 scroll; refused at 200 s blocked and 119 s; granted at 120 s; reset to 220 s",
                got: "\(rig.driver.count("scroll")) \(scrolled.text) | \(whileBlocked.text) | \(early) \(onTime) | \(reset) \(later)")
        }

        do {
            let rig = PresenceRig()
            _ = await rig.run(owner, .look)
            let first = await rig.run(owner, .click(x: 100, y: 100))
            rig.clock.advance(.seconds(1))
            rig.source.send(.button(pid: foreign))
            rig.clock.advance(.seconds(120))
            let stale = await rig.run(owner, .click(x: 100, y: 100))
            _ = await rig.run(owner, .look)
            let fresh = await rig.run(owner, .click(x: 100, y: 100))
            row("4 same owner after hold", first.success && stale.text == presenceFreshLook && fresh.success && rig.driver.count("click") == 2
                && !rig.lease.isEnded(owner.id),
                expected: "click, fresh-look refusal, click after a new look", got: "\(first.text) | \(stale.text) | \(fresh.text) \(rig.driver.count("click"))")
        }

        do {
            let rig = PresenceRig()
            _ = await rig.run(owner, .look)
            rig.driver.hang("click")
            let clicking = Task { await rig.run(owner, .click(x: 100, y: 100)) }
            let armed = await presenceWait { rig.driver.isHanging && rig.timer.durations.contains(.seconds(10)) }
            let fired = armed && rig.timer.fire(.seconds(10))
            if !fired { rig.driver.resumeHung() }
            let clicked = await presenceResult(clicking) ?? (presenceStuck, false)
            rig.driver.resumeHung()
            let lateDone = await presenceWait { rig.driver.lateReturned }
            let next = await rig.run(owner, .click(x: 100, y: 100))
            row("5a click deadline", fired && clicked.text == presenceUnknownText && !clicked.success && lateDone && rig.driver.events.isEmpty
                && next.text == presenceFreshLook,
                expected: "unknown text at 10 s, nothing posted late, next click needs a look",
                got: "fired=\(fired) \(clicked.text) late=\(lateDone) events=\(rig.driver.events) next=\(next.text)")

            _ = await rig.run(owner, .look)
            rig.driver.hang("capture")
            let looking = Task { await rig.run(owner, .look) }
            let lookArmed = await presenceWait { rig.driver.isHanging && rig.timer.durations.contains(.seconds(15)) }
            let lookFired = lookArmed && rig.timer.fire(.seconds(15))
            if !lookFired { print("5b not armed: hanging=\(rig.driver.isHanging) timers=\(rig.timer.durations)"); fflush(stdout); rig.driver.resumeHung() }
            let looked = await presenceResult(looking) ?? (presenceStuck, false)
            rig.driver.resumeHung()
            let lookLate = await presenceWait { rig.driver.lateReturned }
            let after = await rig.run(owner, .click(x: 100, y: 100))
            row("5b capture deadline", lookFired && looked.text == presenceUnknownText && lookLate && after.text == presenceFreshLook
                && rig.driver.count("click") == 0,
                expected: "unknown text at 15 s, late frame dropped, next click needs a look",
                got: "fired=\(lookFired) \(looked.text) late=\(lookLate) next=\(after.text) clicks=\(rig.driver.count("click"))")
        }

        for (name, installs) in [("hold", true), ("failed watch", false)] {
            let rig = PresenceRig(installs: installs)
            if installs { rig.source.send(.blocked(.locked, true)) }
            let refused = await rig.run(owner, .type("hi"))
            let typed = await rig.control.typeDictation(String(repeating: "abcdefgh", count: 4), into: nil, frontProcessID: { nil })
            row("6 dictation \(name)", typed == .typed && rig.driver.count("type") == 2 && !refused.success,
                expected: "typed in full (2 events), ordinary typing refused", got: "\(typed) \(rig.driver.count("type")) \(refused.text)")
        }

        do {
            let rig = PresenceRig(installs: false)
            let typed = await rig.run(owner, .type("hi"))
            let key = await rig.run(owner, .key(.tab))
            let none = rig.driver.events.isEmpty
            rig.source.send(.watching(true))
            let again = await rig.run(owner, .type("hi"))
            row("7 failed watch", typed.text == presenceUnwatchedText && key.text == presenceUnwatchedText && none && again.success,
                expected: "watch text, 0 events, typed after install", got: "\(typed.text) | \(key.text) | none=\(none) | \(again.text)")
        }

        do {
            let clock = PresenceFakeClock()
            let source = FakePresenceSource(installs: true)
            let lease = ScreenInputLease(waitLimit: .milliseconds(400), idleRelease: .seconds(30), quietPeriod: .seconds(120),
                                         humanQuietPeriod: .seconds(10), requiresWatch: true, now: { clock.now() })
            let driver = PresenceRecordingDriver()
            let presence = FakePresence()
            let control = ComputerControl(driver: driver, presence: presence, lease: lease, typingPause: .zero, lookSettle: .zero)
            let watch = HumanPresenceWatch(lease: lease)
            watch.start(source)
            let opened = try await control.perform(.openApp("KakaoTalk"), prompt: "카톡 열어줘", confirm: nil, owner: owner)
            _ = try await control.perform(.look, prompt: "화면 보기", confirm: nil, owner: owner)
            let epochAfterLook = lease.epoch
            clock.advance(.seconds(1))
            source.send(.button(pid: foreign))
            let notHeldAfterOpen = !lease.isHeld && lease.epoch == epochAfterLook + 1
            let staleClickAfterOpen = try await control.perform(.click(x: 100, y: 100), prompt: "클릭", confirm: nil, owner: owner)
            let staleRefusedAfterOpen = !staleClickAfterOpen.success && staleClickAfterOpen.text == presenceFreshLook
            let openedFile = try await control.perform(.openFile("~/Documents/보고서.pdf"), prompt: "파일 열어줘", confirm: nil, owner: owner)
            let epochAfterFile = lease.epoch
            clock.advance(.seconds(1))
            source.send(.button(pid: foreign))
            let notHeldAfterFile = openedFile.success && lease.holderLabel == nil && !lease.isHeld && lease.epoch == epochAfterFile + 1
            driver.onEvent { kind, n in
                guard kind == "type", n == 1 else { return }
                clock.advance(.seconds(1))
                source.send(.pointerMove(travel: 20, pid: foreign))
            }
            let queuedBefore = clock.now()
            let stopped = try await control.perform(.type(String(repeating: "abcdefgh", count: 8)), prompt: "입력", confirm: nil, owner: owner)
            driver.onEvent(nil)
            let heldBeforeClear = lease.isHeld
            lease.clearHumanHold(submittedAt: queuedBefore)
            let stillHeldForOldCommand = lease.isHeld
            clock.advance(.milliseconds(50))
            let epochBeforeClear = lease.epoch
            lease.clearHumanHold(submittedAt: clock.now())
            let clearedByCommand = !lease.isHeld && lease.epoch == epochBeforeClear + 1
            lease.humanStop()
            clock.advance(.seconds(1))
            lease.clearHumanHold(submittedAt: clock.now())
            let explicitStopKept = lease.isHeld
            clock.advance(.seconds(119))
            let explicitStopSettled = !lease.isHeld
            _ = try await control.perform(.type("hi"), prompt: "입력", confirm: nil, owner: owner)
            clock.advance(.seconds(1))
            source.send(.button(pid: foreign))
            clock.advance(.seconds(9))
            let stillHeldAt9 = lease.isHeld
            clock.advance(.seconds(1))
            let settledAt10 = !lease.isHeld
            source.send(.blocked(.locked, true))
            clock.advance(.seconds(1))
            lease.clearHumanHold(submittedAt: clock.now())
            let stillLocked = lease.isHeld
            source.send(.blocked(.locked, false))
            clock.advance(.seconds(10))
            lease.clearHumanHold(submittedAt: clock.now())
            let stillHeldAfterUnlock = lease.isHeld
            clock.advance(.seconds(110))
            let settledAfterUnlock = !lease.isHeld
            let idleLease = ScreenInputLease(waitLimit: .milliseconds(400), idleRelease: .milliseconds(20), quietPeriod: .seconds(120),
                                             humanQuietPeriod: .seconds(10), requiresWatch: true, now: { clock.now() })
            idleLease.setWatching(true)
            let idleGrant = await idleLease.acquire(owner)
            var idleEpochBefore = -1
            if case .granted(let ep) = idleGrant { idleEpochBefore = ep }
            try? await Task.sleep(for: .milliseconds(40))
            _ = idleLease.humanInput(pointerMove: false, moveGrace: .milliseconds(250))
            let idleEpochBumped = idleLease.epoch == idleEpochBefore + 1 && idleLease.holderLabel == nil && !idleLease.isHeld
            row("8 interactive hold recovery",
                opened.success && notHeldAfterOpen && staleRefusedAfterOpen && notHeldAfterFile && !stopped.success && heldBeforeClear && stillHeldForOldCommand && clearedByCommand
                && explicitStopKept && explicitStopSettled && stillHeldAt9 && settledAt10
                && stillLocked && stillHeldAfterUnlock && settledAfterUnlock && idleEpochBumped,
                expected: "openApp & openFile release & foreign input bumps epoch; only post-bump command clears humanInput; explicitStop & post-unlock lock keep 120s; idle drop bumps epoch",
                got: "open=\(opened.success)/\(notHeldAfterOpen)/\(staleRefusedAfterOpen) file=\(notHeldAfterFile) old=\(stillHeldForOldCommand) clear=\(clearedByCommand) stop=\(explicitStopKept)/\(explicitStopSettled) 10s=\(stillHeldAt9)/\(settledAt10) lock=\(stillLocked)/\(stillHeldAfterUnlock)/\(settledAfterUnlock) idle=\(idleEpochBumped)")
        }

        guard failed.isEmpty else {
            print("COMPUTER-LEASE FAIL \(total - failed.count)/\(total) (\(failed.joined(separator: ", ")))")
            throw CheckError.failed("computer-lease: \(failed.joined(separator: ", "))")
        }
        print("COMPUTER-LEASE PASS \(total)/\(total)")
    }
}
