import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func fastIntentIntegrationCheck() async throws {
        var failures: [String] = []
        func expect(_ value: Bool, _ message: String) { if !value { failures.append(message) } }
        for text in ["ChatGPT 새 대화 열어서는안돼", "ChatGPT 새 대화 열어서전송해"] {
            expect(FastIntent.match(text) == nil, "fast matcher must abstain on negated or compound verb: \(text)")
        }
        for cancelTask in [false, true] {
            for read in ["content", "players", "volume", "dialog"] {
                let driver = FakeFastDriver(), stop = StopFlag()
                driver.menu = [.init(id: 1, path: ["파일", "새 탭"])]
                driver.players = ["com.apple.Music"]
                driver.onRead = { name in
                    guard name == read else { return }
                    if cancelTask { withUnsafeCurrentTask { $0?.cancel() } } else { stop.value = true }
                }
                let executor = FastIntentExecutor(driver: driver, stopWatch: { { stop.value } }, verifyWindow: 0.05, poll: .milliseconds(1))
                let intent: FastIntent = ["content", "dialog"].contains(read) ? .newItem(.chrome, .tab) : .media(read == "players" ? .next : .volumeUp, app: nil)
                let outcome = await Task { await executor.run(intent) }.value
                expect(outcome == .stopped && driver.pressed.isEmpty && driver.keys.isEmpty && driver.level == 0.5,
                            "\(cancelTask ? "task cancel" : "stop key") during \(read) read prevents later writes: \(outcome)")
            }
        }
        let driver = FakeFastDriver()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chat
        driver.pressChanges = false
        let executor = FastIntentExecutor(driver: driver, verifyWindow: 0.05, poll: .milliseconds(1), chatGPTBudget: 0.4)
        let noChange = await executor.run(.newItem(.chatGPT, .chat))
        if case .failed = noChange {} else { failures.append("ChatGPT mode alone cannot prove a new chat: \(noChange)") }
        driver.streaming = true
        let streaming = await executor.run(.newItem(.chatGPT, .chat))
        if case .failed = streaming {} else { failures.append("old-chat streaming cannot prove a swallowed new-chat click: \(streaming)") }
        for blank in [false, true] {
            driver.reset()
            driver.menu = FakeFastDriver.combinedMenu
            driver.screen = blank ? .blankChat : .chat
            driver.dialog = "sheet: pending confirmation"
            let blocked = await executor.run(.newItem(.chatGPT, .chat))
            if case .failed = blocked {} else { failures.append("a dialog blocks even an already blank chat: \(blocked)") }
            expect(driver.clicked.isEmpty && driver.pressed.isEmpty, "dialog refusal performs no mutation")
        }
        for combined in [false, true] {
            driver.reset()
            driver.menu = combined ? FakeFastDriver.combinedMenu : [.init(id: 1, path: ["파일", "새 탭"])]
            driver.screen = .chat
            driver.onRead = { if $0 == "content" { driver.dialog = "sheet: appeared during read" } }
            let late = await executor.run(.newItem(combined ? .chatGPT : .chrome, combined ? .chat : .tab))
            if case .failed = late {} else { failures.append("dialog appearing during read must block next mutation: \(late)") }
            expect(driver.clicked.isEmpty && driver.pressed.isEmpty, "late dialog prevents menu or OCR click")
        }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chat
        var reads = 0
        driver.onRead = { if $0 == "text" { reads += 1; if reads > 1 { driver.screen = .quitSheet } } }
        let proofDialog = await executor.run(.newItem(.chatGPT, .chat))
        if case .failed = proofDialog {} else { failures.append("a dialog appearing after click prevents success: \(proofDialog)") }
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .blankChat
        driver.pressChanges = false
        let blankChat = await executor.run(.newItem(.chatGPT, .chat))
        expect(blankChat == .done("ChatGPT 새 대화 열었어요.") && driver.clicked.isEmpty && driver.pressed.isEmpty,
               "an already blank regular chat satisfies the target without duplicate actions")
        let blank = FakeFastDriver.text(.blankChat)
        let drafted = FastWindowText(frame: blank.frame, lines: blank.lines.filter { !$0.text.contains("물어보세요") })
        expect(!ChatGPTScreen.isBlankChat(drafted), "a greeting without an empty composer does not prove blank chat")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chat
        let newWindow = await executor.run(.newItem(.chatGPT, .window))
        expect(newWindow == .done("ChatGPT 새 창 열었어요.") && driver.pressed == ["파일 > 새 창"] && driver.clicked.isEmpty,
                    "ChatGPT window request opens and reports a window: \(newWindow)")
        let workExecutor = FastIntentExecutor(driver: driver, verifyWindow: 0.05, poll: .milliseconds(1), chatGPTBudget: 2)
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chatWork
        driver.workChatTarget = .blankChat
        let workWindow = await workExecutor.run(.newItem(.chatGPT, .window))
        expect(workWindow == .done("ChatGPT 새 창 열었어요.") && driver.clicked == ["Chat"] && driver.pressed == ["파일 > 새 창"],
               "Work to blank Chat must still create the requested window: \(workWindow)")
        driver.reset()
        driver.menu = FakeFastDriver.combinedMenu
        driver.screen = .chatWork
        let stopAfterTab = StopFlag()
        driver.onRead = { if $0 == "text", driver.screen == .chat { stopAfterTab.value = true } }
        let stoppedWork = FastIntentExecutor(driver: driver, stopWatch: { { stopAfterTab.value } }, poll: .milliseconds(1), chatGPTBudget: 2)
        let stoppedTab = await stoppedWork.run(.newItem(.chatGPT, .chat))
        expect(stoppedTab == .stopped && driver.clicked == ["Chat"] && driver.pressed.isEmpty,
               "stop during Chat-tab reread prevents the subsequent new-chat click")
        let queue = DispatchQueue(label: "darvis.fast-intent-test")
        let release = DispatchSemaphore(value: 0), acted = StopFlag()
        await withCheckedContinuation { entered in
            queue.async { entered.resume(); release.wait() }
        }
        let queued = Task { await SystemFastIntentDriver.performAction(on: queue) { acted.value = true; return true } }
        try await Task.sleep(for: .milliseconds(30))
        queued.cancel()
        release.signal()
        let queuedResult = await queued.value
        expect(!queuedResult && !acted.value, "cancelled queued AX action never dispatches its mutation")
        let normal = await SystemFastIntentDriver.performAction(on: queue) { acted.value = true; return true }
        expect(normal && acted.value, "uncancelled queued AX action runs once")
        try require(failures.isEmpty, failures.joined(separator: "\n"))
        print("PASS: fast-intent integration rejects compound/negated verbs, stops after reads, refuses initial/late/proof dialogs, rejects streaming proof, preserves blank chat and window intent")
    }
}
