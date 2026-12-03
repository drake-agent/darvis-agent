import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost

extension SelfTest {
    static func ownWindowClickCheck() async throws {
        setbuf(stdout, nil)
        try ownWindowHitTest()
        try await ownWindowClickPath()
        try await ownWindowLateRefusal()
        try await ownWindowSystemDriver()
        print("DARVIS_OWN_WINDOW_CLICK_OK")
    }

    static let ownPID: Int32 = 4242
    static let clickAt = CGPoint(x: 500, y: 400)
    static let textEdit = ScreenWindow(pid: 900, owner: "TextEdit", bounds: CGRect(x: 100, y: 100, width: 800, height: 600))
    static let column = ScreenWindow(pid: ownPID, owner: "Darvis", bounds: CGRect(x: 400, y: 80, width: 360, height: 700), takesMouse: true)
    static let overlay = ScreenWindow(pid: ownPID, owner: "Darvis", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), takesMouse: false)
    static let dock = ScreenWindow(pid: 77, owner: "Dock", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900))

    private static func ownWindowHitTest() throws {
        func receiver(_ windows: [ScreenWindow]?, at point: CGPoint = clickAt) -> ClickReceiver {
            ClickReceiver.at(point, windows: windows, ownPID: ownPID)
        }
        try require(receiver([overlay, column, textEdit]) == .ownWindow, "a mouse-taking Darvis window on top at the point blocks")
        try require(receiver([overlay, dock, textEdit]) == .clear, "the mouse-ignoring overlay and the Dock layer let the click through")
        try require(receiver([textEdit, column]) == .clear, "a Darvis window below TextEdit does not block")
        try require(receiver(nil) == .unreadable, "an unreadable window list refuses")
        let unknown = ScreenWindow(pid: ownPID, owner: "Darvis", bounds: column.bounds, takesMouse: nil)
        try require(receiver([unknown, textEdit]) == .unreadable, "a Darvis window whose mouse state is unknown refuses")
        let faded = ScreenWindow(pid: ownPID, owner: "Darvis", bounds: column.bounds, alpha: 0, takesMouse: true)
        try require(receiver([faded, textEdit]) == .clear, "a fully transparent window is skipped, as windowOwner does")
        try require(receiver([column, textEdit], at: CGPoint(x: 200, y: 400)) == .clear, "a Darvis window beside the point does not block")
        try require(receiver([]) == .clear, "no window at the point (the desktop) does not block")
        print("PASS: own-window hit test: covered blocks; overlay, below, beside and transparent do not; unreadable refuses")
    }

    private static func ownWindowClickPath() async throws {
        struct Case { let name: String; let windows: [ScreenWindow]?; let chain: [ComputerElement]; let expected: String? }
        let textArea = [ComputerElement(role: "AXTextArea", texts: ["TextEdit"])]
        let send = [ComputerElement(role: "AXButton", texts: ["Send"])]
        let cases = [
            Case(name: "covered text area", windows: [overlay, column, textEdit], chain: textArea, expected: ComputerControl.ownWindowCovers),
            Case(name: "covered Send button", windows: [overlay, column, textEdit], chain: send, expected: ComputerControl.ownWindowCovers),
            Case(name: "unreadable window list", windows: nil, chain: textArea, expected: ComputerControl.windowsUnread),
            Case(name: "overlay on top", windows: [overlay, dock, textEdit], chain: textArea, expected: nil),
            Case(name: "Darvis window below", windows: [textEdit, column], chain: textArea, expected: nil)
        ]
        for item in cases {
            let driver = WindowListDriver(windows: [item.windows], chain: item.chain)
            let control = ComputerControl(driver: driver)
            _ = try await control.perform(.look, prompt: "", confirm: nil)
            let asked = ConfirmLog()
            let outcome = try await control.perform(.click(x: Double(clickAt.x), y: Double(clickAt.y)), prompt: "",
                                                    confirm: { await asked.add($0); return .accepted })
            let clicks = await driver.clicks, cards = await asked.requests.count
            if let expected = item.expected {
                try require(!outcome.success && outcome.text == expected && clicks.isEmpty && cards == 0,
                            "\(item.name): refused with '\(expected)', nothing clicked, no card (got '\(outcome.text)', \(clicks.count) clicks, \(cards) cards)")
            } else {
                try require(outcome.success && clicks == [clickAt] && cards == 0,
                            "\(item.name): the click reaches TextEdit (got '\(outcome.text)', \(clicks.count) clicks, \(cards) cards)")
            }
        }
        print("PASS: own-window click path: covered and unreadable refuse with no card and no click; overlay and below click")
    }

    private static func ownWindowLateRefusal() async throws {
        let driver = WindowListDriver(windows: [[textEdit, column], [overlay, column, textEdit]],
                                      chain: [ComputerElement(role: "AXButton", texts: ["Delete"])])
        let control = ComputerControl(driver: driver)
        _ = try await control.perform(.look, prompt: "", confirm: nil)
        let asked = ConfirmLog()
        let outcome = try await control.perform(.click(x: Double(clickAt.x), y: Double(clickAt.y)), prompt: "",
                                                confirm: { await asked.add($0); return .accepted })
        let clicks = await driver.clicks, reads = await driver.reads, cards = await asked.requests.count
        try require(!outcome.success && outcome.text == ComputerControl.ownWindowCovers && clicks.isEmpty && cards == 1 && reads >= 2,
                    "a Darvis window that appears before the button-down refuses it; one card only (got '\(outcome.text)', \(clicks.count) clicks, \(cards) cards, \(reads) reads)")
        print("PASS: own-window late check: a column that takes the mouse after the approval refuses the button-down")
    }

    private static func ownWindowSystemDriver() async throws {
        let posted = PostedEvents()
        let refusing = SystemComputerDriver(postEvent: { posted.add("\($0.type.rawValue)") }, receiver: { _ in posted.add("read"); return .ownWindow })
        let refused = try await refusing.guardedClick(CGPoint(x: 20, y: 20))
        try require(refused == .ownWindow && posted.all == ["5", "read"], "a late refusal posts the move only (\(posted.all))")
        let clicked = PostedEvents()
        let clear = SystemComputerDriver(postEvent: { event in clicked.add("\(event.type.rawValue)\(Thread.isMainThread ? "@main" : "")") },
                                         receiver: { _ in clicked.add("read@main"); return .clear })
        let receiver = try await clear.guardedClick(CGPoint(x: 20, y: 20))
        try require(receiver == .clear && Array(clicked.all.prefix(3)) == ["5", "read@main", "1@main"] && clicked.all.count == 4 && clicked.all[3].hasPrefix("2"),
                    "an allowed click is move, then read and button-down together on the main actor, then up (\(clicked.all))")
        print("PASS: own-window system driver: read and button-down in one main-actor step; a refusal sends neither button event")
    }
}

