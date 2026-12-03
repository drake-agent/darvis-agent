import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func fastIntentCheck() async throws {
        try await fastIntentIntegrationCheck()
        try fastIntentMatcherCheck()
        try await fastIntentExecutorCheck()
        try await fastIntentHostCheck()
        print("DARVIS_FAST_INTENT_OK: matcher fixtures, agent-name routing, answer label, combined ChatGPT by OCR (switcher, Chat tab, sidebar new chat, mode proof + evidence, 8 s; never 파일 > 새 채팅), native/TextEdit/Claude Code choice, cold launch, missing item and unverified press hand-offs, media/volume/mute, stop, host record + marker + note + pending decision + log")
    }

    static func fastIntentMatcherCheck() throws {
        let positives: [(String, FastIntent)] = [
            ("ChatGPT 열고 새 대화 시작해", .newItem(.chatGPT, .chat)),
            ("채채피티 앱을 열어서 새 채팅 열어달라고", .newItem(.chatGPT, .chat)),
            ("gcpt 열고 새해 대화 시작해줘", .newItem(.chatGPT, .chat)),
            ("최체 PT 열고 새 대화 시작해줘.", .newItem(.chatGPT, .chat)),
            ("챗지피티 열고 새 대화 시작해", .newItem(.chatGPT, .chat)),
            ("open ChatGPT and start a new chat", .newItem(.chatGPT, .chat)),
            ("new chat in Claude", .newItem(.claude, .chat)),
            ("클로드 열고 새 대화 시작해", .newItem(.claude, .chat)),
            ("cloud 코드 앱에서 새 대화 열어줘", .newItem(.claudeCode, .chat)),
            ("크롬 새 탭 열어줘", .newItem(.chrome, .tab)),
            ("크롬 새 탭 만들어 줘", .newItem(.chrome, .tab)),
            ("사파리에서 새 창 띄워 줘", .newItem(.safari, .window)),
            ("메모 앱 열고 새 메모 만들어", .newItem(.notes, .note)),
            ("텍스트 편집기 열고 새 문서", .newItem(.textEdit, .document)),
            ("다음 곡", .media(.next, app: nil)),
            ("볼륨 좀 낮춰", .media(.volumeDown, app: nil)),
            ("소리 좀 키워줘", .media(.volumeUp, app: nil)),
            ("이전 곡으로", .media(.previous, app: nil)),
            ("음악 멈춰", .media(.pause, app: nil)),
            ("일시정지", .media(.pause, app: nil)),
            ("재생해줘", .media(.play, app: nil)),
            ("음소거", .media(.mute, app: nil)),
            ("음소거 해제해 줘", .media(.unmute, app: nil)),
            ("next track", .media(.next, app: nil)),
            ("volume up", .media(.volumeUp, app: nil)),
            ("스포티파이 틀어", .media(.play, app: .spotify)),
            ("크롬 새 탭 열어 줄래?", .newItem(.chrome, .tab)),
        ]
        for (text, expected) in positives {
            let decision = FastIntent.decide(text)
            try require(decision == .match(expected), "fast intent: \(text) → \(expected.logName) (got \(decision))")
        }
        let negatives: [(String, String)] = [
            ("채팅 열어줘", "no-recipe"),
            ("ChatGPT 열지 마", "negation"),
            ("ChatGPT에서 새 대화 어떻게 열어?", "question"),
            ("ChatGPT 새 대화 열고 안녕이라고 써", "extra-words"),
            ("그러면서 ESPN 열고 일본 선수 가르켜", "no-recipe"),
            ("화면에 뭐 있어?", "question"),
            ("클로드한테 새 대화 열어 달라고 해", "hand-off"),
            ("내 MacBook에서 cloud 코드 열어 봐", "no-recipe"),
            ("새 대화 열어줘", "no-app"),
            ("새 메모 만들어", "no-app"),
            ("크롬이랑 사파리 새 창 열어", "ambiguous-app"),
            ("메모 앱에서 새 탭 열어", "surface-mismatch"),
            ("크롬 새 탭 두 개 열어", "extra-words"),
            ("클로드 새 대화 열어", "agent-name"),
            ("ChatGPT 말고 클로드 새 대화 열어", "negation"),
            ("새해 문서 만들어", "no-recipe"),
            ("멈춰", "no-recipe"),
            ("틀어줘", "no-recipe"),
            ("텍스트 편집기에서 새 문서 만들어", "existing-path"),
            ("크롬 열어줘", "existing-path"),
            ("12 더하기 3", "existing-path"),
            ("open ChatGPT and say hi in a new chat", "extra-words"),
            ("ChatGPT 새 대화 열어야 해?", "question"),
            ("크롬 새 탭 열어?", "question"),
            ("메시지 앱 열고 새해 메시지 만들어", "no-recipe"),
            ("클로드 코드 열고 새 창 만들어", "existing-path"),
        ]
        for (text, reason) in negatives {
            let decision = FastIntent.decide(text)
            try require(decision == .abstain(reason), "fast intent abstains: \(text) → \(reason) (got \(decision))")
        }
        try require(FastIntent.decide("ChatGPT 열고 새 대화 시작해", context: .init(pointed: true)) == .abstain("pictures")
                    && FastIntent.decide("다음 곡", context: .init(decisionPending: true)) == .abstain("pending-decision"),
                    "pictures and a waiting confirmation always abstain")
        print("PASS: \(positives.count) real/spec requests match, \(negatives.count + 2) abstain with their reason")

        try require((try AgentCommand.parse("클로드 열고 새 대화 시작해")) == nil && (try AgentCommand.parse("new chat in Claude")) == nil,
                    "an app recipe naming Claude is not a Claude Code hand-off")
        try require((try AgentCommand.parse("클로드한테 새 대화 열어 달라고 해"))?.kind == .claude
                    && (try AgentCommand.parse("클로드 새 대화 열어서 로그인 고쳐줘"))?.kind == .claude
                    && (try AgentCommand.parse("클로드 새 대화 열어"))?.kind == .claude
                    && (try AgentCommand.parse("Codex: 새 대화 열어서 테스트 돌려"))?.kind == .codex,
                    "explicit Claude/Codex requests keep going to the agents")

        let handled = AnswerSource(model: "darvis", requested: nil, handled: true)
        let old = try JSONDecoder().decode(AnswerSource.self, from: Data(#"{"model":"darvis"}"#.utf8))
        try require(handled.label == "Darvis가 바로 처리" && old.label == "Darvis가 바로 답함" && old.handled == nil && !handled.isStandIn
                    && (try JSONDecoder().decode(AnswerSource.self, from: JSONEncoder().encode(handled))) == handled,
                    "fast intents show 'Darvis가 바로 처리'; older records decode unchanged")
        print("PASS: Claude app recipes stay with Darvis, hand-offs unchanged; answer label and old-record decoding")
    }

    static func fastIntentExecutorCheck() async throws {
        let driver = FakeFastDriver()
        let stop = StopFlag()
        let executor = FastIntentExecutor(driver: driver, stopWatch: { [stop] in { stop.value } }, verifyWindow: 0.4, poll: .milliseconds(20))

        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .codex
        var outcome = await executor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.pressed.isEmpty && driver.clicked == ["Codex v", "◎ ChatGPT", "C 새 채팅"]
                    && driver.screen == .blankChat,
                    "combined ChatGPT in Codex mode: switcher → ChatGPT → 새 채팅, ends in ChatGPT mode (\(outcome), \(driver.pressed), \(driver.clicked))")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chat
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.pressed.isEmpty && driver.clicked == ["C 새 채팅"],
                    "combined ChatGPT already in ChatGPT mode: only 새 채팅 (\(driver.clicked))")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chatWithoutSidebar
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        guard case .failed(let noSidebar) = outcome, noSidebar.contains("사이드바의 '새 채팅'을(를) 읽지 못해"), driver.pressed.isEmpty, driver.clicked.isEmpty else {
            throw CheckError.failed("no sidebar 새 채팅 must hand off without the menu: \(outcome), \(driver.pressed)")
        }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chatWork
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.clicked == ["Chat", "C 새 채팅"] && driver.pressed.isEmpty,
                    "Work tab: Chat tab, then 새 채팅 (\(outcome), \(driver.clicked))")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chatWork
        driver.workChatTarget = .blankChat
        _ = FastIntentTrace.shared.take()
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.clicked == ["Chat"]
                    && FastIntentTrace.shared.take().contains { $0.step == "evidence" && $0.detail == "chat-tab-empty-new-chat" },
                    "Work tab whose Chat tab is an empty chat: done after the tab click (\(driver.clicked))")
        for (screen, expected, clicks) in [(FakeFastDriver.Screen.blank, "모드 표시를 읽지 못해 아무것도 누르지 않았어요", [String]()),
                                           (.codexNoSwitcher, "모드 표시를 읽지 못해 아무것도 누르지 않았어요", []),
                                           (.uncapturable, "ChatGPT 창을 캡처하지 못해 아무것도 누르지 않았어요", []),
                                           (.codexPopupWithoutChatGPT, "'ChatGPT' 항목을 읽지 못했어요", ["Codex v"])] {
            driver.reset()
            driver.menu = FakeFastDriver.combinedMenu
            driver.screen = screen
            outcome = await executor.run(.newItem(.chatGPT, .chat))
            guard case .failed(let note) = outcome else { throw CheckError.failed("combined ChatGPT must hand off for \(screen): \(outcome)") }
            try require(note.contains(expected) && note.contains("⌘N과 파일 > 새 채팅은 ChatGPT 모드에서도 Codex/Work 스레드를 열어요") && driver.pressed.isEmpty && driver.clicked == clicks,
                        "\(screen): hand-off, no menu press, note warns about ⌘N (\(note), clicks \(driver.clicked))")
        }
        let mbExecutor = FastIntentExecutor(driver: driver, stopWatch: { [stop] in { stop.value } }, verifyWindow: 0.4, poll: .milliseconds(20), chatGPTBudget: 5)
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .mbWorkThread
        _ = FastIntentTrace.shared.take()
        outcome = await mbExecutor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.clicked == ["C 새 채팅", "Chat"] && driver.pressed.isEmpty && driver.screen == .mbChatStart
                    && FastIntentTrace.shared.take().contains { $0.step == "evidence" && $0.detail == "chat-tab-empty-new-chat" },
                    "MacBook Work thread: 새 채팅, then Chat, ends on the blank Chat start screen (\(outcome), \(driver.clicked))")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .mbWorkStart
        outcome = await mbExecutor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.clicked == ["Chat"] && driver.pressed.isEmpty,
                    "MacBook Work start: Chat only, then done (\(outcome), \(driver.clicked))")
        try require(ChatGPTScreen.newChatControl(FakeFastDriver.text(.mbWorkStart)) != nil
                    && ChatGPTScreen.newChatControl(FakeFastDriver.text(.mbWorkThread)) != nil,
                    "'C 새채팅' (no space) and 'C 새 채팅' are the sidebar's new chat")
        try require(!ChatGPTScreen.isBlankChat(FakeFastDriver.text(.mbChatStartNoGreeting)) && ChatGPTScreen.isBlankChat(FakeFastDriver.text(.mbChatStart)),
                    "toggle + composer alone is not blank-chat proof; with the greeting it is")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .mbWorkStart
        driver.mbChatTarget = .mbChatStartNoGreeting
        outcome = await mbExecutor.run(.newItem(.chatGPT, .chat))
        guard case .failed(let noGreeting) = outcome, noGreeting.contains("빈 새 대화 화면"), driver.clicked.first == "Chat", driver.pressed.isEmpty else {
            throw CheckError.failed("a start screen without the greeting must not count as done: \(outcome), \(driver.clicked)")
        }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .mbRendering
        var renderReads = 0
        driver.onRead = { if $0 == "text" { renderReads += 1; if renderReads == 3, driver.screen == .mbRendering { driver.screen = .mbWorkThread } } }
        outcome = await mbExecutor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.clicked == ["C 새 채팅", "Chat"],
                    "a missing element right after the switch is re-read, not handed off (\(outcome), \(driver.clicked))")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .mbWorkThread
        driver.onRead = { if $0 == "dialog", driver.screen == .mbWorkStart { driver.dialog = "sheet: ChatGPT을(를) 종료할까요?" } }
        outcome = await mbExecutor.run(.newItem(.chatGPT, .chat))
        guard case .failed(let midDialog) = outcome, midDialog.contains("확인 창이 떠 있어서"), driver.clicked == ["C 새 채팅"] else {
            throw CheckError.failed("a dialog mid-sequence must stop further clicks: \(outcome), \(driver.clicked)")
        }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .mbWorkThread
        driver.onRead = { if $0 == "text", driver.screen == .mbWorkStart { stop.value = true } }
        outcome = await mbExecutor.run(.newItem(.chatGPT, .chat))
        stop.value = false
        try require(outcome == .stopped && driver.clicked == ["C 새 채팅"], "⌃⌥S mid-sequence stops before the Chat click (\(outcome), \(driver.clicked))")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .mbWorkStart
        driver.keepBackground = true
        outcome = await mbExecutor.run(.newItem(.chatGPT, .chat))
        guard case .failed = outcome else { throw CheckError.failed("a blank chat in a background ChatGPT must not count: \(outcome)") }
        for (screen, dialog) in [(FakeFastDriver.Screen.quitSheet, nil as String?), (.chat, "sheet: ")] {
            driver.reset()
            driver.menu = FakeFastDriver.combinedMenu
            driver.screen = screen
            driver.dialog = dialog
            outcome = await executor.run(.newItem(.chatGPT, .chat))
            guard case .failed(let note) = outcome, note.contains("확인 창이 떠 있어서"), note.contains("아무것도 누르지 않았어요"), driver.clicked.isEmpty, driver.pressed.isEmpty else {
                throw CheckError.failed("a dialog over ChatGPT must hand off without clicks: \(outcome), \(driver.clicked)")
            }
        }
        driver.reset()
        driver.menu = [.init(id: 1, path: ["파일", "새 탭"])]
        driver.dialog = "sheet: 저장"
        outcome = await executor.run(.newItem(.chrome, .tab))
        guard case .failed(let saveSheet) = outcome, saveSheet.contains("Chrome에 확인 창이 떠 있어서"), driver.pressed.isEmpty else {
            throw CheckError.failed("a sheet in any app blocks the menu press: \(outcome)")
        }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chat
        driver.swallowClicks = true
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        guard case .failed = outcome else { throw CheckError.failed("a swallowed 새 채팅 click on an old chat must not count: \(outcome)") }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .blankChat
        driver.swallowClicks = true
        _ = FastIntentTrace.shared.take()
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && driver.clicked.isEmpty && driver.pressed.isEmpty
                    && FastIntentTrace.shared.take().contains { $0.step == "evidence" && $0.detail == "already-empty-new-chat" },
                    "already an empty regular chat: done at once, nothing pressed, evidence already-empty-new-chat")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chat
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        try require(outcome == .done("ChatGPT 새 대화 열었어요.") && FastIntentTrace.shared.take().contains { $0.step == "evidence" && $0.detail == "blank-new-chat" },
                    "a real new chat: empty composer and greeting prove the target")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chat
        driver.newChatOpensCodex = true
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        guard case .failed(let flipped) = outcome, flipped.contains("Codex 스레드가 열렸을 수 있어요") else {
            throw CheckError.failed("a new chat that lands in Codex mode must fail: \(outcome)")
        }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .codex
        driver.readDelay = .milliseconds(2_700)
        outcome = await executor.run(.newItem(.chatGPT, .chat))
        guard case .failed(let slow) = outcome, slow.contains("8초 안에 끝나지 않았어요") || slow.contains("ChatGPT 모드로 읽히지 않아요") else {
            throw CheckError.failed("budget overrun must hand off: \(outcome)")
        }
        try studioOCRCheck()
        try require(ChatGPTScreen.read(FakeFastDriver.text(.codex)).markers.contains("model: GPT-O Astia Hgh 우에")
                    && ChatGPTScreen.read(FakeFastDriver.text(.chat)).mode == .chatGPT && ChatGPTScreen.read(FakeFastDriver.text(.blank)).mode == .unknown,
                    "OCR mode reading: Codex markers, ChatGPT label, unknown")
        print("PASS: combined ChatGPT/Codex app by OCR — mode and Chat tab switches, no unsafe File > New Chat fallback, hand-offs, blank proof, 8 s budget")

        driver.reset()
        driver.chatGPTBundle = "com.openai.chat"
        driver.menu = [.init(id: 0, path: ["Codex", "New Chat"], menuIndex: 3), .init(id: 1, path: ["File", "New Chat"], menuIndex: 2)]
        outcome = await executor.run(.newItem(.chatGPT, .chat), english: true)
        try require(outcome == .done("Opened a new chat in ChatGPT.") && driver.pressed == ["File > New Chat"], "native ChatGPT: File > New Chat, English line")
        driver.reset()
        driver.menu = [.init(id: 0, path: ["TextEdit", "New"], menuIndex: 1), .init(id: 1, path: ["Format", "Font", "New"], menuIndex: 5),
                       .init(id: 2, path: ["File", "New"], menuIndex: 2)]
        outcome = await executor.run(.newItem(.textEdit, .document))
        try require(outcome == .done("텍스트 편집기 새 문서 열었어요.") && driver.pressed == ["File > New"], "TextEdit: File > New by the menu's title")
        driver.reset()
        driver.menu = [.init(id: 0, path: ["파일", "새 채팅"]), .init(id: 1, path: ["파일", "새 Code 세션"])]
        outcome = await executor.run(.newItem(.claudeCode, .chat))
        try require(outcome == .done("Claude Code 새 대화 열었어요.") && driver.pressed == ["파일 > 새 Code 세션"], "Claude Code: the Code session item")

        driver.reset()
        driver.menu = [.init(id: 1, path: ["파일", "새 탭"])]
        driver.pressChanges = false
        outcome = await executor.run(.newItem(.chrome, .tab))
        try require(outcome == .failed("Chrome에서 '새 탭' 메뉴를 눌렀지만 새 탭이 열린 것을 확인하지 못했어요.") && driver.pressed == ["파일 > 새 탭"],
                    "an unverified press is a failure with a note (\(outcome))")
        driver.reset()
        driver.menu = [.init(id: 1, path: ["파일", "새 창"])]
        driver.coldLaunch(windowAfterPolls: 4)
        driver.pressChanges = false
        outcome = await executor.run(.newItem(.safari, .window))
        try require(outcome == .failed("Safari에서 '새 창' 메뉴를 눌렀지만 새 창이 열린 것을 확인하지 못했어요."),
                    "a cold launch's first window does not count as the new one (\(outcome))")
        driver.reset()
        driver.menu = [.init(id: 1, path: ["파일", "새 창"])]
        driver.coldLaunch(windowAfterPolls: 4)
        try require(await executor.run(.newItem(.safari, .window)) == .done("Safari 새 창 열었어요."), "a cold launch still works once its window settled")
        driver.reset()
        driver.menu = [.init(id: 1, path: ["파일", "닫기"])]
        try require(await executor.run(.newItem(.chrome, .tab)) == .failed("Chrome은 열었지만 '새 탭'·'New Tab' 메뉴 항목을 찾지 못했어요."), "missing item note names the titles")
        driver.reset()
        try require(await executor.run(.newItem(.chrome, .tab)) == .failed("Chrome은 열었지만 메뉴 막대를 읽지 못해 아무것도 누르지 않았어요."), "empty menu bar note")
        driver.reset()
        driver.trusted = false
        try require(await executor.run(.newItem(.chrome, .tab)) == .failed("손쉬운 사용 권한이 없어 Chrome 메뉴를 누르지 못했어요.") && driver.opened.isEmpty,
                    "no Accessibility: nothing opened")
        driver.reset()
        driver.installed = []
        try require(await executor.run(.newItem(.notes, .note)) == .failed("메모 앱이 이 Mac에 없어요."), "missing app: note says so")
        driver.reset()
        driver.menu = [.init(id: 1, path: ["파일", "새 탭"])]
        driver.onOpen = { stop.value = true }
        try require(await executor.run(.newItem(.chrome, .tab)) == .stopped && driver.pressed.isEmpty, "⌃⌥S stops a fast intent before its menu press")
        stop.value = false
        print("PASS: native ChatGPT, TextEdit File > New, Claude Code, unverified press, cold launch, missing-item notes, permission, missing app, stop")

        driver.reset()
        let idleNext = await executor.run(.media(.next, app: nil)), idlePause = await executor.run(.media(.pause, app: nil))
        try require(idleNext == .failed("음악·Spotify 같은 재생 앱이 실행 중이 아니어서 미디어 키를 누르지 않았어요. 누르면 음악 앱이 켜져요.")
                    && idlePause == idleNext && driver.keys.isEmpty,
                    "no player running: next/pause press nothing (the key would start Music)")
        driver.players = ["com.spotify.client"]
        let next = await executor.run(.media(.next, app: nil)), pause = await executor.run(.media(.pause, app: nil))
        try require(next == .done("다음 곡으로 넘겼어요.") && pause == .done("일시정지 키를 눌렀어요.") && driver.keys == [.next, .pause],
                    "with Spotify running: next and pause keys")
        try require(await executor.run(.media(.volumeDown, app: nil)) == .done("볼륨을 40%로 낮췄어요.") && abs((driver.level ?? 0) - 0.4) < 0.001, "volume −10%")
        driver.muted = true
        try require(await executor.run(.media(.volumeUp, app: nil)) == .done("볼륨을 50%로 올렸어요.") && !driver.muted, "volume +10% also unmutes")
        driver.quantized = true
        try require(await executor.run(.media(.volumeDown, app: nil)) == .done("볼륨을 38%로 낮췄어요."), "1/16-step output: one step down, no failure")
        driver.quantized = false
        try require(await executor.run(.media(.mute, app: nil)) == .done("음소거했어요.") && driver.muted, "mute")
        try require(await executor.run(.media(.unmute, app: nil), english: true) == .done("Unmuted.") && !driver.muted, "unmute")
        driver.level = nil
        try require(await executor.run(.media(.volumeUp, app: nil)) == .failed("출력 볼륨을 읽지 못했어요."), "unreadable volume is a failure")
        driver.reset()
        try require(await executor.run(.media(.play, app: .spotify)) == .done("Spotify를 열고 재생 키를 눌렀어요.")
                    && driver.opened == [.spotify] && driver.keys == [.play], "스포티파이 틀어: open Spotify, then play")
        print("PASS: media keys only with a player running, volume ±10% (direction check on stepped outputs), mute/unmute, Spotify open + play")
    }

    static func studioOCRCheck() throws {
        func line(_ text: String, _ x: Double, _ y: Double, _ width: Double, _ height: Double = 14) -> ScreenTextLine {
            ScreenTextLine(text: text, rect: CGRect(x: x, y: y, width: width, height: height))
        }
        let window = CGRect(x: 151, y: 30, width: 1567, height: 946)
        let codex = FastWindowText(frame: window, lines: [
            line("Codex v", 214, 93, 77, 16), line("7 Q", 426, 91, 45), line("C 새 채팅", 217, 134, 66, 13), line("• Your dot", 221, 166, 79),
            line("프로젝트", 219, 207, 48), line("@ outreach", 219, 241, 84), line("outreach에서 무엇을 만들어볼까요?", 902, 454, 405, 29),
            line("H outreach", 761, 830, 77), line("그 이 컴퓨터", 863, 830, 70), line("무엇이든 요청하세요", 747, 873, 113),
            line("GPT-O Astia Hgh 우에", 1260, 918, 202, 29)])
        let chat = FastWindowText(frame: window, lines: [
            line("ChatGPT ~", 217, 91, 97, 16), line("새 채팅", 219, 134, 63), line("• Your dot", 219, 163, 81), line("프로젝트", 219, 348, 47),
            line("@ outreach", 219, 382, 84), line("Chat", 1036, 95, 31, 11), line("Work", 1137, 95, 36, 11),
            line("준비되면 시작하세요.", 986, 418, 236, 31), line("+ ChatGpT에게 물어보세요", 800, 486, 173, 13), line("Mecium - eom", 1260, 480, 157, 31)])
        let before = ChatGPTScreen.read(codex), after = ChatGPTScreen.read(chat)
        try require(before.mode == .codex && !before.proven && before.switcher == CGRect(x: 214, y: 93, width: 77, height: 16)
                    && before.markers.contains("environment: 그 이 컴퓨터") && before.markers.contains("model: GPT-O Astia Hgh 우에"),
                    "Studio Codex window: Codex switcher, '이 컴퓨터' and 'Astia' (\(before.markers))")
        try require(after.mode == .chatGPT && after.proven && after.markers.contains("toggle: Chat | Work")
                    && after.markers.contains("composer: + ChatGpT에게 물어보세요"),
                    "Studio ChatGPT window: proven by label, Chat|Work toggle and composer, sidebar projects ignored (\(after.markers))")
        try require(ChatGPTScreen.newChatControl(codex) == CGRect(x: 217, y: 134, width: 66, height: 13), "'C 새 채팅' (icon glued) is the sidebar's new chat")
        let mbWindow = CGRect(x: 562, y: 48, width: 1558, height: 1314)
        let work = ChatGPTScreen.read(FastWindowText(frame: mbWindow, lines: [
            line("ChatGPT ~", 641, 111, 97, 16), line("C 새 채팅", 629, 151, 65, 13), line("Chat", 1400, 112, 31, 11), line("Work", 1500, 112, 36, 11),
            line("+ GPT-6 Astra Utra -우o", 1300, 1250, 200, 20)]))
        let body = ChatGPTScreen.read(FastWindowText(frame: mbWindow, lines: [
            line("ChatGPT ~", 641, 111, 97, 16), line("Chat", 1400, 112, 31, 11), line("Work", 1500, 112, 36, 11),
            line("+ ChatGPT에게 물어보세요", 1200, 600, 180, 13), line("Astra가 기존 권한 수정에 함께 반영하고 있습니다.", 1000, 300, 400)]))
        try require(work.mode == .chatGPT && work.workTab && !work.proven && work.chatToggle == CGRect(x: 1400, y: 112, width: 31, height: 11)
                    && body.proven && !body.workTab,
                    "MacBook Work tab read as ChatGPT mode + Work (not proven); Astra in chat text is ignored (\(work.markers), \(body.markers))")
        let labelOnly = ChatGPTScreen.read(FastWindowText(frame: window, lines: [line("ChatGPT ~", 217, 91, 97, 16)]))
        try require(labelOnly.mode == .chatGPT && !labelOnly.proven, "a ChatGPT label alone is the mode, not the proof")
    }

    static func fastIntentHostCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-fast-intent-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = FakeFastDriver()
        let gate = FastGate()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .codex
        driver.openGate = { await gate.wait() }
        let executor = FastIntentExecutor(driver: driver, verifyWindow: 0.4, poll: .milliseconds(20))
        let log = ProcessLog(directory: root, name: "fast-intents")
        let runner = FastIntentRunner(execute: { intent, english in await executor.run(intent, english: english) }, log: { log.append($0) })
        let seen = FastPromptProbe()
        let conversation = LocalConversation(responder: { prompt, _, _, _ in
            await seen.add(prompt)
            ConversationAnswer.requested("claude")
            ConversationAnswer.answered("claude")
            return "모델이 이어서 했어요."
        }, fastIntents: runner)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root)

        let started = Date()
        let record = try await host.submit(.init(kind: .conversation, prompt: "챗지피티 열고 새 대화 시작해", target: "Darvis"))
        var marked: String?
        for _ in 0..<300 {
            marked = try await host.listTasks().first { $0.id == record.id }?.activity
            if marked != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await gate.open()
        let done = try await conversationResult(store, host: host, id: record.id)
        let elapsed = Date().timeIntervalSince(started)
        try require(marked == ToolActivity.directAnswer, "a fast intent is marked as Darvis's own answer, so no acknowledgement plays")
        try require(done.status == .completed && done.result == "ChatGPT 새 대화 열었어요." && done.answeredBy == AnswerSource(model: "darvis", requested: nil, handled: true)
                    && done.answeredBy?.label == "Darvis가 바로 처리" && done.messages.map(\.text) == ["챗지피티 열고 새 대화 시작해", "ChatGPT 새 대화 열었어요."],
                    "the record shows the request, the one line and 'Darvis가 바로 처리' (\(done.result ?? done.error ?? ""))")
        try require(await seen.prompts.isEmpty && elapsed < 3 && driver.pressed.isEmpty, "no model was asked and no Codex menu item pressed (\(String(format: "%.2f", elapsed)) s scripted)")

        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        let failed = try await host.submit(.init(kind: .conversation, prompt: "ChatGPT 열고 새 채팅 열어줘", target: "Darvis"))
        let handedOff = try await conversationResult(store, host: host, id: failed.id, attempts: 900)
        let note = await seen.prompts.last ?? ""
        try require(handedOff.result == "모델이 이어서 했어요." && handedOff.answeredBy?.model == "claude"
                    && note.hasPrefix("ChatGPT 열고 새 채팅 열어줘\n\n[Darvis가 모델 없이 먼저 해 본 것: ChatGPT 창 왼쪽 위에서 Codex/ChatGPT 모드 표시를 읽지 못해 아무것도 누르지 않았어요 (unknown).")
                    && note.contains("⌘N") && handedOff.messages.first?.text == "ChatGPT 열고 새 채팅 열어줘",
                    "a failed recipe hands the request to the model with the note; the stored request stays the user's words (\(note))")

        let negative = try await host.submit(.init(kind: .conversation, prompt: "ChatGPT 열지 마", target: "Darvis"))
        _ = try await conversationResult(store, host: host, id: negative.id)
        try require(await seen.prompts.last == "ChatGPT 열지 마", "an abstained request reaches the model unchanged")

        let waiting = try await store.submit(.init(kind: .codex, prompt: "테스트 돌려", target: "Codex", projectPath: root.path))
        _ = try await store.update(waiting.id, generation: waiting.generation, status: .awaitingApproval, progress: "실행 확인 필요")
        driver.reset()
        driver.players = ["com.apple.Music"]
        let behind = try await host.submit(.init(kind: .conversation, prompt: "다음 곡", target: "Darvis"))
        _ = try await conversationResult(store, host: host, id: behind.id)
        try require(await seen.prompts.last == "다음 곡" && driver.keys.isEmpty, "with an approval waiting, '다음 곡' goes to the model and no key is pressed")

        let lines = try String(contentsOf: root.appendingPathComponent("logs/fast-intents.log"), encoding: .utf8).split(separator: "\n").map(String.init)
        let decisions = lines.map { $0.split(separator: "] ", maxSplits: 1).last.map(String.init) ?? "" }
        try require(decisions.count == 4 && decisions[0].hasPrefix("done app.new:ChatGPT:chat ") && decisions[1].hasPrefix("hand-off app.new:ChatGPT:chat ")
                    && decisions[2].hasPrefix("abstain negation ") && decisions[3].hasPrefix("abstain pending-decision ")
                    && decisions.allSatisfy { $0.contains("ms") } && decisions[1].contains("ms: ChatGPT 창 왼쪽 위에서") && !lines.joined().contains("챗지피티") && !lines.joined().contains("열지"),
                    "decision log: intent or abstain reason with elapsed ms, no request text (\(decisions))")
        print("PASS: host turn — marker, record, answeredBy, \(String(format: "%.0f", elapsed * 1000)) ms scripted, hand-off note with ⌘N warning, abstain, pending decision, decision log")
    }
}

