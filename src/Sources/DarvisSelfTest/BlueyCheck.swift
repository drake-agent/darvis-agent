import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import DarvisCore
import DarvisHost

actor FakeComputerDriver: ComputerDriver {
    var events: [String] = []
    var trusted = true
    var screenAllowed = true
    var chain: [ComputerElement]? = [ComputerElement(role: "AXTextArea")]
    var focused: ComputerElement? = ComputerElement(role: "AXTextArea")
    var mapping = ScreenMapping.make(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2)
    var jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
    var onType: (@Sendable (Int) -> Void)?
    var focusAfterType: (count: Int, element: ComputerElement?)?

    var nextChains: [[ComputerElement]?] = []
    func set(chain: [ComputerElement]?) { self.chain = chain }
    func set(nextChains: [[ComputerElement]?]) { self.nextChains = nextChains }
    func set(focused: ComputerElement?) { self.focused = focused }
    func set(trusted: Bool, screen: Bool) { self.trusted = trusted; screenAllowed = screen }
    func set(jpeg: Data, mapping: ScreenMapping) { self.jpeg = jpeg; self.mapping = mapping }
    func set(onType: (@Sendable (Int) -> Void)?) { self.onType = onType }
    func set(focusAfterType count: Int, to element: ComputerElement?) { focusAfterType = (count, element) }
    func clear() { events.removeAll() }

    func accessibilityTrusted() async -> Bool { trusted }
    func openAccessibilitySettings() async { events.append("open-accessibility-settings") }
    func screenRecordingAllowed() async -> Bool { screenAllowed }
    func requestScreenRecording() async { events.append("request-screen-recording") }
    func capture(maximumLongSide: Int) async throws -> ScreenCapture { events.append("capture"); return ScreenCapture(jpeg: jpeg, mapping: mapping) }
    func elements(at point: CGPoint) async -> [ComputerElement]? {
        events.append("ax \(Int(point.x)),\(Int(point.y))")
        return nextChains.isEmpty ? chain : nextChains.removeFirst()
    }
    func focusedElement() async -> ComputerElement? { focused }
    func click(_ point: CGPoint) async throws { events.append("click \(Int(point.x)),\(Int(point.y))") }
    func type(_ chunk: String) async throws {
        events.append("type \(chunk)")
        let typed = events.filter { $0.hasPrefix("type ") }.count
        if let move = focusAfterType, move.count == typed { focused = move.element }
        onType?(typed)
    }
    func press(_ key: ComputerKey) async throws { events.append("key \(key.rawValue)") }
    func openApp(_ name: String) async throws -> String { events.append("open \(name)"); return name }
    var textLines: [ScreenTextLine] = []
    func set(lines: [ScreenTextLine]) { textLines = lines }
    func recognizeText() async throws -> [ScreenTextLine] { events.append("ocr"); return textLines }
    var onScroll: (@Sendable (Int) -> Void)?
    func set(onScroll: (@Sendable (Int) -> Void)?) { self.onScroll = onScroll }
    func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws {
        events.append("scroll \(direction.rawValue) \(Int(point.x)),\(Int(point.y)) \(Int(distance))")
        onScroll?(events.filter { $0.hasPrefix("scroll ") }.count)
    }
}

@MainActor final class FakePresenter: ComputerPresenter {
    var moves: [CGPoint] = []
    var appeared = 0
    var hidden = 0
    func fly(to point: CGPoint, label: String?) async { moves.append(point) }
    func appear() { appeared += 1 }
    func hide() { hidden += 1 }
    var focused: [(CGRect, Int)] = []
    func focus(region: CGRect, lines: [ScreenTextLine]) async { focused.append((region, lines.count)) }
}

actor ConfirmLog {
    var requests: [CodexApprovalRequest] = []
    func add(_ request: CodexApprovalRequest) { requests.append(request) }
}

extension SelfTest {
    static func blueyCheck() async throws {
        setbuf(stdout, nil)
        try blueyParseCheck()
        try blueyMappingCheck()
        try await blueyGuardCheck()
        try await blueyStopCheck()
        try await blueyReadCheck()
        try blueyDS4Check()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bluey-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await blueyProtocolCheck(root: root)
        print("DARVIS_BLUEY_OK")
    }

