import AppKit
import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost

private actor BackgroundDriverStub: ComputerDriver {
    var launches: [(String, Bool)] = []
    func accessibilityTrusted() async -> Bool { true }
    func openAccessibilitySettings() async {}
    func screenRecordingAllowed() async -> Bool { true }
    func requestScreenRecording() async {}
    func capture(maximumLongSide: Int) async throws -> ScreenCapture {
        ScreenCapture(jpeg: Data(), mapping: ScreenMapping(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 100, height: 100), imageWidth: 100, imageHeight: 100))
    }
    func elements(at point: CGPoint) async -> [ComputerElement]? { nil }
    func focusedElement() async -> ComputerElement? { nil }
    func click(_ point: CGPoint) async throws {}
    func type(_ chunk: String) async throws {}
    func press(_ key: ComputerKey) async throws {}
    func openApp(_ name: String) async throws -> String {
        launches.append((name, true))
        return name
    }
    func openApp(_ name: String, activate: Bool) async throws -> String {
        launches.append((name, activate))
        return name
    }
    func recognizeText() async throws -> [ScreenTextLine] { [] }
    func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws {}
}

private actor BackgroundPresenceStub: MacPresenceDriver {
    nonisolated let homeDirectory = "/Users/test"
    var trusted = true
    var app = MomentApp(name: "Notes", bundleID: "com.apple.Notes", pid: 42)
    var windowIDs: [String] = []
    var walks: [[UIElementInfo]] = []
    var windowTextSequence: [[String]?] = []
    var walkIndex = 0
    var walkDelay: Duration = .zero
    var pressed: [ElementTarget] = []
    var writes: [(ElementTarget, String)] = []
    var nextSetResult: SetValueResult = .written(.axValue)

    func setWalks(_ list: [[UIElementInfo]], texts: [[String]?] = [], windowIDs: [String] = [], delay: Duration = .zero) {
        walks = list
        windowTextSequence = texts
        self.windowIDs = windowIDs
        self.walkDelay = delay
        walkIndex = 0
    }
    func setApp(_ app: MomentApp) { self.app = app }
    func setNextWriteResult(_ res: SetValueResult) { nextSetResult = res }

    func accessibilityTrusted() async -> Bool { trusted }

    func windowElements(app name: String?, limit: Int) async -> AppWindowElements? {
        await windowElements(app: name, limit: limit, deadline: nil)
    }

    func windowElements(app name: String?, limit: Int, deadline: Deadline?) async -> AppWindowElements? {
        guard name != "MissingApp" else { return nil }
        if walkDelay > .zero { try? await Task.sleep(for: walkDelay) }
        let idx = min(walkIndex, max(0, walks.count - 1))
        walkIndex += 1
        let elements = walks.isEmpty ? [] : walks[idx]
        let texts: [String]? = idx < windowTextSequence.count ? windowTextSequence[idx] : []
        let winID = idx < windowIDs.count ? windowIDs[idx] : "win-main"
        return AppWindowElements(app: app, elements: Array(elements.prefix(limit)), token: UUID(), fromFront: name == nil,
                                 handle: nil, windowID: winID, windowTexts: texts)
    }

    func press(_ target: ElementTarget, allowed: @escaping @Sendable () -> Bool) async -> PressResult {
        guard allowed() else { return .stopped }
        pressed.append(target)
        return .pressed
    }

    func setValue(_ target: ElementTarget, text: String, allowed: @escaping @Sendable () -> Bool) async -> SetValueResult {
        guard allowed() else { return .stopped }
        if case .written = nextSetResult {
            writes.append((target, text))
        }
        return nextSetResult
    }

    func calendarAccess() async -> Bool { false }
    func events(from: Date, to: Date) async throws -> [CalendarEventInfo] { [] }
    func createEvent(title: String, start: Date, end: Date, notes: String?) async throws -> String { "" }
    func media(_ action: MediaAction) async throws -> String { "" }
    func spotlight(_ query: String, limit: Int) async throws -> [FileHit] { [] }
    func fileInfo(_ path: String) async -> FileHit? { nil }
    func open(_ path: String) async throws {}
}

