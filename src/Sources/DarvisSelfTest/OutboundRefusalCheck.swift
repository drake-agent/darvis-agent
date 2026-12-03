import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost

extension SelfTest {
    static func outboundRefusalCheck() async throws {
        setbuf(stdout, nil)
        try await outboundPressCheck()
        try await outboundClickCheck()
        try await outboundKeyTypeCheck()
        try await outboundKeptCheck()
        print("DARVIS_OUTBOUND_REFUSAL_OK")
    }

    static let outboundRefusal = "결제나 보내기는 Darvis가 하지 않아요. 직접 해 주세요."

    private actor OutboundConfirms {
        var count = 0
        func add() { count += 1 }
    }

    private struct OutboundRun {
        let outcome: ComputerControl.Outcome
        let cards: Int
        let inputs: [String]
        var refused: Bool { !outcome.success && outcome.text == outboundRefusal && cards == 0 && inputs.isEmpty }
        var description: String { "\(outcome.text) cards=\(cards) inputs=\(inputs)" }
    }

    private static func outboundRun(_ call: ComputerCall, accept: Bool = true, elements: [UIElementInfo] = [], windowTexts: [String]? = [],
                                    laterElements: [UIElementInfo]? = nil,
                                    chain: [ComputerElement]? = nil, nextChains: [[ComputerElement]?] = [],
                                    focused: ComputerElement? = ComputerElement(role: "AXTextField")) async throws -> OutboundRun {
        let driver = FakeComputerDriver(), presence = FakePresence()
        await presence.set(elements: elements)
        await presence.set(windowTexts: windowTexts)
        await presence.set(laterElements: laterElements)
        await driver.set(focused: focused)
        let control = ComputerControl(driver: driver, presence: presence)
        if case .click = call { _ = try await control.perform(.look, prompt: "", confirm: nil) }
        await driver.set(chain: chain)
        await driver.set(nextChains: nextChains)
        await driver.clear()
        let log = OutboundConfirms()
        let confirm: ComputerControl.Confirm? = accept ? { _ in await log.add(); return .accepted } : nil
        let outcome = try await control.perform(call, prompt: "해 줘", confirm: confirm)
        let posted = await driver.events.filter { event in ["click ", "key ", "type "].contains { event.hasPrefix($0) } }
        let inputs = posted + (await presence.events).filter { $0.hasPrefix("press ") }
        return OutboundRun(outcome: outcome, cards: await log.count, inputs: inputs)
    }

    private static func press(_ title: String) -> ComputerCall { .pressElement(app: nil, role: nil, title: title) }
    private static func button(_ title: String) -> [ComputerElement] { [ComputerElement(role: "AXButton", texts: [title])] }

    private static func outboundPressCheck() async throws {
        for accept in [true, false] {
            let run = try await outboundRun(press("Send"), accept: accept, elements: [UIElementInfo(role: "AXButton", title: "Send", id: 0)])
            try require(run.refused, "a Send press is refused with no card and no press (confirmer \(accept ? "auto-accepting" : "missing")): \(run.description)")
        }
        for title in ["보내기", "Pay now", "결제하기", "Place your order", "주문하기", "Delete and send"] {
            for accept in [true, false] {
                let run = try await outboundRun(press(title), accept: accept, elements: [UIElementInfo(role: "AXButton", title: title, id: 0)])
                try require(run.refused, "a '\(title)' press is refused (confirmer \(accept ? "auto-accepting" : "missing")): \(run.description)")
            }
        }
        var run = try await outboundRun(press("Open"), elements: [UIElementInfo(role: "AXButton", title: "Open", id: 0, texts: ["Pay"])])
        try require(run.refused, "a press whose other read text is Pay is refused: \(run.description)")
        run = try await outboundRun(press("Confirm"), elements: [UIElementInfo(role: "AXButton", title: "Confirm", id: 0),
                                                                 UIElementInfo(role: "AXButton", title: "Pay now", id: 1)])
        try require(run.refused, "a Confirm press in a window that lists Pay now is refused: \(run.description)")
        run = try await outboundRun(press("Confirm"), elements: [UIElementInfo(role: "AXButton", title: "Confirm", id: 0)], windowTexts: ["Pay now"])
        try require(run.refused, "a Confirm press under a Pay now heading is refused: \(run.description)")
        run = try await outboundRun(press("Confirm"), elements: [UIElementInfo(role: "AXButton", title: "Confirm", id: 0), UIElementInfo(role: "AXButton", title: "Close", id: 1)],
                                    laterElements: [UIElementInfo(role: "AXButton", title: "Confirm", id: 0), UIElementInfo(role: "AXButton", title: "Pay now", id: 1)])
        try require(run.refused, "a Confirm press whose window shows Pay now by press time is refused: \(run.description)")
        run = try await outboundRun(press("Transfer"), elements: [UIElementInfo(role: "AXButton", title: "Transfer", id: 0)])
        try require(run.refused, "a Transfer press is refused: \(run.description)")
        run = try await outboundRun(press("Confirm"), elements: [UIElementInfo(role: "AXButton", title: "Confirm", id: 0)], windowTexts: nil)
        try require(run.refused, "a Confirm press in a window whose words were not all read is refused: \(run.description)")
        run = try await outboundRun(press("Confirm"), elements: ["Confirm", "Open", "Close"].enumerated().map { UIElementInfo(role: "AXButton", title: $1, id: $0) })
        try require(run.outcome.success && run.cards == 0 && run.inputs == ["press AXButton Confirm"],
                    "a Confirm press in a window with only Open and Close runs with no card: \(run.description)")
    }