    private static func blueyParseCheck() throws {
        let valid: [(String, Any?, ComputerCall)] = [
            ("look_at_screen", nil, .look), ("look_at_screen", [String: Any](), .look),
            ("point_at", ["x": 10, "y": 20.5, "label": "저지 1번"], .point(x: 10, y: 20.5, label: "저지 1번")),
            ("point_at", #"{"x":0,"y":0,"label":""}"#, .point(x: 0, y: 0, label: "")),
            ("click", ["x": 100, "y": 200], .click(x: 100, y: 200)),
            ("type_text", ["text": "안녕 Emily, Blueberry 앱 만들었어"], .type("안녕 Emily, Blueberry 앱 만들었어")),
            ("press_key", ["key": "cmd+return"], .key(.cmdReturn)), ("press_key", ["key": "tab"], .key(.tab)),
            ("open_any_app", ["name": "ChatGPT"], .openApp("ChatGPT")), ("open_any_app", ["name": "com.apple.TextEdit"], .openApp("com.apple.TextEdit")),
            ("scroll", ["x": 700, "y": 400, "direction": "down", "pages": 1], .scroll(x: 700, y: 400, direction: .down, pages: 1)),
            ("scroll", ["x": 0, "y": 0, "direction": "up", "pages": 0.5], .scroll(x: 0, y: 0, direction: .up, pages: 0.5))]
        for (tool, arguments, expected) in valid {
            try require(try ConversationTools.parse(tool, arguments: arguments, allowComputer: true) == .computer(expected), "computer tool parses: \(tool) \(expected)")
        }
        let invalid: [(String, Any?)] = [
            ("look_at_screen", ["x": 1]), ("point_at", ["x": 1, "label": ""]), ("point_at", ["x": "1", "y": 2, "label": ""]),
            ("click", ["x": -1, "y": 2]), ("click", ["x": 1, "y": 2, "button": "right"]), ("click", ["x": true, "y": 2]), ("click", ["x": 1]),
            ("type_text", ["text": "첫 줄\n보내기"]), ("type_text", ["text": "엔터\r"]), ("type_text", ["text": "  "]),
            ("type_text", ["text": "password=synthetic-test-only"]), ("type_text", ["text": String(repeating: "가", count: 800)]),
            ("press_key", ["key": "cmd+q"]), ("press_key", ["key": "Return"]), ("press_key", [String: Any]()),
            ("open_any_app", ["name": "/Applications/Terminal.app"]), ("open_any_app", ["name": ""]),
            ("scroll", ["x": 1, "y": 1, "direction": "sideways", "pages": 1]), ("scroll", ["x": 1, "y": 1, "direction": "down", "pages": 9]),
            ("scroll", ["x": 1, "y": 1, "direction": "down"]), ("scroll", ["x": 1, "y": 1, "direction": "down", "pages": true])]
        for (tool, arguments) in invalid {
            do { _ = try ConversationTools.parse(tool, arguments: arguments, allowComputer: true); throw CheckError.failed("invalid computer call accepted: \(tool) \(String(describing: arguments))") }
            catch is CheckError { throw CheckError.failed("invalid computer call accepted: \(tool)") } catch {}
        }
        print("PASS: bad computer tool arguments are rejected (incl. newline, credentials, unknown keys, paths)")
        for tool in ConversationTools.computerNames {
            do { _ = try ConversationTools.parse(tool, arguments: ["x": 1, "y": 1]); throw CheckError.failed("computer tool parsed without allowComputer: \(tool)") }
            catch is CheckError { throw CheckError.failed("computer tool parsed without allowComputer: \(tool)") } catch {}
        }
        print("PASS: computer tools parse only for a thread that registered them")
        for prompt in ["크롬에서 ESPN 열고 1번 선수 가리켜", "그러면서 ESPN 열고 일본 선수 가르켜", "채팅 열어줘", "ChatGPT 열고 새 대화 시작해",
                       "클로드 앱 화면 읽어줘", "open Safari and scroll down"] {
            try require(ConversationPrompting.effort(for: prompt, base: "low") == "high", "screen/app request thinks harder: \(prompt)")
        }
        for prompt in ["심심해", "서울 날씨 어때?", "지금 몇 시야", "What's the weather like?", "내 이름은 알렉스야"] {
            try require(ConversationPrompting.effort(for: prompt, base: "low") == "low", "casual chat stays quick: \(prompt)")
        }
        try require(ConversationPrompting.effort(for: "크롬 열어줘", base: "max") == "max", "deep-reasoning setting is kept")
        print("PASS: screen/app requests run at high effort, chat stays low")
    }

    private static func blueyMappingCheck() throws {
        let secondary = ScreenMapping.make(displayID: 2, bounds: CGRect(x: 1728, y: -200, width: 1440, height: 900), backingScale: 2)
        try require(secondary.imageWidth == 1440 && secondary.imageHeight == 900, "scale-2 display is captured at most 1440 px on its long side")
        try require(secondary.globalPoint(x: 0, y: 0) == CGPoint(x: 1728, y: -200) && secondary.globalPoint(x: 720, y: 450) == CGPoint(x: 2448, y: 250),
                    "image pixels map onto a secondary display above and right of the main one")
        let left = ScreenMapping.make(displayID: 3, bounds: CGRect(x: -1920, y: 0, width: 1920, height: 1080), backingScale: 2)
        try require(left.imageWidth == 1440 && left.imageHeight == 810 && left.globalPoint(x: 720, y: 405) == CGPoint(x: -960, y: 540),
                    "a scale-2 display left of the main one maps with a negative origin (1 image px = 1.33 pt)")
        let small = ScreenMapping.make(displayID: 4, bounds: CGRect(x: 0, y: 0, width: 640, height: 400), backingScale: 2)
        try require(small.imageWidth == 1280 && small.globalPoint(x: 640, y: 400) == CGPoint(x: 320, y: 200), "small scale-2 display keeps native pixels (2 px per pt)")
        try require(secondary.globalPoint(x: 1440, y: 10) == nil && secondary.globalPoint(x: 10, y: -1) == nil && secondary.globalPoint(x: .nan, y: 1) == nil,
                    "coordinates outside the image are refused")
    }

    private static func blueyGuardCheck() async throws {
        let driver = FakeComputerDriver()
        let control = ComputerControl(driver: driver, typingPause: .zero)
        let presenter = await FakePresenter()
        control.setPresenter(presenter)
        let typing = "메모에 안녕이라고 써 줘"
        do { _ = try await control.perform(.click(x: 10, y: 10), prompt: typing, confirm: nil); throw CheckError.failed("click before look accepted") }
        catch is CheckError { throw CheckError.failed("click before look accepted") } catch {}
        let look = try await control.perform(.look, prompt: typing, confirm: nil)
        try require(look.image != nil && look.text.contains("1440×900") && control.lastMapping?.imageWidth == 1440, "look_at_screen returns the image and remembers its mapping")

        func run(_ call: ComputerCall, prompt: String, answer: ConversationConfirmation?) async throws -> (ComputerControl.Outcome, [String], Int) {
            await driver.clear()
            let log = ConfirmLog()
            let confirm: ComputerControl.Confirm? = answer.map { answer in { request in await log.add(request); return answer } }
            let outcome = try await control.perform(call, prompt: prompt, confirm: confirm)
            return (outcome, await driver.events, await log.requests.count)
        }
        var (outcome, events, asked) = try await run(.key(.return), prompt: typing, answer: nil)
        try require(!outcome.success && !events.contains("key return") && asked == 0, "Return with no confirmation path is refused")
        (outcome, events, asked) = try await run(.key(.return), prompt: typing, answer: .declined)
        try require(outcome.text == ComputerControl.outboundRefused && !events.contains("key return") && asked == 0, "Return is refused with no card")
        (outcome, events, asked) = try await run(.key(.cmdReturn), prompt: typing, answer: .accepted)
        try require(outcome.text == ComputerControl.outboundRefused && events.isEmpty && asked == 0,
                    "cmd+return is refused with no card even with an accepting confirmer")
        (outcome, events, asked) = try await run(.key(.return), prompt: "엔터 쳐", answer: nil)
        try require(!outcome.success && events.isEmpty && asked == 0, "explicit Return words still require per-action confirmation")
        for prompt in ["글만 입력해. 보내지 마", "don't send yet", "내용을 입력해"] {
            (outcome, events, asked) = try await run(.key(.return), prompt: prompt, answer: .declined)
            try require(!outcome.success && events.isEmpty && asked == 0, "prompt words never authorize Return: \(prompt)")
        }
        (outcome, events, asked) = try await run(.key(.tab), prompt: typing, answer: nil)
        try require(outcome.success && events == ["key tab"], "ordinary keys act first")
        (outcome, events, asked) = try await run(.scroll(x: 720, y: 450, direction: .down, pages: 1), prompt: typing, answer: nil)
        try require(outcome.success && events == ["scroll down 720,450 180", "scroll down 720,450 180", "scroll down 720,450 180", "scroll down 720,450 180"]
                    && asked == 0 && outcome.text.contains("look_at_screen"),
                    "scroll acts at the mapped point by 80% of the screen per page, without confirmation, and asks for a new look")

        let refusedChains: [(String, [ComputerElement]?)] = [
            ("Send button", [ComputerElement(role: "AXButton", texts: ["Send"])]),
            ("보내기 text inside a button", [ComputerElement(role: "AXStaticText", texts: ["보내기"]), ComputerElement(role: "AXButton")]),
            ("결제 link", [ComputerElement(role: "AXLink", texts: ["지금 결제하기"])]),
            ("AX lookup failed", nil), ("AX returned nothing", [])]
        for (name, chain) in refusedChains {
            await driver.set(chain: chain)
            for answer in [nil, ConversationConfirmation.accepted] {
                (outcome, events, asked) = try await run(.click(x: 300, y: 200), prompt: typing, answer: answer)
                try require(outcome.text == ComputerControl.outboundRefused && asked == 0 && !events.contains { $0.hasPrefix("click") },
                            "a pay, send or unread click target is refused with no card: \(name)")
            }
        }
        let gatedChains: [(String, [ComputerElement]?)] = [
            ("Delete button", [ComputerElement(role: "AXButton", texts: ["Delete"])]),
            ("병합 link", [ComputerElement(role: "AXLink", texts: ["병합하기"])])]
        for (name, chain) in gatedChains {
            await driver.set(chain: chain)
            (outcome, events, asked) = try await run(.click(x: 300, y: 200), prompt: typing, answer: nil)
            try require(!outcome.success && !events.contains { $0.hasPrefix("click") }, "click is gated: \(name)")
            (outcome, events, asked) = try await run(.click(x: 300, y: 200), prompt: typing, answer: .expired)
            try require(!outcome.success && asked == 1 && !events.contains { $0.hasPrefix("click") }, "gated click asks and an expired answer never clicks: \(name)")
        }
        await driver.set(chain: [ComputerElement(role: "AXButton", texts: ["Merge"])])
        (outcome, events, asked) = try await run(.click(x: 300, y: 200), prompt: "PR 머지해", answer: nil)
        try require(!outcome.success && !events.contains("click 300,200") && asked == 0, "merge words do not bypass confirmation")
        (outcome, events, asked) = try await run(.click(x: 300, y: 200), prompt: "PR 머지해", answer: .accepted)
        try require(outcome.success && events.last == "click 300,200" && asked == 1 && events.filter { $0.hasPrefix("ax ") }.count == 3,
                    "confirmed Merge clicks once, after the target is read again and once more right before the button-down")
        await driver.clear()
        let moved = ConfirmLog()
        let movedClick = try await control.perform(.click(x: 300, y: 200), prompt: "PR 머지해", confirm: { request in
            await moved.add(request)
            await driver.set(chain: [ComputerElement(role: "AXButton", texts: ["Cancel"])])
            return .accepted
        })
        let movedEvents = await driver.events
        try require(!movedClick.success && movedClick.text.contains("바뀌어") && !movedEvents.contains { $0.hasPrefix("click") },
                    "a click whose target changed after approval is not sent")
        await driver.set(focused: ComputerElement(role: "AXTextArea", texts: ["draft"]))
        let returnKey = try await control.perform(.key(.return), prompt: typing, confirm: { _ in .accepted })
        let returnEvents = await driver.events
        try require(returnKey.text == ComputerControl.outboundRefused && !returnEvents.contains("key return"),
                    "Return into a text area is refused too, whatever the confirmer would answer")
        await driver.set(focused: ComputerElement(role: "AXTextArea"))
        await driver.set(chain: [ComputerElement(role: "AXButton", texts: ["Bold"]), ComputerElement(role: "AXToolbar")])
        (outcome, events, asked) = try await run(.click(x: 300, y: 200), prompt: typing, answer: nil)
        try require(outcome.success && events == ["ax 300,200", "ax 300,200", "click 300,200"] && asked == 0,
                    "an ordinary button click acts first (its target read again right before the button-down)")
        await driver.set(chain: [ComputerElement(role: "AXStaticText", texts: ["Send feedback"]), ComputerElement(role: "AXGroup")])
        (outcome, _, _) = try await run(.click(x: 5, y: 5), prompt: typing, answer: nil)
        try require(!outcome.success, "send words outside a button or link gate too (gate-p1 V6b)")
        let moves = await presenter.moves
        try require(moves.contains(CGPoint(x: 300, y: 200)), "the character flies to every click target")

        _ = try await run(.point(x: 720, y: 450, label: "1번"), prompt: typing, answer: nil)
        let pointed = await presenter.moves.last
        try require(pointed == CGPoint(x: 720, y: 450), "point_at moves only the character")

        await driver.set(focused: ComputerElement(role: "AXTextField", subrole: "AXSecureTextField"))
        (outcome, events, _) = try await run(.type("hunter2-like"), prompt: typing, answer: nil)
        try require(!outcome.success && events.isEmpty, "type_text refuses a secure text field")
        await driver.set(focused: nil)
        (outcome, events, _) = try await run(.type("안녕"), prompt: typing, answer: nil)
        try require(!outcome.success && events.isEmpty, "type_text refuses when the focused element cannot be read")
        await driver.set(focused: ComputerElement(role: "AXTextArea"))
        (outcome, events, _) = try await run(.type("안녕하세요 Bluey 테스트입니다 한글도 잘 들어가요"), prompt: typing, answer: nil)
        try require(outcome.success && events.count > 1 && events.map { String($0.dropFirst(5)) }.joined() == "안녕하세요 Bluey 테스트입니다 한글도 잘 들어가요"
                    && events.allSatisfy { $0.dropFirst(5).utf16.count <= 20 }, "type_text sends Korean in chunks of at most 20 UTF-16 units")

        await driver.set(trusted: false, screen: true)
        (outcome, events, _) = try await run(.click(x: 1, y: 1), prompt: "엔터", answer: nil)
        try require(!outcome.success && events == ["open-accessibility-settings"], "no accessibility trust: refuse and open the settings pane")
        (outcome, events, _) = try await run(.type("x"), prompt: typing, answer: nil)
        try require(!outcome.success && events.isEmpty, "the settings pane opens once per launch")
        await driver.set(trusted: true, screen: false)
        (outcome, events, _) = try await run(.look, prompt: typing, answer: nil)
        try require(!outcome.success && outcome.image == nil && events == ["request-screen-recording"] && outcome.text.utf8.count < 400, "no screen recording: ask once and say so")
        (outcome, events, _) = try await run(.look, prompt: typing, answer: nil)
        try require(!outcome.success && events.isEmpty, "screen recording is requested once per launch")
        (outcome, events, _) = try await run(.point(x: 10, y: 10, label: ""), prompt: typing, answer: nil)
        try require(outcome.success, "point_at needs no permission")
    }

    private static func blueyStopCheck() async throws {
        let driver = FakeComputerDriver()
        let control = ComputerControl(driver: driver, typingPause: .zero)
        let presenter = await FakePresenter()
        control.setPresenter(presenter)
        await driver.set(onType: { count in if count == 2 { control.stop() } })
        let text = String(repeating: "가나다라마바사아자차", count: 6)
        do { _ = try await control.perform(.type(text), prompt: "써 줘", confirm: nil); throw CheckError.failed("stopped typing finished") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("멈추라고"), "stop reports that the rest was not done") }
        let typed = await driver.events.filter { $0.hasPrefix("type ") }.count
        try require(typed == 2 && ComputerControl.chunks(text).count > 2, "stop flag aborts a multi-chunk typing action midway (2 of \(ComputerControl.chunks(text).count) chunks)")
        try await Task.sleep(for: .milliseconds(50))
        let hidden = await presenter.hidden
        try require(hidden == 1, "stop hides the character")
        await driver.clear()
        _ = try await control.perform(.look, prompt: "내려 봐", confirm: nil)
        await driver.set(onScroll: { count in if count == 2 { control.stop() } })
        do { _ = try await control.perform(.scroll(x: 100, y: 100, direction: .down, pages: 3), prompt: "내려 봐", confirm: nil); throw CheckError.failed("stopped scroll finished") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("멈추라고"), "stop during a long scroll reports that the rest was not done") }
        let scrolled = await driver.events.filter { $0.hasPrefix("scroll ") }.count
        try require(scrolled == 2, "the stop key halts a three-page scroll after the piece in flight (2 of 12 pieces)")
        await driver.set(onScroll: nil)
        try await Task.sleep(for: .milliseconds(50))
        let after = try await control.perform(.key(.tab), prompt: "써 줘", confirm: nil)
        try require(after.success, "actions started after a stop run normally")
        await driver.clear()
        await driver.set(onType: nil)
        let task = Task { try await control.perform(.type(text), prompt: "써 줘", confirm: nil) }
        task.cancel()
        do { _ = try await task.value; throw CheckError.failed("cancelled typing finished") } catch is CheckError { throw CheckError.failed("cancelled typing finished") } catch {}
        let cancelledTyped = await driver.events.filter { $0.hasPrefix("type ") }.count
        try require(cancelledTyped < ComputerControl.chunks(text).count, "a cancelled turn stops typing before the next event")
    }

    private static func blueyReadCheck() async throws {
        func parses(_ tool: String, _ arguments: Any?) -> ConversationToolCall? { try? ConversationTools.parse(tool, arguments: arguments, allowComputer: true) }
        try require(parses("read_screen_text", [:]) == .computer(.readText) && parses("read_screen_text", ["x": 1]) == nil
                    && parses("read_lines", ["first": 2, "last": 5]) == .computer(.readLines(first: 2, last: 5))
                    && parses("read_lines", ["first": 2]) == nil && parses("read_lines", ["first": 0, "last": 3]) == nil
                    && parses("read_lines", ["first": 1.5, "last": 3]) == nil && parses("read_lines", ["first": true, "last": 3]) == nil
                    && (try? ConversationTools.parse("read_lines", arguments: ["first": 1, "last": 2])) == nil,
                    "read_screen_text takes nothing; read_lines takes two whole line numbers, only on a computer thread")
        let shuffled = [ScreenTextLine(text: "둘째 줄 오른쪽", rect: CGRect(x: 300, y: 61, width: 100, height: 20)),
                        ScreenTextLine(text: "첫 줄", rect: CGRect(x: 40, y: 20, width: 200, height: 20)),
                        ScreenTextLine(text: "둘째 줄 왼쪽", rect: CGRect(x: 40, y: 60, width: 200, height: 20))]
        #if os(macOS)
        try require(SystemComputerDriver.readingOrder(shuffled).map(\.text) == ["첫 줄", "둘째 줄 왼쪽", "둘째 줄 오른쪽"],
                    "screen lines go top to bottom, and left to right within a row")
        let window = [ScreenTextLine(text: "대화 A", rect: CGRect(x: 20, y: 100, width: 180, height: 18)),
                      ScreenTextLine(text: "본문 첫 줄", rect: CGRect(x: 400, y: 102, width: 600, height: 18)),
                      ScreenTextLine(text: "대화 B", rect: CGRect(x: 20, y: 130, width: 180, height: 18)),
                      ScreenTextLine(text: "1. 들여쓴 항목", rect: CGRect(x: 430, y: 131, width: 500, height: 18)),
                      ScreenTextLine(text: "본문 셋째 줄", rect: CGRect(x: 400, y: 160, width: 600, height: 18))]
        try require(SystemComputerDriver.readingOrder(window.reversed()).map(\.text) == ["대화 A", "대화 B", "본문 첫 줄", "1. 들여쓴 항목", "본문 셋째 줄"],
                    "a sidebar is read as its own column, before the page beside it, and an indent stays in its column")
        #endif
        let driver = FakeComputerDriver()
        let control = ComputerControl(driver: driver, typingPause: .zero)
        let presenter = await FakePresenter()
        control.setPresenter(presenter)
        do { _ = try await control.perform(.readLines(first: 1, last: 1), prompt: "", confirm: nil); throw CheckError.failed("read_lines before read_screen_text") }
        catch is CheckError { throw CheckError.failed("read_lines before read_screen_text accepted") } catch {}
        await driver.set(trusted: true, screen: false)
        let refused = try await control.perform(.readText, prompt: "", confirm: nil)
        try require(!refused.success && refused.text.contains("화면 기록 권한"), "reading the screen needs Screen Recording, like looking")
        await driver.set(trusted: true, screen: true)
        let empty = try await control.perform(.readText, prompt: "", confirm: nil)
        try require(!empty.success, "a screen without text says so")
        let lines = [ScreenTextLine(text: "받은편지함", rect: CGRect(x: 10, y: 10, width: 80, height: 16)),
                     ScreenTextLine(text: "안녕하세요, Alex.", rect: CGRect(x: 200, y: 100, width: 300, height: 20)),
                     ScreenTextLine(text: "다음 주 회의는 화요일입니다.", rect: CGRect(x: 200, y: 130, width: 420, height: 20)),
                     ScreenTextLine(text: "광고", rect: CGRect(x: 900, y: 600, width: 40, height: 14))]
        await driver.set(lines: lines)
        let found = try await control.perform(.readText, prompt: "메일 읽어줘", confirm: nil)
        try require(found.success && found.image == nil && found.text.contains("L2: 안녕하세요, Alex.") && found.text.contains("L4: 광고"),
                    "read_screen_text returns numbered lines and no image")
        for (first, last) in [(0, 1), (3, 2), (2, 5)] {
            do { _ = try await control.perform(.readLines(first: first, last: last), prompt: "", confirm: nil); throw CheckError.failed("bad range \(first)-\(last)") }
            catch is CheckError { throw CheckError.failed("bad range \(first)-\(last) accepted") } catch {}
        }
        let read = try await control.perform(.readLines(first: 2, last: 3), prompt: "메일 읽어줘", confirm: nil)
        let focused = await presenter.focused
        try require(read.text.hasSuffix("안녕하세요, Alex.\n다음 주 회의는 화요일입니다.") && !read.text.contains("광고")
                    && focused.count == 1 && focused[0].1 == 2
                    && focused[0].0 == CGRect(x: 200, y: 100, width: 420, height: 50).insetBy(dx: -14, dy: -10),
                    "read_lines marks the union of the chosen lines (with a margin) and returns exactly their text")
    }

    private static func blueyDS4Check() throws {
        let names = ConversationTools.openAIChatDefinitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        try require(names == ConversationTools.names && names.count == 19 && Set(names).isDisjoint(with: ConversationTools.computerNames),
                    "DS4 tool definitions are the same 19 tools, without computer tools")
        let lunaPlain = ConversationTools().lunaDefinitions.compactMap { $0["name"] as? String }
        let lunaComputer = ConversationTools(computer: ComputerControl(driver: FakeComputerDriver())).lunaDefinitions.compactMap { $0["name"] as? String }
        try require(lunaPlain == ConversationTools.names && lunaComputer == ConversationTools.names + ConversationTools.computerNames + [ConversationTools.planName],
                    "ChatGPT gets the computer tools only when the host passes a ComputerControl")
        try require(ConversationPrompting.instructions(computer: false) == ConversationPrompting.instructions
                    && ConversationPrompting.instructions(computer: true).hasSuffix(ConversationPrompting.computerInstructions), "computer instructions are appended only with computer tools")
    }

    private static func blueyProtocolCheck(root: URL) async throws {
        let log = root.appendingPathComponent("bluey.log")
        let script = root.appendingPathComponent("fake-luna-bluey")
        let source = #"""
        #!/usr/bin/python3
        import json, sys
        LOG = "LOGPATH"
        def record(kind, value):
            with open(LOG, "a") as f: f.write(json.dumps({"kind": kind, "value": value}, ensure_ascii=False) + "\n")
        def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
        def read():
            line = sys.stdin.readline()
            if not line: sys.exit(0)
            return json.loads(line)
        def tool(request_id, name, arguments):
            out({"id": request_id, "method": "item/tool/call", "params": {"threadId": "fake-thread", "turnId": "fake-turn",
                 "callId": "call-%d" % request_id, "namespace": None, "tool": name, "arguments": arguments}})
            while True:
                reply = read()
                if reply.get("method") is None and reply.get("id") == request_id: break
                record("request", reply)
                if reply.get("method") == "turn/steer": out({"id": reply["id"], "result": {"turnId": "fake-turn"}})
            record("reply", reply)
            return reply
        while True:
            value = read()
            method = value.get("method")
            if method == "initialized": continue
            if method == "initialize": result = {}
            elif method == "config/read": result = {"config": {"mcp_servers": {}}}
            elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}]}]}
            elif method == "thread/start":
                record("thread", value["params"])
                result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": "fake-thread"}}
            elif method == "mcpServerStatus/list": result = {"data": []}
            elif method == "turn/start": result = {"turn": {"id": "fake-turn"}}
            else: raise RuntimeError(method)
            out({"id": value["id"], "result": result})
            if method == "turn/start": break
        tool(300, "look_at_screen", {})
        tool(301, "press_key", {"key": "return"})
        for n in range(302, 330): tool(n, "calculate", {"expression": "1 + %d" % n})
        tool(330, "calculate", {"expression": "1 + 1"})
        for method in ("item/started", "item/completed"):
            out({"method": method, "params": {"threadId": "fake-thread", "turnId": "fake-turn", "item": {"type": "agentMessage", "id": "a", "text": "봤어요."}}})
        out({"method": "turn/completed", "params": {"threadId": "fake-thread", "turn": {"id": "fake-turn", "status": "completed"}}})
        for _ in sys.stdin: pass
        """#.replacingOccurrences(of: "LOGPATH", with: log.path)
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let driver = FakeComputerDriver()
        let jpeg = try redSquareJPEG()
        await driver.set(jpeg: jpeg, mapping: .make(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 640, height: 400), backingScale: 1))
        let tools = ConversationTools(computer: ComputerControl(driver: driver)) { call in "stub \(call)" }
        let answer = try await CodexReply(executable: script, tools: tools).reply("화면 봐 줘", context: [])
        try require(answer == "봤어요.", "fake computer turn completes")
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let thread = lines.first { $0["kind"] as? String == "thread" }?["value"] as? [String: Any] ?? [:]
        let names = (thread["dynamicTools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        try require(names == ConversationTools.names + ConversationTools.computerNames + [ConversationTools.planName]
                    && (thread["baseInstructions"] as? String)?.hasSuffix(ConversationPrompting.computerInstructions) == true,
                    "a host with ComputerControl registers the computer tools and their instructions")
        var replies: [Int: [String: Any]] = [:]
        for line in lines where line["kind"] as? String == "reply" {
            if let reply = line["value"] as? [String: Any], let id = reply["id"] as? Int { replies[id] = reply }
        }
        let look = (replies[300]?["result"] as? [String: Any])?["contentItems"] as? [[String: Any]] ?? []
        let steers = lines.filter { $0["kind"] as? String == "request" }.compactMap { $0["value"] as? [String: Any] }
            .filter { $0["method"] as? String == "turn/steer" }
        let steer = steers.first?["params"] as? [String: Any] ?? [:]
        let attached = (steer["input"] as? [[String: Any]])?.last
        try require(look.count == 1 && look[0]["type"] as? String == "inputText" && steers.count == 1
                    && steer["threadId"] as? String == "fake-thread" && steer["expectedTurnId"] as? String == "fake-turn"
                    && attached?["type"] as? String == "localImage" && (attached?["path"] as? String)?.hasSuffix(".jpg") == true,
                    "look_at_screen steers the screenshot into the turn as a local image and replies with text only")
        if let path = attached?["path"] as? String {
            try require(!FileManager.default.fileExists(atPath: path), "the steered screenshot file is deleted when the turn ends")
        }
        let key = replies[301]?["result"] as? [String: Any]
        let keyEvents = await driver.events
        try require(key?["success"] as? Bool == false && !keyEvents.contains("key return"),
                    "a model-chosen Return without the user's commit word and without a confirmation screen is refused in the real turn")
        let success = (302...329).allSatisfy { (replies[$0]?["result"] as? [String: Any])?["success"] as? Bool == true }
        let over = ((replies[330]?["result"] as? [String: Any])?["contentItems"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        try require(success && over.contains("tool budget exceeded") && over.contains("30번"), "a turn that used a computer tool gets 30 calls; the 31st is refused")
    }

    static func redSquareJPEG(width: Int = 640, height: Int = 400) throws -> Data {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CheckError.failed("context") }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.9, green: 0.05, blue: 0.05, alpha: 1))
        context.fill(CGRect(x: width / 2 - 100, y: height / 2 - 100, width: 200, height: 200))
        guard let image = context.makeImage() else { throw CheckError.failed("image") }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw CheckError.failed("jpeg") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CheckError.failed("jpeg finalize") }
        return data as Data
    }

    static func blueyVisionLiveCheck(question: String = "내 화면 가운데 있는 네모는 무슨 색이야? 한 단어로 답해 줘.") async throws {
        setbuf(stdout, nil)
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        let driver = FakeComputerDriver()
        await driver.set(jpeg: try redSquareJPEG(), mapping: .make(displayID: 1, bounds: CGRect(x: 0, y: 0, width: 640, height: 400), backingScale: 1))
        let tools = ConversationTools(computer: ComputerControl(driver: driver))
        let started = Date()
        let answer = try await CodexReply(executable: executable, tools: tools)
            .reply(question, context: [])
        let seconds = Date().timeIntervalSince(started)
        let captures = await driver.events.filter { $0 == "capture" }.count
        print("BLUEY_VISION_LIVE seconds=\(String(format: "%.1f", seconds)) captures=\(captures) answer=\(answer)")
        try require(captures >= 1, "ChatGPT called look_at_screen")
        try require(answer.contains("빨") || answer.lowercased().contains("red"), "ChatGPT read the colour from the steered screenshot")
        print("DARVIS_BLUEY_VISION_LIVE_OK")
    }
}
