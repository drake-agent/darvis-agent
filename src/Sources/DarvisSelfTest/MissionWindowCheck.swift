import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import DarvisCore
import DarvisHost

extension SelfTest {
    static func missionWindowCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-mission-window-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try require(ChromeNativeBridge.operations.isSuperset(of: ["agentWindow", "agentShot", "agentFront"]),
                    "mission window: the Chrome bridge passes agentWindow, agentShot and agentFront to the extension")
        try missionWindowWireCheck()
        try await missionWindowPauseCheck(root: root)
        try await missionWindowWaitLimitCheck(root: root)
        try await missionWindowCachedPauseCheck(root: root)
        try await missionWindowInFlightPauseCheck(root: root)
        try await missionWindowFirstPageCheck(root: root)
        print("DARVIS_MISSION_WINDOW_OK")
    }

    static let windowBoard = "https://www.cafe-example.kr/board/42"
    static let windowSlow = "https://www.cafe-example.kr/board/43"
    static let windowFirst = "https://www.cafe-example.kr/board/44"

    private static func missionWindowWireCheck() throws {
        let data = Data([0xFF, 0xD8]) + Data(repeating: 0x5A, count: MissionShot.maximumJPEGBytes - 2)
        let reply = try JSONEncoder().encode(HostReply.missionShot(.init(taskID: UUID(), jpeg: data, takenAt: Date())))
        try require(reply.count <= 300_000, "mission window: the whole phone reply is at most 300 KB on the wire (\(reply.count))")
    }

    private static func missionWindowPauseCheck(root: URL) async throws {
        let scenario: [[String: Any]] = [
            ["tool": "open_page", "label": "login", "args": ["url": windowBoard, "why": "카페 글을 열어 볼게요"]],
            ["tool": "add_row", "label": "after", "args": ["cells": ["민지", "회원 글", "카페"], "source_url": windowBoard, "quote": ""]],
            ["tool": "open_page", "label": "slow", "args": ["url": windowSlow, "why": ""]],
            ["finish": "회원 글 하나를 표에 적었어요."]]
        let browser = WindowStubBrowser()
        let front = WindowStubFront()
        let inactivity: TimeInterval = 30
        let run = try MissionRun(root: root, name: "window", scenario: scenario, browser: browser, mode: "chrome",
                                 budgets: .init(inactivity: inactivity), front: front)
        let record = try await run.host.submit(.init(kind: .mission, prompt: "임무: 카페 회원 글 찾아 줘", target: "Chrome"))
        let paused = try await run.wait(record.id) { $0.mission?.needsPerson != nil }
        let releases = await browser.releases
        try require(paused.status == .running && paused.mission?.needsPerson == MissionState.loginNeeded
                    && paused.mission?.steps.last?.text == "로그인 필요 · 멈춤" && releases == ["로그인 필요 · Mac에서 직접"],
                    "mission window: a password screen pauses the mission (로그인 필요) and lets go of the tab instead of failing it")

        await browser.setWindow(sensitive: true)
        try await refused({ try await run.host.missionShot(record.id) }, "로그인 화면", "mission window: no picture while a password field shows")
        try await require(browser.shots == 0, "mission window: nothing was captured on the login page")

        let waitStart = ContinuousClock.now
        try await Task.sleep(for: .seconds(inactivity + 1))
        let waitedFor = ContinuousClock.now - waitStart
        try require(waitedFor > .seconds(inactivity), "mission window: the login wait (\(waitedFor)) is longer than the inactivity budget (else this check proves nothing)")
        let waited = try await requireRecord(run.store, record.id)
        try require(waited.status == .running && waited.mission?.needsPerson != nil,
                    "mission window: time spent waiting for a person does not trip the inactivity budget")

        await browser.setWindow(sensitive: false)
        try await Task.sleep(for: .seconds(2.1))
        try await refused({ try await run.host.missionShot(record.id) }, "로그인 화면", "mission window: no picture while the mission waits for the login step")
        try await require(browser.shots == 0, "mission window: nothing was captured during the login step")

        try await run.host.missionFront(record.id)
        let fronts = await browser.fronts, activations = await front.activations
        try require(fronts == 1 && activations == 1,
                    "mission window: Mac에서 하기 raises the mission's own window and activates Chrome")

        await browser.queueRead(.sensitive)
        try await refused({ try await run.host.missionResume(record.id) }, "아직 로그인", "mission window: resume on a page still showing a password field is refused")
        let still = try await requireRecord(run.store, record.id)
        let releasedAgain = await browser.releases.count
        try require(still.status == .running && still.mission?.needsPerson == MissionState.loginNeeded
                    && releasedAgain == 2, "mission window: it stays paused and the tab is let go again")

        await browser.queueRead(.page(windowBoard, delay: 0))
        await browser.setWindow(sensitive: true)
        try await refused({ try await run.host.missionResume(record.id) }, "아직 로그인", "mission window: resume while the window check still sees a password is refused")
        let shown = try await requireRecord(run.store, record.id)
        let releasedShown = await browser.releases.count
        try require(shown.status == .running && shown.mission?.needsPerson == MissionState.loginNeeded && releasedShown == 3,
                    "mission window: after 비밀번호 표시 it stays paused and the tab is let go again")

        await browser.queueRead(.page(windowBoard, delay: 0))
        await browser.setWindow(sensitive: false)
        await browser.setWindowFails(true)
        try await refused({ try await run.host.missionResume(record.id) }, "임무 창 읽기 실패", "mission window: resume when the window check fails is refused")
        let failed = try await requireRecord(run.store, record.id)
        let releasedFailed = await browser.releases.count
        try require(failed.status == .running && failed.mission?.needsPerson == MissionState.loginNeeded && releasedFailed == 4,
                    "mission window: a failed window check keeps the pause and lets go of the tab again")
        await browser.setWindowFails(false)

        await browser.queueRead(.page(windowBoard, delay: 0))
        await browser.setWindow(split: true)
        try await refused({ try await run.host.missionResume(record.id) }, "분할 화면", "mission window: resume while the tab is in a Chrome split is refused")
        let split = try await requireRecord(run.store, record.id)
        let releasedSplit = await browser.releases.count
        try require(split.status == .running && split.mission?.needsPerson == MissionState.loginNeeded && releasedSplit == 5,
                    "mission window: a split keeps the pause and lets go of the tab again")
        await browser.setWindow(split: false)

        await browser.queueRead(.page(windowBoard, delay: 0))
        await browser.setWindow(url: windowSlow)
        try await refused({ try await run.host.missionResume(record.id) }, "임무 창 바뀜", "mission window: resume whose check names another page is refused")
        let moved = try await requireRecord(run.store, record.id)
        let releasedMoved = await browser.releases.count
        try require(moved.mission?.needsPerson == MissionState.loginNeeded && releasedMoved == 6,
                    "mission window: a check of another page keeps the pause and lets go of the tab again")
        await browser.setWindow(url: windowBoard)

        await browser.queueRead(.page(windowBoard, delay: 0.5))
        async let first: Void = run.host.missionResume(record.id)
        try await Task.sleep(for: .milliseconds(100))
        try await refused({ try await run.host.missionResume(record.id) }, "다시 맡기는 중", "mission window: a second resume while one runs is refused")
        try await first
        let resumed = try await run.wait(record.id) { $0.mission?.rows.count == 1 }
        try await waitFor { (try? run.replies())?["after"] != nil }
        let replies = try run.replies()
        let login = replies["login"]?["result"] as? [String: Any]
        let reads = await browser.reads
        try require(resumed.mission?.needsPerson == nil && login?["success"] as? Bool == true && reads == 6,
                    "mission window: on a normal page the state clears and the paused step gets the page")
        try require((replies["after"]?["result"] as? [String: Any])?["success"] as? Bool == true,
                    "mission window: after the resume the mission takes its next step")

        try await waitFor { await browser.slowOpen }
        try await Task.sleep(for: .seconds(2.1))
        let shot = try await run.host.missionShot(record.id)
        let wire = try await HostRPC.handle(try JSONEncoder().encode(HostCall.missionShot(taskID: record.id)), client: run.host)
        guard case .missionShot(let phone) = try JSONDecoder().decode(HostReply.self, from: wire) else { throw CheckError.failed("phone shot reply") }
        let captures = await browser.shots
        try require(shot.taskID == record.id && shot.jpeg == WindowStubBrowser.jpeg && wire.count <= 300_000 && phone == shot && captures == 1,
                    "mission window: a working mission gets the extension's own JPEG of its tab, taken once, at most 300 KB on the wire")
        let again = try await run.host.missionShot(record.id), capturesAgain = await browser.shots
        try require(again.takenAt == shot.takenAt && capturesAgain == 1,
                    "mission window: a second call within 2 s gets the last picture again, no new capture")
        try await refused({ try await run.host.missionFront(record.id) }, "멈춤 상태 아님", "mission window: Mac에서 하기 refuses a mission that is not paused")
        try await refused({ try await run.host.missionResume(record.id) }, "멈춤 상태 아님", "mission window: 다시 맡기기 refuses a mission that is not paused")

        for refusal in ["로그인 화면 · 새 그림 없음", "임무 탭 가려짐", "임무 탭 분할 화면 · 새 그림 없음", "찍는 중 창 바뀜 · 그림 버림"] {
            try await Task.sleep(for: .seconds(2.1))
            await browser.setShot(.refuse(refusal))
            try await refused({ try await run.host.missionShot(record.id) }, refusal, "mission window: the extension's refusal (\(refusal)) gives no picture")
        }
        try await Task.sleep(for: .seconds(2.1))
        await browser.setShot(.picture(WindowStubBrowser.jpeg, url: "https://myaccount.google.com/security"))
        try await refused({ try await run.host.missionShot(record.id) }, "그림 못 찍는", "mission window: a picture of a page the mission may not open is not sent")
        try await Task.sleep(for: .seconds(2.1))
        await browser.setShot(.picture(Data("<html>".utf8), url: windowSlow))
        try await refused({ try await run.host.missionShot(record.id) }, "그림 찍기 실패", "mission window: a reply that is not a JPEG is not sent")
        try await Task.sleep(for: .seconds(2.1))
        await browser.setShot(.picture(Data([0xFF, 0xD8]) + Data(count: MissionShot.maximumJPEGBytes), url: windowSlow))
        try await refused({ try await run.host.missionShot(record.id) }, "그림 크기 초과", "mission window: a JPEG over the cap is refused, not cut")
        await browser.setShot(.normal)

        await browser.finishSlow()
        let finished = try await run.waitTerminal(record.id)
        try require(finished.status == .completed && finished.mission?.rows.count == 1, "mission window: the resumed mission completes")
        for (label, call) in [("shot", { _ = try await run.host.missionShot(record.id) }), ("front", { try await run.host.missionFront(record.id) }),
                              ("resume", { try await run.host.missionResume(record.id) })] as [(String, () async throws -> Void)] {
            try await refused(call, "끝난 임무", "mission window: \(label) refuses an ended mission")
        }
        let ended = try await HostRPC.handle(try JSONEncoder().encode(HostCall.missionShot(taskID: record.id)), client: run.host)
        guard case .failure = try JSONDecoder().decode(HostReply.self, from: ended) else { throw CheckError.failed("ended mission shot reached the phone") }
        let shotsAtEnd = await browser.shots
        try await refused({ try await run.host.missionShot(record.id) }, "끝난 임무", "mission window: shot refuses an ended mission")
        try await require(browser.shots == shotsAtEnd, "mission window: an ended mission's tab is never pictured and no old picture is sent")
    }

    private static func missionWindowWaitLimitCheck(root: URL) async throws {
        let scenario: [[String: Any]] = [
            ["tool": "open_page", "args": ["url": "https://www.cafe-example.kr/board/1", "why": ""]],
            ["tool": "add_row", "args": ["cells": ["a", "b", "c"], "source_url": "https://www.cafe-example.kr/board/1", "quote": ""]],
            ["tool": "open_page", "args": ["url": windowBoard, "why": ""]],
            ["finish": "끝"]]
        let browser = WindowStubBrowser()
        let run = try MissionRun(root: root, name: "window-limit", scenario: scenario, browser: browser, mode: "chrome",
                                 budgets: .init(personWait: 2), front: WindowStubFront())
        let record = try await run.host.submit(.init(kind: .mission, prompt: "임무: 오래 기다리면 멈추기", target: "Chrome"))
        let finished = try await run.waitTerminal(record.id)
        try require(finished.status == .failed && finished.error == "2초 동안 로그인 기다림 · 임무 중단됨 · 여기까지 찾은 내용은 표에 남아 있어요."
                    && finished.mission?.rows.count == 1 && finished.mission?.needsPerson == nil,
                    "mission window: a wait over the limit ends the mission like inactivity, keeping the found rows")
    }

    private static func missionWindowCachedPauseCheck(root: URL) async throws {
        let scenario: [[String: Any]] = [
            ["tool": "open_page", "args": ["url": windowFirst, "why": ""]],
            ["tool": "open_page", "args": ["url": windowSlow, "why": ""]],
            ["tool": "open_page", "args": ["url": windowBoard, "why": ""]],
            ["finish": "끝"]]
        let browser = WindowStubBrowser()
        let run = try MissionRun(root: root, name: "window-cached", scenario: scenario, browser: browser, mode: "chrome",
                                 budgets: .init(personWait: 3), front: WindowStubFront())
        await browser.holdBoard()
        let record = try await run.host.submit(.init(kind: .mission, prompt: "임무: 그림 뒤 로그인", target: "Chrome"))
        try await waitFor { await browser.slowOpen }
        await browser.finishSlow()
        try await waitFor { await browser.boardOpen }
        let shot = try await run.host.missionShot(record.id)
        try await require(browser.shots == 1 && !shot.jpeg.isEmpty, "mission window: a working mission is pictured once")
        await browser.releaseBoard()
        _ = try await run.wait(record.id) { $0.mission?.needsPerson != nil }
        try require(Date().timeIntervalSince(shot.takenAt) < MissionShot.minimumInterval,
                    "mission window: the pause came within the picture's 2 s reuse window (else this check proves nothing)")
        try await refused({ try await run.host.missionShot(record.id) }, "로그인 화면",
                          "mission window: the cached picture is not sent once the mission waits for the login step")
        let wire = try await HostRPC.handle(try JSONEncoder().encode(HostCall.missionShot(taskID: record.id)), client: run.host)
        guard case .failure = try JSONDecoder().decode(HostReply.self, from: wire) else {
            throw CheckError.failed("mission window: a picture reached the phone while the mission waits for a person")
        }
        try await require(browser.shots == 1, "mission window: nothing more was captured after the pause")
        _ = try await run.waitTerminal(record.id)
    }

    private static func missionWindowInFlightPauseCheck(root: URL) async throws {
        let scenario: [[String: Any]] = [
            ["tool": "open_page", "args": ["url": windowFirst, "why": ""]],
            ["tool": "open_page", "args": ["url": windowSlow, "why": ""]],
            ["tool": "open_page", "args": ["url": windowBoard, "why": ""]],
            ["finish": "끝"]]
        let browser = WindowStubBrowser()
        let run = try MissionRun(root: root, name: "window-in-flight", scenario: scenario, browser: browser, mode: "chrome",
                                 budgets: .init(personWait: 3), front: WindowStubFront())
        let record = try await run.host.submit(.init(kind: .mission, prompt: "임무: 찍는 중 로그인", target: "Chrome"))
        try await waitFor { await browser.slowOpen }
        await browser.setShot(.held)
        let host = run.host, id = record.id
        let pending = Task { try await host.missionShot(id) }
        try await waitFor { await browser.shots == 1 }
        await browser.finishSlow()
        _ = try await run.wait(record.id) { $0.mission?.needsPerson != nil }
        await browser.releaseShot()
        try await refused({ try await pending.value }, "로그인 화면", "mission window: a picture that arrives after the login pause began is not sent")
        _ = try await run.waitTerminal(record.id)
    }

    private static func missionWindowFirstPageCheck(root: URL) async throws {
        let scenario: [[String: Any]] = [
            ["tool": "open_page", "args": ["url": windowSlow, "why": ""]],
            ["finish": "끝"]]
        let browser = WindowStubBrowser()
        let run = try MissionRun(root: root, name: "window-first-page", scenario: scenario, browser: browser, mode: "chrome",
                                 front: WindowStubFront())
        let record = try await run.host.submit(.init(kind: .mission, prompt: "임무: 첫 페이지 전 창 보기", target: "Chrome"))
        try await waitFor { await browser.slowOpen }
        try await refused({ try await run.host.missionShot(record.id) }, "페이지 여는 중",
                          "mission window: before the mission's first page opens, no picture (the extension's tab is an earlier mission's)")
        try await require(browser.shots == 0, "mission window: nothing was captured before the first page")
        await browser.finishSlow()
        _ = try await run.waitTerminal(record.id)
    }

    private static func refused<T>(_ work: () async throws -> T, _ reason: String, _ label: String) async throws {
        do { _ = try await work() } catch let error as DarvisError {
            try require(error.localizedDescription.contains(reason), label + " (\(error.localizedDescription))")
            return
        }
        throw CheckError.failed(label + ": not refused")
    }

    private static func requireRecord(_ store: TaskStore, _ id: UUID) async throws -> TaskRecord {
        guard let record = await store.get(id) else { throw CheckError.failed("record \(id) missing") }
        return record
    }

    private static func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 { if await condition() { return }; try await Task.sleep(for: .milliseconds(20)) }
        throw CheckError.failed("condition not reached")
    }
}