final class FakeFastDriver: FastIntentDriver, @unchecked Sendable {
    static let combinedMenu: [FastMenuItem] = [.init(id: 0, path: ["ChatGPT", "설정…"], menuIndex: 1), .init(id: 1, path: ["파일", "새 채팅"], menuIndex: 2),
                                               .init(id: 2, path: ["파일", "새 독립형 채팅"], menuIndex: 2), .init(id: 3, path: ["파일", "새 창"], menuIndex: 2)]
    enum Screen: String { case codex, codexPopup, codexPopupWithoutChatGPT, codexNoSwitcher, chat, blankChat, chatWork, chatWithoutSidebar,
                               mbRendering, mbWorkThread, mbWorkStart, mbChatStart, mbChatStartNoGreeting, quitSheet, blank, uncapturable }
    static let window = CGRect(x: 100, y: 100, width: 1200, height: 800)
    static func line(_ text: String, _ x: Double, _ y: Double, _ width: Double = 80) -> ScreenTextLine {
        ScreenTextLine(text: text, rect: CGRect(x: x, y: y, width: width, height: 18))
    }
    static let mbWindow = CGRect(x: 562, y: 48, width: 1558, height: 1314)
    static func mbSidebar(_ newChat: String) -> [ScreenTextLine] {
        [line("ChatGPT ~", 629, 111, 97), line("C Q", 865, 109, 47), line(newChat, 629, 151, 65), line("• Your dot", 629, 183, 81)]
    }
    static func text(_ screen: Screen) -> FastWindowText {
        let sidebar = [line("C 새 채팅", 117, 134), line("• Your dot", 121, 166), line("@ outreach", 119, 241), line("Codex 정리", 119, 300)]
        let codexBody = sidebar + [line("H outreach", 661, 830), line("그 이 컴퓨터", 763, 830), line("GPT-O Astia Hgh 우에", 1160, 918, 200)]
        let chatTop = [line("Chat", 936, 95, 31), line("Work", 1037, 95, 36)]
        let chatComposer = [line("+ ChatGpT에게 물어보세요", 700, 486, 173), line("Mecium - eom", 1160, 480, 157)]
        let lines: [ScreenTextLine]
        switch screen {
        case .codex: lines = [line("Codex v", 114, 113, 77)] + codexBody
        case .codexPopup: lines = [line("Codex v", 114, 113, 77), line("◎ ChatGPT", 120, 140, 80), line("◇ Codex ✓", 120, 165, 70)] + codexBody
        case .codexPopupWithoutChatGPT: lines = [line("Codex v", 114, 113, 77), line("◇ Codex ✓", 120, 165, 70)] + codexBody
        case .codexNoSwitcher: lines = codexBody
        case .chat: lines = [line("ChatGPT ~", 117, 111, 97)] + sidebar + chatTop + [line("지난 대화 답변", 700, 300, 200)] + chatComposer
        case .blankChat: lines = [line("ChatGPT ~", 117, 111, 97), line("준비되면 시작하세요.", 750, 418, 240)] + sidebar + chatTop + chatComposer
        case .chatWork: lines = [line("ChatGPT ~", 117, 111, 97)] + sidebar + chatTop + [line("Astra가 기존 권한 수정에 함께 반영하고 있습니다.", 700, 300, 400),
                                                                                   line("+ GPT-6 Astra Utra -우o", 900, 840, 200)]
        case .chatWithoutSidebar: lines = [line("ChatGPT ~", 117, 111, 97), line("Old answer text", 700, 300, 200)] + chatTop + chatComposer
        case .quitSheet: lines = [line("ChatGPT ~", 117, 111, 97)] + sidebar + chatTop + chatComposer
            + [line("ChatGPT을(를) 종료할까요?", 697, 314, 250), line("취소", 760, 360, 40), line("종료", 900, 360, 40)]
        case .mbRendering: lines = [line("ChatGPT ~", 629, 111, 97)]
        case .mbWorkThread: lines = mbSidebar("C 새 채팅") + [line("ChatGPT로 Work 시작", 960, 1260, 135), line("+ ② 나대신 승인 오", 960, 1309, 153),
                                                             line("+ GPT-6 Astra Ultra ~", 1331, 1309, 144), line("Diagnosing WebSocket reconnection issues", 946, 1144, 287)]
        case .mbWorkStart: lines = mbSidebar("C 새채팅") + [line("Chat", 1456, 113, 33), line("Work", 1560, 113, 33), line("+ GPT-6 Astra Ultra ~", 1331, 900, 144)]
        case .mbChatStartNoGreeting: lines = mbSidebar("C 새채팅") + [line("Chat", 1456, 113, 33), line("Work", 1560, 113, 33), line("+ ChatGPT에게 물어보세요", 1200, 640, 180)]
        case .mbChatStart: lines = mbSidebar("C 새채팅") + [line("Chat", 1456, 113, 33), line("Work", 1560, 113, 33), line("오늘은 무엇을 해볼까요?", 1400, 560, 220),
                                                           line("+ ChatGPT에게 물어보세요", 1200, 640, 180)]
        case .blank, .uncapturable: lines = [line("무엇이든 물어보세요", 500, 760, 160)]
        }
        return FastWindowText(frame: [.mbRendering, .mbWorkThread, .mbWorkStart, .mbChatStart, .mbChatStartNoGreeting].contains(screen) ? mbWindow : window, lines: lines)
    }