actor WindowListDriver: ComputerDriver {
    private var lists: [[ScreenWindow]?]
    private let chain: [ComputerElement]
    private(set) var clicks: [CGPoint] = []
    private(set) var reads = 0
    init(windows: [[ScreenWindow]?], chain: [ComputerElement]) { lists = windows; self.chain = chain }

    func clickReceiver(at point: CGPoint) async -> ClickReceiver {
        reads += 1
        let windows = lists[0]
        if lists.count > 1 { lists.removeFirst() }
        return ClickReceiver.at(point, windows: windows, ownPID: SelfTest.ownPID)
    }
    func accessibilityTrusted() async -> Bool { true }
    func openAccessibilitySettings() async {}
    func screenRecordingAllowed() async -> Bool { true }
    func requestScreenRecording() async {}
    func capture(maximumLongSide: Int) async throws -> ScreenCapture {
        ScreenCapture(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                      mapping: ScreenMapping.make(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2))
    }
    func elements(at point: CGPoint) async -> [ComputerElement]? { chain }
    func focusedElement() async -> ComputerElement? { nil }
    func click(_ point: CGPoint) async throws { clicks.append(point) }
    func type(_ chunk: String) async throws {}
    func press(_ key: ComputerKey) async throws {}
    func openApp(_ name: String) async throws -> String { name }
    func recognizeText() async throws -> [ScreenTextLine] { [] }
    func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws {}
}

final class PostedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    func add(_ event: String) { lock.withLock { events.append(event) } }
    var all: [String] { lock.withLock { events } }
}