extension SelfTest {
    static func backgroundAXCheck() async throws {
        let before: [UIElementInfo] = [
            UIElementInfo(role: "AXButton", title: "New Note", enabled: true, id: 0),
            UIElementInfo(role: "AXTextField", title: "Search", enabled: true, id: 1),
            UIElementInfo(role: "AXButton", title: "Export", enabled: false, id: 2),
            UIElementInfo(role: "AXSecureTextField", title: "Password", enabled: true, id: 3),
        ]
        let after: [UIElementInfo] = [
            UIElementInfo(role: "AXButton", title: "New Note", enabled: true, id: 0),
            UIElementInfo(role: "AXTextField", title: "Search", enabled: true, id: 1),
            UIElementInfo(role: "AXButton", title: "Export", enabled: true, id: 2),
            UIElementInfo(role: "AXButton", title: "Done", enabled: true, id: 3),
        ]
        let diff = MacPresence.diff(previous: before, current: after)
        try require(diff.added.map(\.title) == ["Done"]
                    && diff.removed.map(\.title) == ["Password"]
                    && diff.changed.count == 1
                    && diff.changed[0].after.title == "Export"
                    && diff.summary().contains("+ [#3] Button · Done")
                    && diff.summary().contains("~ [#2] Button · Export (꺼짐 → 켜짐)")
                    && diff.summary().contains("- [#3] SecureTextField · \(SecretText.Strict.hiddenLine)"),
                    "AXTreeDiff reports added, removed, and enabled transitions cleanly (scrubbing sensitive labels)")
        try require(MacPresence.diff(previous: before, current: before).isEmpty, "identical trees produce empty diff")

        try require(MacPresence.axRole("textfield") == "AXTextField"
                    && MacPresence.axRole("textarea") == "AXTextArea"
                    && MacPresence.axRole("searchfield") == "AXSearchField"
                    && MacPresence.axRole("combobox") == "AXComboBox",
                    "MacPresence.axRole maps documented editable field aliases")

        let dupBefore = [
            UIElementInfo(role: "AXButton", title: "Row", enabled: false, id: 0),
            UIElementInfo(role: "AXButton", title: "Row", enabled: true, id: 1),
        ]
        let dupAfter = [
            UIElementInfo(role: "AXButton", title: "Row", enabled: true, id: 0),
        ]
        let ambDiff = MacPresence.diff(previous: dupBefore, current: dupAfter)
        try require(ambDiff.removed.isEmpty && ambDiff.changed.isEmpty && ambDiff.ambiguousGroups.count == 1
                    && ambDiff.summary().contains("중복 그룹"),
                    "duplicate elements without AXIdentifier report AmbiguousGroup instead of mis-paired toggle+removal")
        let idBefore = [
            UIElementInfo(role: "AXButton", title: "Row", enabled: false, id: 0, axIdentifier: "row-a"),
            UIElementInfo(role: "AXButton", title: "Row", enabled: true, id: 1, axIdentifier: "row-b"),
        ]
        let idAfter = [
            UIElementInfo(role: "AXButton", title: "Row", enabled: true, id: 0, axIdentifier: "row-b"),
        ]
        let idDiff = MacPresence.diff(previous: idBefore, current: idAfter)
        try require(idDiff.removed.map(\.axIdentifier) == ["row-a"] && idDiff.changed.isEmpty,
                    "duplicate elements with unique AXIdentifier pair accurately")

        try require(try ConversationTools.parse("open_any_app", arguments: ["name": "Notes", "background": true], allowComputer: true)
                    == .computer(.openAppBackground("Notes")), "open_any_app background:true parses to openAppBackground")
        try require(try ConversationTools.parse("open_any_app", arguments: ["name": "Notes", "background": false], allowComputer: true)
                    == .computer(.openApp("Notes")), "open_any_app background:false parses to openApp")
        try require(try ConversationTools.parse("list_elements", arguments: ["app": "Notes", "diff": true], allowComputer: true)
                    == .computer(.listElementsDiff(app: "Notes")), "list_elements diff:true parses to listElementsDiff")
        try require(try ConversationTools.parse("press_element", arguments: ["app": "Notes", "role": "", "title": "", "index": 2, "diff": true], allowComputer: true)
                    == .computer(.pressElementBackground(app: "Notes", index: 2, role: nil, title: nil, diff: true)),
                    "press_element accepts index + diff without title")
        try require(try ConversationTools.parse("set_element_value", arguments: ["app": "Notes", "role": "textfield", "title": "Search", "index": -1, "text": "hello", "diff": true], allowComputer: true)
                    == .computer(.setElementValue(app: "Notes", index: nil, role: "textfield", title: "Search", text: "hello", diff: true)),
                    "set_element_value parses title + role + text + diff")
        try require(try ConversationTools.parse("wait_for_element", arguments: ["app": "Notes", "title": "Export", "role": "button", "text": "", "enabled": "true", "timeout": 2.5], allowComputer: true)
                    == .computer(.waitForElement(app: "Notes", text: nil, title: "Export", role: "button", enabled: true, timeoutSeconds: 2.5)),
                    "wait_for_element parses all fields")
        var refusedBadApp = false
        do { _ = try ConversationTools.parse("list_elements", arguments: ["app": 42, "diff": false], allowComputer: true) } catch { refusedBadApp = true }
        try require(refusedBadApp, "parser rejects non-string app: 42")
        var refusedHugeIndex = false
        do { _ = try ConversationTools.parse("press_element", arguments: ["app": "Notes", "index": 1e20, "title": ""], allowComputer: true) } catch { refusedHugeIndex = true }
        try require(refusedHugeIndex, "parser rejects out-of-range numeric index before Int conversion")
        let fakeSecret = "ghp_" + String(repeating: "a", count: 36)
        var refusedSecret = false
        do {
            _ = try ConversationTools.parse("set_element_value", arguments: ["app": "Notes", "role": "", "title": "Search", "index": -1, "text": fakeSecret, "diff": false], allowComputer: true)
        } catch { refusedSecret = true }
        try require(refusedSecret, "set_element_value rejects secret-looking text")
        var refusedNewline = false
        do {
            _ = try ConversationTools.parse("set_element_value", arguments: ["app": "Notes", "role": "", "title": "Search", "index": -1, "text": "hi\u{2028}next", "diff": false], allowComputer: true)
        } catch { refusedNewline = true }
        try require(refusedNewline, "set_element_value rejects Unicode line separators U+2028/U+2029")

        let driver = BackgroundDriverStub()
        let presence = BackgroundPresenceStub()
        let control = ComputerControl(driver: driver, presence: presence, waitPollInterval: .milliseconds(10))
        let bgOpen = try await control.perform(.openAppBackground("Notes"), prompt: "", confirm: nil)
        let fgOpen = try await control.perform(.openApp("Notes"), prompt: "", confirm: nil)
        let launches = await driver.launches
        try require(bgOpen.success && bgOpen.text.contains("백그라운드") && fgOpen.success
                    && launches.count == 2 && launches[0].1 == false && launches[1].1 == true,
                    "openAppBackground passes activate:false while openApp keeps activate:true")

        let noSnapPress = try await control.perform(.pressElementBackground(app: "Notes", index: 0, role: nil, title: nil, diff: false), prompt: "", confirm: nil)
        try require(!noSnapPress.success && noSnapPress.text.contains("list_elements"),
                    "indexed press refuses without prior list_elements snapshot")

        await presence.setWalks([before, after, after, before], windowIDs: ["win-1", "win-1", "win-1", "win-2"])
        let fullList = try await control.perform(.listElements(app: "Notes"), prompt: "", confirm: nil)
        try require(fullList.success && fullList.text.contains("[#0] Button · New Note"), "list_elements includes sparse [#id] indexes")
        let changedList = try await control.perform(.listElementsDiff(app: "Notes"), prompt: "", confirm: nil)
        try require(changedList.success && changedList.text.contains("+ [#3] Button · Done")
                    && changedList.text.contains("~ [#2] Button · Export"),
                    "list_elements(diff:true) returns compact delta on same window")
        let sameList = try await control.perform(.listElementsDiff(app: "Notes"), prompt: "", confirm: nil)
        try require(sameList.success && sameList.text.contains("변경 없음"), "unchanged diff reports 변경 없음")
        let otherWindow = try await control.perform(.listElementsDiff(app: "Notes"), prompt: "", confirm: nil)
        try require(otherWindow.success && otherWindow.text.contains("첫 스냅샷"),
                    "different window of same app starts fresh baseline instead of bogus cross-window diff")

        await presence.setWalks([before, after], windowIDs: ["win-1", "win-1"])
        _ = try await control.perform(.listElements(app: "Notes"), prompt: "", confirm: nil)
        let pressed = try await control.perform(.pressElementBackground(app: "Notes", index: 0, role: nil, title: "New Note", diff: true), prompt: "", confirm: nil)
        let pressTargets = await presence.pressed
        try require(pressed.success && pressTargets.count == 1 && pressTargets[0].requireFront == false
                    && pressTargets[0].element.title == "New Note"
                    && pressed.text.contains("변화:") && pressed.text.contains("+ [#3] Button · Done"),
                    "indexed background press binds to stored walk and returns same-window diff")

        await presence.setWalks([before, after], windowIDs: ["win-1", "win-1"])
        _ = try await control.perform(.listElements(app: "Notes"), prompt: "", confirm: nil)
        let badTitleWrite = try await control.perform(.setElementValue(app: "Notes", index: 1, role: "textfield", title: "WrongTitle", text: "hi", diff: false), prompt: "", confirm: { _ in .accepted })
        try require(!badTitleWrite.success, "set_element_value checks title even when index is provided")
        let ungatedWrite = try await control.perform(.setElementValue(app: "Notes", index: 1, role: "textfield", title: "Search", text: "회의 메모", diff: false), prompt: "", confirm: nil)
        try require(!ungatedWrite.success, "set_element_value refuses without approval confirmer")
        actor GateCapture {
            var mark: String?
            func set(_ m: String?) { mark = m }
        }
        let gateCap = GateCapture()
        let written = try await control.perform(.setElementValue(app: "Notes", index: 1, role: "textfield", title: "Search", text: "회의 메모", diff: true), prompt: "", confirm: { req in
            await gateCap.set(req.irreversible)
            return .accepted
        })
        let writeLog = await presence.writes
        let capturedMark = await gateCap.mark
        try require(written.success && capturedMark == "set_element_value"
                    && writeLog.count == 1 && writeLog[0].0.requireFront == false
                    && writeLog[0].0.element.title == "Search" && writeLog[0].1 == "회의 메모"
                    && written.text.contains("백그라운드") && written.text.contains("+ [#3] Button · Done"),
                    "set_element_value gates overwrite with irreversible mark and writes in background with diff")

        await presence.setWalks([before], windowIDs: ["win-1"])
        _ = try await control.perform(.listElements(app: "Notes"), prompt: "", confirm: nil)
        let secureRefusal = try await control.perform(.setElementValue(app: "Notes", index: 3, role: nil, title: nil, text: "abc", diff: false), prompt: "", confirm: { _ in .accepted })
        try require(!secureRefusal.success && secureRefusal.text.contains("비밀번호"), "set_element_value refuses AXSecureTextField")

        await presence.setApp(MomentApp(name: "1Password", bundleID: "com.1password.1password", pid: 99))
        await presence.setWalks([before])
        let blockedRefusal = try await control.perform(.setElementValue(app: "1Password", index: nil, role: nil, title: "Search", text: "abc", diff: false), prompt: "", confirm: { _ in .accepted })
        try require(!blockedRefusal.success && blockedRefusal.text.contains("입력하지 않아요"), "set_element_value refuses blocked apps")
        await presence.setApp(MomentApp(name: "Notes", bundleID: "com.apple.Notes", pid: 42))

        let secretOnScreen = "Export finished token=\(fakeSecret)"
        let secretTitleList = after + [UIElementInfo(role: "AXButton", title: "Key \(fakeSecret)", enabled: true, id: 4)]
        await presence.setWalks([before, before, secretTitleList], texts: [["Working"], ["Working"], [secretOnScreen]], windowIDs: ["win-1", "win-1", "win-1"])
        _ = try await control.perform(.listElements(app: "Notes"), prompt: "", confirm: nil)
        let waited = try await control.perform(.waitForElement(app: "Notes", text: "finished", title: "Export", role: "button", enabled: true, timeoutSeconds: 1.0),
                                               prompt: "", confirm: nil)
        try require(waited.success && waited.text.contains("충족") && !waited.text.contains(fakeSecret),
                    "wait_for_element never echoes screen text or leaks adjacent secrets in match or diff")

        await presence.setWalks([after], texts: [["Export finished"]], windowIDs: ["win-1"], delay: .milliseconds(300))
        let lateWalk = try await control.perform(.waitForElement(app: "Notes", text: "finished", title: nil, role: nil, enabled: nil, timeoutSeconds: 0.2),
                                                 prompt: "", confirm: nil)
        try require(!lateWalk.success && lateWalk.text.contains("찾지 못했어요"),
                    "wait_for_element rejects match that arrived after deadline expired")

        let order1 = [
            UIElementInfo(role: "AXButton", title: "Alpha", enabled: true, id: 0),
            UIElementInfo(role: "AXButton", title: "Beta", enabled: true, id: 1),
        ]
        let order2 = [
            UIElementInfo(role: "AXButton", title: "Beta", enabled: true, id: 0),
            UIElementInfo(role: "AXButton", title: "Alpha", enabled: true, id: 1),
        ]
        await presence.setWalks([order1, order2], windowIDs: ["win-order", "win-order"])
        _ = try await control.perform(.listElementsDiff(app: "Notes"), prompt: "", confirm: nil)
        let reorderDiff = try await control.perform(.listElementsDiff(app: "Notes"), prompt: "", confirm: nil)
        try require(reorderDiff.success && !reorderDiff.text.contains("변경 없음")
                    && reorderDiff.text.contains("#1→#0") && reorderDiff.text.contains("#0→#1"),
                    "pure reorder reports updated [#id] indices instead of claiming no changes")

        let partialDup1 = [
            UIElementInfo(role: "AXButton", title: "Delete", enabled: true, id: 0, axIdentifier: "row-1"),
            UIElementInfo(role: "AXButton", title: "Delete", enabled: true, id: 1, axIdentifier: nil),
        ]
        let partialDup2 = [
            UIElementInfo(role: "AXButton", title: "Delete", enabled: true, id: 0, axIdentifier: nil),
            UIElementInfo(role: "AXButton", title: "Delete", enabled: true, id: 1, axIdentifier: "row-1"),
        ]
        let partialDupDiff = MacPresence.diff(previous: partialDup1, current: partialDup2)
        try require(!partialDupDiff.isEmpty && partialDupDiff.ambiguousGroups.count == 1,
                    "partial-AXIdentifier duplicate swap reports change instead of empty diff")

        let longLeadingSecret = "MyP@ss9988 " + String(repeating: "x", count: 130) + " password"
        let maskedLong = SystemMacPresenceDriver.safeWalkTitle(from: [longLeadingSecret])
        try require(maskedLong == SecretText.Strict.hiddenLine && !maskedLong.contains("MyP@ss9988"),
                    "safeWalkTitle scrubs secret whose keyword lies past 120 chars before truncating")
        let maskedSecondary = SystemMacPresenceDriver.safeWalkTitle(from: ["MyP@ss9988", "Enter password"])
        try require(maskedSecondary == SecretText.Strict.hiddenLine && !maskedSecondary.contains("MyP@ss9988"),
                    "safeWalkTitle scrubs title when secondary AX text carries secret keyword")

        let sendResetRaw = ["Send password reset email"]
        let sendResetMasked = SystemMacPresenceDriver.safeWalkTitle(from: sendResetRaw)
        let sendResetElem = UIElementInfo(role: "AXButton", title: sendResetMasked, enabled: true, id: 0, texts: sendResetRaw)
        try require(sendResetMasked == SecretText.Strict.hiddenLine
                    && MacPresence.needsApproval(sendResetElem)
                    && MacPresence.describeOne(sendResetElem).contains(SecretText.Strict.hiddenLine)
                    && !MacPresence.describeOne(sendResetElem).contains("password"),
                    "masked send/password button hides title while keeping full raw texts for send/approval detection")
        await presence.setWalks([[sendResetElem]], windowIDs: ["win-send"])
        _ = try await control.perform(.listElements(app: "Notes"), prompt: "", confirm: nil)
        let maskedSendPress = try await control.perform(.pressElementBackground(app: "Notes", index: 0, role: nil, title: nil, diff: false),
                                                        prompt: "", confirm: nil)
        try require(!maskedSendPress.success,
                    "pressing masked 'Send password reset email' button by index still enforces outbound/approval gate")

        let showKeyRaw = ["Show API key status"]
        let showKeyElem = UIElementInfo(role: "AXButton", title: SystemMacPresenceDriver.safeWalkTitle(from: showKeyRaw),
                                        enabled: true, id: 0, texts: showKeyRaw)
        await presence.setWalks([[showKeyElem]], windowIDs: ["win-apikey"])
        _ = try await control.perform(.listElements(app: "Notes"), prompt: "", confirm: nil)
        actor StandingCapture {
            var standing: String?
            var sawCall = false
            func record(_ s: String?) { sawCall = true; standing = s }
        }
        let standingCap = StandingCapture()
        _ = try await control.perform(.pressElementBackground(app: "Notes", index: 0, role: nil, title: nil, diff: false),
                                      prompt: "", confirm: { req in
            await standingCap.record(req.standing)
            return .declined
        })
        let sawMaskedConfirm = await standingCap.sawCall
        let maskedStanding = await standingCap.standing
        try require(sawMaskedConfirm && maskedStanding == nil,
                    "masked button requires approval with standing == nil so standing approval cannot leak across masked buttons")

        let realDriver = SystemMacPresenceDriver()
        let postWorkRes: SystemMacPresenceDriver.QueueResult<Int?> = await realDriver.onQueue(deadline: Deadline(seconds: 0.05)) {
            Thread.sleep(forTimeInterval: 0.08)
            return nil
        }
        let postWorkTimedOut: Bool = if case .timedOut = postWorkRes { true } else { false }
        try require(postWorkTimedOut, "onQueue(deadline:) resolves .timedOut (not .value(nil)) when deadline expires during work()")
        let blockerStarted = DispatchSemaphore(value: 0)
        realDriver.queue.async {
            blockerStarted.signal()
            Thread.sleep(forTimeInterval: 0.7)
        }
        blockerStarted.wait()
        let queueStart = ContinuousClock.now
        let queueRes: SystemMacPresenceDriver.QueueResult<Int> = await realDriver.onQueue(deadline: Deadline(seconds: 0.15)) { 42 }
        let queueElapsed = ContinuousClock.now - queueStart
        let queueMs = Int(queueElapsed.components.seconds * 1_000 + queueElapsed.components.attoseconds / 1_000_000_000_000_000)
        let timedOutOK: Bool = if case .timedOut = queueRes { true } else { false }
        try require(timedOutOK && queueMs < 450,
                    "onQueue(deadline:) returns .timedOut within deadline even while serial queue is occupied (got \(queueMs)ms)")

        let targetAppName: String? = {
            let regulars = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            let candidate = regulars.first { $0.bundleIdentifier == "com.apple.finder" }
                ?? regulars.first { app in
                    let info = MomentApp(name: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "", pid: app.processIdentifier)
                    return !MomentContext.isBlocked(info)
                }
            return candidate?.bundleIdentifier ?? candidate?.localizedName
        }()
        let blocker2 = DispatchSemaphore(value: 0)
        realDriver.queue.async {
            blocker2.signal()
            Thread.sleep(forTimeInterval: 0.7)
        }
        blocker2.wait()
        let winStart = ContinuousClock.now
        let timedOutWindow = await realDriver.windowElements(app: targetAppName, limit: 10, deadline: Deadline(seconds: 0.15))
        let winElapsed = ContinuousClock.now - winStart
        let winMs = Int(winElapsed.components.seconds * 1_000 + winElapsed.components.attoseconds / 1_000_000_000_000_000)
        try require(timedOutWindow == nil && winMs < 450,
                    "windowElements(deadline:) returns nil (not empty AppWindowElements) on timeout (\(winMs)ms)")

        print("DARVIS_BACKGROUND_AX_OK")
    }
}