    var screen: Screen = .blank
    var newChatOpensCodex = false
    var readDelay: Duration = .zero
    var workChatTarget: Screen = .chat
    var mbChatTarget: Screen = .mbChatStart
    var keepBackground = false
    var swallowClicks = false
    var dialog: String?
    var streaming = false
    private var textReads = 0
    var clicked: [String] = []

    var trusted = true
    var installed = Set(FastIntentApp.allCases)
    var chatGPTBundle = "com.openai.codex"
    var menu: [FastMenuItem] = []
    var pressChanges = true
    var pressed: [String] = []
    var opened: [FastIntentApp] = []
    var keys: [MediaCommand] = []
    var players: [String] = []
    var level: Double? = 0.5
    var quantized = false
    var muted = false
    var onOpen: (() -> Void)?
    var openGate: (@Sendable () async -> Void)?
    var onRead: ((String) -> Void)?
    private var wasRunning = true
    private var windowsAfterPolls = 0
    private var polls = 0
    private var state = FastWindowState(frontmost: false, windows: [1], focusedTitle: "앱", content: 1)

    func reset() {
        workChatTarget = .chat; mbChatTarget = .mbChatStart; keepBackground = false
        trusted = true; installed = Set(FastIntentApp.allCases); chatGPTBundle = "com.openai.codex"; menu = []; screen = .blank
        newChatOpensCodex = false; readDelay = .zero; clicked = []; swallowClicks = false; dialog = nil; streaming = false; textReads = 0; pressChanges = true; pressed = []; opened = []; keys = []; players = []
        level = 0.5; quantized = false; muted = false; onOpen = nil; openGate = nil; onRead = nil; wasRunning = true; windowsAfterPolls = 0; polls = 0
        state = FastWindowState(frontmost: false, windows: [1], focusedTitle: "앱", content: 1)
    }
    func coldLaunch(windowAfterPolls: Int) { wasRunning = false; windowsAfterPolls = windowAfterPolls; state.windows = [] }