    private static func outboundClickCheck() async throws {
        let at = ComputerCall.click(x: 300, y: 200)
        for (name, chain) in [("Send", button("Send")), ("Checkout", button("Checkout")), ("Transfer", button("Transfer")), ("empty", []), ("nil", nil)]
            as [(String, [ComputerElement]?)] {
            let run = try await outboundRun(at, chain: chain)
            try require(run.refused, "a click on the \(name) chain is refused: \(run.description)")
        }
        for chain in [[ComputerElement(role: "AXButton")], [ComputerElement(role: "AXImage"), ComputerElement(role: "AXButton", texts: [" "])]] {
            let run = try await outboundRun(at, chain: chain)
            try require(run.refused, "a click on a button with no readable word is refused: \(run.description)")
        }
        let run = try await outboundRun(at, chain: [ComputerElement(role: "AXButton", texts: ["확인"]), ComputerElement(role: "AXGroup", texts: ["결제 정보"])])
        try require(run.refused, "a 확인 click inside 결제 정보 is refused: \(run.description)")
        for (name, second) in [("Pay now", button("Pay now")), ("unread", nil)] as [(String, [ComputerElement]?)] {
            let run = try await outboundRun(at, chain: button("Open"), nextChains: [button("Open"), second])
            try require(run.refused, "an Open target that reads \(name) right before the button-down is refused: \(run.description)")
        }
        let still = try await outboundRun(at, chain: button("Open"), nextChains: [button("Open"), button("Open")])
        try require(still.outcome.success && still.cards == 0 && still.inputs == ["click 300,200"],
                    "an Open target that is still Open clicks exactly once with no card: \(still.description)")
        let posted = PostedEvents()
        let driver = SystemComputerDriver(postEvent: { posted.add("\($0.type.rawValue)") }, receiver: { _ in posted.add("read"); return .clear })
        let result = try await driver.checkedClick(CGPoint(x: 20, y: 20), refusal: { _ in outboundRefusal })
        try require(result == .refused(outboundRefusal) && posted.all == ["5", "read"],
                    "the real driver posts only the pointer move when the press-time read refuses (\(posted.all))")
    }

    private static func outboundKeyTypeCheck() async throws {
        for key in [ComputerKey.return, .cmdReturn, .space] {
            let run = try await outboundRun(.key(key))
            try require(run.refused, "press_key \(key.rawValue) is refused: \(run.description)")
        }
        let run = try await outboundRun(.type("hi"), focused: ComputerElement(role: "AXButton", texts: ["Send"]))
        try require(run.refused, "type_text with an AXButton focused is refused: \(run.description)")
    }

    private static func outboundKeptCheck() async throws {
        var run = try await outboundRun(press("Delete"), elements: [UIElementInfo(role: "AXButton", title: "Delete", id: 0)])
        try require(run.outcome.success && run.cards == 1 && run.inputs == ["press AXButton Delete"], "a Delete press shows one card and runs once: \(run.description)")
        run = try await outboundRun(.click(x: 300, y: 200), chain: button("Merge"))
        try require(run.outcome.success && run.cards == 1 && run.inputs == ["click 300,200"], "a Merge click shows one card and clicks once: \(run.description)")
        run = try await outboundRun(press("Close"), elements: [UIElementInfo(role: "AXButton", title: "Close", id: 0)])
        try require(run.outcome.success && run.cards == 0 && run.inputs == ["press AXButton Close"], "a Close press runs with no card: \(run.description)")
        run = try await outboundRun(.type("hi"), focused: ComputerElement(role: "AXTextField"))
        try require(run.outcome.success && run.cards == 0 && run.inputs == ["type hi"], "type_text into an AXTextField runs with no card: \(run.description)")
        run = try await outboundRun(.key(.tab))
        try require(run.outcome.success && run.cards == 0 && run.inputs == ["key tab"], "press_key Tab runs with no card: \(run.description)")
    }
}