actor WindowStubBrowser: MissionBrowser {
    static let jpeg: Data = {
        let data = NSMutableData()
        guard let context = CGContext(data: nil, width: 590, height: 430, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }()
    enum Read { case sensitive, page(String, delay: TimeInterval) }
    enum Shot { case normal, refuse(String), picture(Data, url: String), held }
    private(set) var releases: [String] = []
    private(set) var fronts = 0
    private(set) var reads = 0
    private(set) var shots = 0
    private(set) var slowOpen = false
    private(set) var boardOpen = false
    private var queued: [Read] = []
    private var info = MissionWindowInfo(url: SelfTest.windowBoard, state: "normal", tabActive: true, split: false, sensitive: false)
    private var slowGate: CheckedContinuation<Void, Never>?
    private var shotGate: CheckedContinuation<Void, Never>?
    private var boardGate: CheckedContinuation<Void, Never>?
    private var holdsBoard = false
    private var windowFails = false
    private var nextShot = Shot.normal

    func setWindow(sensitive: Bool) { info.sensitive = sensitive }
    func setWindow(split: Bool) { info.split = split }
    func setWindow(url: String) { info.url = url }
    func setWindowFails(_ value: Bool) { windowFails = value }
    func setShot(_ shot: Shot) { nextShot = shot }
    func releaseShot() { shotGate?.resume(); shotGate = nil }
    func queueRead(_ read: Read) { queued.append(read) }
    func finishSlow() { slowGate?.resume(); slowGate = nil }
    func holdBoard() { holdsBoard = true }
    func releaseBoard() { boardGate?.resume(); boardGate = nil; holdsBoard = false }

    func open(_ url: URL, note: String) async throws -> MissionPage {
        if url.absoluteString == SelfTest.windowBoard {
            if holdsBoard {
                boardOpen = true
                await withCheckedContinuation { boardGate = $0 }
            }
            throw MissionBrowserError.sensitive
        }
        if url.absoluteString == SelfTest.windowSlow {
            slowOpen = true
            await withCheckedContinuation { slowGate = $0 }
        }
        return MissionPage(url: url.absoluteString, title: "카페 글", text: "회원만 보는 글이에요.", atEnd: true)
    }

    func scroll() async throws -> MissionPage { throw MissionBrowserError.sensitive }
    func checkNetwork(host: String) async throws {}
    func mark(quote: String, label: String) async throws -> Bool { false }
    func note(_ text: String, count: Int?, countLabel: String?) async throws -> Bool { false }
    func release(_ note: String) async { releases.append(note) }

    func readCurrent() async throws -> MissionPage {
        reads += 1
        guard !queued.isEmpty else { throw MissionBrowserError.sensitive }
        switch queued.removeFirst() {
        case .sensitive: throw MissionBrowserError.sensitive
        case .page(let url, let delay):
            try await Task.sleep(for: .seconds(delay))
            return MissionPage(url: url, title: "카페 글", text: "로그인 뒤 보이는 회원 글이에요.", atEnd: true)
        }
    }

    func window() async throws -> MissionWindowInfo {
        guard !windowFails else { throw MissionBrowserError.closed }
        return info
    }

    func shot() async throws -> MissionTabShot {
        shots += 1
        switch nextShot {
        case .normal: return MissionTabShot(jpeg: Self.jpeg, url: SelfTest.windowSlow)
        case .refuse(let reason): throw DarvisError.unsupported(reason)
        case .picture(let data, let url): return MissionTabShot(jpeg: data, url: url)
        case .held:
            await withCheckedContinuation { shotGate = $0 }
            return MissionTabShot(jpeg: Self.jpeg, url: SelfTest.windowSlow)
        }
    }

    func front() async throws { fronts += 1 }
}

actor WindowStubFront: MissionBrowserActivating {
    private(set) var activations = 0
    func activateBrowser() async throws { activations += 1 }
}