    func accessibilityTrusted() -> Bool { trusted }
    func open(_ app: FastIntentApp) async throws -> FastOpenedApp {
        opened.append(app)
        if let openGate { await openGate() }
        guard installed.contains(app) else { throw FastIntentFailure("\(app.title) 앱이 이 Mac에 없어요.") }
        onOpen?()
        state.frontmost = !keepBackground
        return FastOpenedApp(pid: 4242, bundleID: app == .chatGPT ? chatGPTBundle : app.bundleIDs[0], wasRunning: wasRunning)
    }
    func menuItems(pid: Int32) async -> [FastMenuItem] { menu }
    func press(_ item: FastMenuItem, pid: Int32) async -> Bool {
        pressed.append(item.path.joined(separator: " > "))
        guard pressChanges else { return true }
        if screen == .chatWithoutSidebar, item.title == "새 채팅" {
            screen = newChatOpensCodex ? .codex : .blankChat
            state.content = (state.content ?? 0) + 1
            return true
        }
        if item.title == "새 채팅" || item.title.contains("창") || item.title.lowercased().contains("window") { state.windows.insert(2) }
        else { state.content = (state.content ?? 0) + 1 }
        return true
    }
    func windowText(pid: Int32) async -> FastWindowText? {
        if readDelay > .zero { try? await Task.sleep(for: readDelay) }
        onRead?("text")
        guard screen != .uncapturable else { return nil }
        textReads += 1
        let text = Self.text(screen)
        return streaming ? FastWindowText(frame: text.frame, lines: text.lines + [Self.line("streaming answer \(textReads)", 700, 340, 220)]) : text
    }
    func click(_ point: CGPoint, pid: Int32) async -> Bool {
        guard let hit = Self.text(screen).lines.first(where: { $0.rect.contains(point) }) else { return false }
        clicked.append(hit.text)
        guard pressChanges, !swallowClicks else { return true }
        switch (screen, hit.text) {
        case (.codex, "Codex v"): screen = .codexPopup
        case (.codexPopup, "◎ ChatGPT"): screen = .chat
        case (.chatWork, "Chat"): screen = workChatTarget
        case (.mbWorkThread, "C 새 채팅"): screen = .mbWorkStart
        case (.mbWorkStart, "Chat"): screen = mbChatTarget
        case (.chat, "C 새 채팅"), (.blankChat, "C 새 채팅"):
            state.content = (state.content ?? 0) + 1
            screen = newChatOpensCodex ? .codex : .blankChat
        default: break
        }
        return true
    }
    func windowState(pid: Int32, content: Bool) async -> FastWindowState {
        onRead?(content ? "content" : "windows")
        polls += 1
        if !wasRunning, polls >= windowsAfterPolls, !state.windows.contains(1) { state.windows.insert(1) }
        var visible = state
        if !content { visible.content = nil }
        return visible
    }
    func runningPlayers() async -> [String] { onRead?("players"); return players }
    func blockingDialog(pid: Int32) async -> String? { onRead?("dialog"); return dialog }
    func mediaKey(_ command: MediaCommand) async throws { keys.append(command) }
    func volume() async -> Double? { onRead?("volume"); return level }
    func setVolume(_ value: Double) async -> Bool {
        guard level != nil else { return false }
        level = quantized ? (value * 16).rounded() / 16 : value
        return true
    }
    func isMuted() async -> Bool? { muted }
    func setMuted(_ value: Bool) async -> Bool { muted = value; return true }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}

private actor FastGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters = [] }
}

private actor FastPromptProbe {
    var prompts: [String] = []
    func add(_ prompt: String) { prompts.append(prompt) }
}
