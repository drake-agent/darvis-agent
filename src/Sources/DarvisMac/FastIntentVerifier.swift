import AppKit
import ApplicationServices
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
final class FastIntentVerifier {
    struct Failure: Error { let step: String; let reason: String }

    private let model: DarvisViewModel
    private let outdir: URL
    private let logDirectory: URL
    private let speech = ScriptedSpeechInput()
    private var spoken: [(at: Date, text: String, acknowledgement: Bool)] = []
    private var checks: [[String: Any]] = []
    private var scenarios: [[String: Any]] = []
    private var info: [String: Any] = [:]

    init(model: DarvisViewModel, outdir: URL, logDirectory: URL) {
        self.model = model
        self.outdir = outdir
        self.logDirectory = logDirectory
    }

    func run() async {
        let started = Date()
        var failure: Failure?
        let recordsBefore = model.tasks.count
        let previous = NSWorkspace.shared.frontmostApplication
        do {
            try FileManager.default.createDirectory(at: outdir, withIntermediateDirectories: true)
            try await prepare()
            model.replaceSpeechInputForVerification(speech)
            model.spokenSentences.listen("fast-intent-verifier") { [weak self] sentence in
                guard let self else { return }
                self.spoken.append((Date(), sentence, sentence == self.model.lastAcknowledgement))
            }
            let chatGPTInstalled = FastIntentApp.chatGPT.bundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            let (transcript, app, surface) = chatGPTInstalled
                ? ("챗지피티 열고 새 대화 시작해", FastIntentApp.chatGPT, FastIntentSurface.chat)
                : ("텍스트 편집기 열고 새 문서", FastIntentApp.textEdit, FastIntentSurface.document)
            info["liveCase"] = chatGPTInstalled ? "ChatGPT new chat" : "TextEdit new document (ChatGPT is not installed here)"
            await attempt {
                try await self.ensureRunning(app)
                if let result = await self.cancelQuitSheet(app, record: "setup.cancel-quit") {
                    self.info["quitSheetAtStart"] = result.detail
                    try self.check("setup.quit-sheet-closed", result.closed, result.detail)
                }
                let codex = app == .chatGPT ? await self.setMode("Codex", record: "setup.codex-mode") : false
                try self.check("setup.codex-mode", app != .chatGPT || codex, "the window was put in Codex mode before scenario 1")
                try await self.positive("1", "codex-mode", transcript, app: app, surface: surface, expectSwitch: app == .chatGPT ? true : nil)
            }
            try await Task.sleep(for: .seconds(1.5))
            await settle()
            await attempt {
                try await self.ensureRunning(app)
                try await self.positive("1b", "chatgpt-mode", transcript, app: app, surface: surface, expectSwitch: app == .chatGPT ? false : nil)
            }
            try await Task.sleep(for: .seconds(1.5))
            await settle()
            if let skipped = await quit(app) {
                scenarios.append(["name": "fast-intent-not-running", "skipped": skipped])
            } else {
                await attempt { try await self.positive("2", "not-running", transcript, app: app, surface: surface) }
            }
            try await Task.sleep(for: .seconds(1.5))
            await settle()
            await attempt { try await self.negative("ChatGPT 열지 마") }
            if app == .chatGPT, runningApp(app) != nil {
                if let result = await cancelQuitSheet(app, record: "teardown.cancel-quit"), !result.closed {
                    info["endMode"] = "unconfirmed: " + result.detail
                } else {
                    info["endMode"] = await setMode("ChatGPT", record: "teardown.chatgpt-mode") ? await chatTab() : "unconfirmed"
                }
            }
            failure = failures.first
        } catch let error as Failure {
            failure = error
        } catch {
            failure = Failure(step: "unexpected", reason: error.localizedDescription)
        }
        if let previous, !previous.isTerminated, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previous.activate()
            await SystemComputerDriver.bringForward(previous.processIdentifier)
            info["restoredFrontmost"] = previous.bundleIdentifier ?? previous.localizedName ?? "?"
        }
        var result: [String: Any] = info
        result["ok"] = failure == nil
        if let failure { result["failure"] = ["step": failure.step, "reason": failure.reason] }
        result["failures"] = failures.map { ["step": $0.step, "reason": $0.reason] }
        result["checks"] = checks
        result["scenarios"] = scenarios
        result["recordsAdded"] = model.tasks.count - recordsBefore
        result["decisionLog"] = decisionLines()
        result["startedAt"] = ISO8601DateFormatter().string(from: started)
        result["finishedAt"] = ISO8601DateFormatter().string(from: Date())
        do {
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: outdir.appendingPathComponent("result.json"))
        } catch { failure = failure ?? Failure(step: "result.json", reason: "not written: \(error.localizedDescription)") }
        print(failure == nil ? "VERIFY_FAST_INTENT_OK" : "VERIFY_FAST_INTENT_FAILED: \(failure!.step): \(failure!.reason)")
        exit(failure == nil ? 0 : 1)
    }

    private var failures: [Failure] = []

    private func attempt(_ body: () async throws -> Void) async {
        do { try await body() }
        catch let error as Failure { failures.append(error) }
        catch { failures.append(Failure(step: "unexpected", reason: error.localizedDescription)) }
    }

    private func settle() async {
        _ = await wait(90) { !self.model.isBusy && !self.model.isListening && self.model.tasks.allSatisfy { $0.status.isTerminal } }
    }

    private func check(_ name: String, _ ok: Bool, _ detail: String = "") throws {
        checks.append(["step": name, "ok": ok, "detail": detail])
        if !ok { throw Failure(step: name, reason: detail) }
    }

    private func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = Deadline(seconds: seconds)
        while !end.expired {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func prepare() async throws {
        let mine = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "app.darvis")
            .filter { $0.processIdentifier != mine }
        try check("single-instance", others.isEmpty, others.isEmpty ? "only this Darvis runs" :
                  "another Darvis is running (pid \(others.map { String($0.processIdentifier) }.joined(separator: ","))); quit it first")
        try check("accessibility", AXIsProcessTrusted(), "Darvis needs Accessibility to press menu items")
        try check("connected", await wait(15) { model.isConnected && !model.isBusy }, "the view model connected to this Mac's host")
        info["conversationModel"] = ModelPreferences.current.conversation.rawValue
        info["voiceReplies"] = model.voiceRepliesEnabled
        info["frontmostAtStart"] = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? NSNull()
    }

    private func windows(of bundleIDs: [String]) -> [[String: Any]] {
        let pids = Set(bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }.map(\.processIdentifier))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { entry in
            guard let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pids.contains(pid),
                  (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { return nil }
            return ["number": entry[kCGWindowNumber as String] ?? NSNull(), "title": entry[kCGWindowName as String] ?? NSNull()]
        }
    }

    private func focusedWindowTitle(_ bundleIDs: [String]) -> String? {
        guard let app = bundleIDs.lazy.flatMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0) }).first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &window) == .success, let window,
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }

    private func speak(_ number: String, _ transcript: String, record: inout [String: Any], timeout: Double) async throws -> (TaskRecord, submitted: Date, done: Date) {
        speech.transcript = transcript
        let previousSubmitted = model.lastSubmittedTaskID
        try check("\(number).idle", await wait(10) { !model.isBusy && !model.isListening }, "the previous request settled")
        model.beginPushToTalk()
        try check("\(number).listening", await wait(5) { model.isListening }, "push-to-talk started listening")
        try? await Task.sleep(for: .milliseconds(300))
        let released = Date()
        model.endPushToTalk()
        let sent = await wait(15) { model.lastSubmittedTaskID != previousSubmitted && model.lastSubmittedTaskID != nil }
        if !sent { record["speechTrace"] = model.speechTrace; record["error"] = model.errorMessage ?? NSNull() }
        try check("\(number).submitted", sent, "release sent the transcript")
        let submitted = Date()
        record["releaseToSubmitMs"] = Int(submitted.timeIntervalSince(released) * 1000)
        let id = model.lastSubmittedTaskID!
        record["taskID"] = id.uuidString
        let finished = await wait(timeout) { model.tasks.first { $0.id == id }?.status.isTerminal == true }
        let done = Date()
        guard let task = model.tasks.first(where: { $0.id == id }) else { throw Failure(step: "\(number).task", reason: "task vanished") }
        record["submitToDoneMs"] = finished ? Int(done.timeIntervalSince(submitted) * 1000) : NSNull()
        record["status"] = task.status.rawValue
        record["kind"] = task.kind.rawValue
        record["answer"] = task.result ?? task.error ?? ""
        record["answeredBy"] = task.answeredBy?.label ?? NSNull()
        try check("\(number).done", finished && task.status == .completed, "completed within \(Int(timeout)) s (status \(task.status.rawValue), \(task.error ?? ""))")
        return (task, submitted, done)
    }

    private func runningApp(_ app: FastIntentApp) -> NSRunningApplication? {
        app.bundleIDs.lazy.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }.first { !$0.isTerminated }
    }

    private func ensureRunning(_ app: FastIntentApp) async throws {
        if runningApp(app) == nil, let url = app.bundleIDs.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        try check("setup.running", await wait(15) { !self.windows(of: app.bundleIDs).isEmpty }, "\(app.rawValue) runs with a window before the first scenario")
        try? await Task.sleep(for: .seconds(1))
    }

    private func quit(_ app: FastIntentApp) async -> String? {
        runningApp(app)?.terminate()
        let end = Deadline(seconds: 5)
        while !end.expired {
            if runningApp(app) == nil { try? await Task.sleep(for: .seconds(1)); return nil }
            if let cancelled = await cancelQuitSheet(app, record: "not-running.cancel-quit") {
                return "skipped: \(app.rawValue) asks to confirm quitting (tasks running); \(cancelled.detail), not forced"
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return runningApp(app) == nil ? nil : "skipped: \(app.rawValue) did not quit within 5 s and showed no readable confirmation; not forced"
    }

    private func cancelQuitSheet(_ app: FastIntentApp, record name: String) async -> (detail: String, closed: Bool)? {
        guard app == .chatGPT, let running = runningApp(app) else { return nil }
        running.activate()
        await SystemComputerDriver.bringForward(running.processIdentifier)
        try? await Task.sleep(for: .milliseconds(300))
        let driver = SystemFastIntentDriver()
        let pid = running.processIdentifier
        guard var text = await driver.windowText(pid: pid),
              var question = text.lines.first(where: { line in ["종료할까요", "quit chatgpt", "do you want to quit"].contains { line.text.lowercased().contains($0) } }) else { return nil } // copy:prompt
        var entry: [String: Any] = ["name": name, "question": question.text]
        defer { scenarios.append(entry) }
        func closed() async -> Bool {
            try? await Task.sleep(for: .milliseconds(700))
            return await driver.windowText(pid: pid).map { ChatGPTScreen.dialog($0) == nil } ?? false
        }
        if let pressed = await driver.pressDialogButton(pid: pid, titles: ["취소", "Cancel"]) {
            let gone = await closed()
            entry["axPressed"] = pressed; entry["sheetClosed"] = gone
            if gone { return ("\(pressed) pressed (Accessibility), sheet closed", true) }
        }
        if entry["axPressed"] != nil {
            guard let fresh = await driver.windowText(pid: pid) else {
                entry["result"] = "pressed by Accessibility; window not readable after; no OCR click"
                return ("Accessibility press, sheet state unknown; no click", false)
            }
            guard ChatGPTScreen.dialog(fresh) != nil,
                  let again = fresh.lines.first(where: { line in ["종료할까요", "quit chatgpt", "do you want to quit"].contains { line.text.lowercased().contains($0) } }) else { // copy:prompt
                entry["result"] = "no sheet in a fresh read after the Accessibility press"
                return ("Accessibility press, sheet gone on re-read", true)
            }
            text = fresh; question = again
        }
        let near = question.rect.insetBy(dx: -300, dy: -40).union(question.rect.offsetBy(dx: 0, dy: 260))
        guard let cancel = text.lines.first(where: { ["취소", "cancel"].contains(ChatGPTScreen.words($0.text).joined(separator: " ")) && near.intersects($0.rect) }) else {
            entry["result"] = "no exact 취소/Cancel found; left alone"
            return ("no cancel button read; left alone", false)
        }
        let point = CGPoint(x: cancel.rect.midX, y: cancel.rect.midY)
        entry["ownerAtPoint"] = SystemFastIntentDriver.owner(at: point)
        let clicked = await driver.click(point, pid: pid)
        let gone = await closed()
        entry["clicked"] = "\(cancel.text) at (\(Int(point.x)), \(Int(point.y)))"; entry["clickAccepted"] = clicked; entry["sheetClosed"] = gone
        return ("\(cancel.text) click \(clicked ? "accepted" : "refused"), sheet \(gone ? "closed" : "still open")", clicked && gone)
    }

    private func chatTab() async -> String {
        guard let running = runningApp(.chatGPT) else { return "not running" }
        let driver = SystemFastIntentDriver()
        var record: [String: Any] = ["name": "teardown.chat-tab"]
        defer { scenarios.append(record) }
        for attempt in 0..<8 {
            guard let text = await driver.windowText(pid: running.processIdentifier) else { record["result"] = "not captured"; return "ChatGPT (tab unread)" }
            let reading = ChatGPTScreen.read(text)
            record["read\(attempt)"] = ["mode": reading.mode.rawValue, "work": reading.workTab, "proven": reading.proven, "markers": reading.markers]
            guard reading.blocked == nil, await driver.blockingDialog(pid: running.processIdentifier) == nil else {
                record["result"] = "dialog; left alone"
                return "ChatGPT, dialog still open"
            }
            if reading.proven { record["result"] = "Chat tab"; return "ChatGPT, Chat tab" }
            if reading.mode == .chatGPT, reading.workTab, let tab = reading.chatToggle, record["clickChat"] == nil {
                record["clickChat"] = await driver.click(CGPoint(x: tab.midX, y: tab.midY), pid: running.processIdentifier)
            } else if reading.mode == .chatGPT, reading.workTab, reading.chatToggle == nil, record["clickNewChat"] == nil,
                      let control = ChatGPTScreen.newChatControl(text) {
                record["clickNewChat"] = await driver.click(CGPoint(x: control.midX, y: control.midY), pid: running.processIdentifier)
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        record["result"] = "Chat tab unconfirmed"
        return "ChatGPT, Chat tab unconfirmed"
    }

    private func setMode(_ target: String, record name: String) async -> Bool {
        var steps: [[String: Any]] = []
        var ok = false
        defer { scenarios.append(["name": name, "target": target, "ok": ok, "steps": steps]) }
        guard let running = runningApp(.chatGPT) else { steps.append(["step": "not running"]); return false }
        running.activate()
        await SystemComputerDriver.bringForward(running.processIdentifier)
        let driver = SystemFastIntentDriver()
        let pid = running.processIdentifier
        let wanted = target.lowercased(), other = wanted == "codex" ? "chatgpt" : "codex"
        func label(_ text: FastWindowText) -> (rect: CGRect, word: String)? {
            let corner = CGRect(origin: text.frame.origin, size: ChatGPTScreen.corner)
            for line in text.lines where corner.intersects(line.rect) {
                let words = ChatGPTScreen.words(line.text)
                guard words.count <= 3 else { continue }
                if words.contains("codex") { return (line.rect, "codex") }
                if words.contains("chatgpt") { return (line.rect, "chatgpt") }
            }
            return nil
        }
        func lines(_ text: FastWindowText) -> [[String: Any]] {
            text.lines.prefix(40).map { ["text": $0.text, "box": ["x": Int($0.rect.minX), "y": Int($0.rect.minY), "width": Int($0.rect.width), "height": Int($0.rect.height)]] }
        }
        for attempt in 0..<2 {
            guard let text = await driver.windowText(pid: pid), let switcher = label(text) else {
                steps.append(["step": "read", "detail": "no mode label at the top left"]); return false
            }
            steps.append(["step": "read", "detail": "switcher reads \(switcher.word)", "lines": lines(text)])
            if switcher.word == wanted { ok = true; return true }
            guard attempt == 0 else { return false }
            let point = CGPoint(x: switcher.rect.midX, y: switcher.rect.midY)
            let clicked = await driver.click(point, pid: pid)
            steps.append(["step": "click switcher", "detail": "(\(Int(point.x)), \(Int(point.y))) \(clicked ? "ok" : "refused")"])
            guard clicked else { return false }
            var entry: CGRect?
            for _ in 0..<6 where entry == nil {
                try? await Task.sleep(for: .milliseconds(200))
                guard let popup = await driver.windowText(pid: pid) else { continue }
                entry = popup.lines.first { line in
                    let words = ChatGPTScreen.words(line.text)
                    return words.contains(wanted) && !words.contains(other) && words.count <= 3
                        && line.rect.minY > switcher.rect.midY && line.rect.minY < switcher.rect.maxY + 360
                }?.rect
                steps.append(["step": "popup read", "detail": entry == nil ? "no \(target) entry" : "entry found", "lines": lines(popup)])
            }
            guard let entry else { return false }
            let entryPoint = CGPoint(x: entry.midX, y: entry.midY)
            let chosen = await driver.click(entryPoint, pid: pid)
            steps.append(["step": "click \(target)", "detail": "(\(Int(entryPoint.x)), \(Int(entryPoint.y))) \(chosen ? "ok" : "refused")"])
            guard chosen else { return false }
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(500))
                if let again = await driver.windowText(pid: pid), let now = label(again), now.word == wanted {
                    steps.append(["step": "read", "detail": "switcher reads \(now.word)", "lines": lines(again)])
                    ok = true
                    return true
                }
            }
        }
        return false
    }

    private func positive(_ number: String, _ start: String, _ transcript: String, app: FastIntentApp, surface: FastIntentSurface,
                          expectSwitch: Bool? = nil) async throws {
        var record: [String: Any] = ["name": "fast-intent-\(start)", "transcript": transcript, "app": app.rawValue, "start": start]
        _ = FastIntentTrace.shared.take()
        var executorSteps: [FastIntentTrace.Step]?
        defer { record["executorSteps"] = Self.steps(executorSteps ?? FastIntentTrace.shared.take()); scenarios.append(record) }
        let driver = SystemFastIntentDriver()
        if let running = runningApp(app) {
            let combined = FastIntentExecutor.isCombinedChatGPT(app, bundleID: running.bundleIdentifier ?? "")
            let items = await driver.menuItems(pid: running.processIdentifier)
            record["combinedChatGPTApp"] = combined
            record["menuChoice"] = FastIntentExecutor.choose(items, app: app, surface: surface, combined: combined)?.path.joined(separator: " > ") ?? NSNull()
            record["menuItemsSeen"] = items.count
            if app == .chatGPT { record["modeBefore"] = await modeRecord(driver, pid: running.processIdentifier, picture: "window-\(number)-before.png").record }
        }
        record["windowsBefore"] = windows(of: app.bundleIDs)
        record["focusedTitleBefore"] = focusedWindowTitle(app.bundleIDs) ?? NSNull()
        let spokenBefore = spoken.count
        let (task, submitted, _) = try await speak(number, transcript, record: &record, timeout: 90)
        let steps = FastIntentTrace.shared.take()
        executorSteps = steps
        let heard = spoken.dropFirst(spokenBefore)
        record["spoken"] = heard.map { ["text": $0.text, "acknowledgement": $0.acknowledgement, "submitToMs": Int($0.at.timeIntervalSince(submitted) * 1000)] }
        record["windowsAfter"] = windows(of: app.bundleIDs)
        record["focusedTitleAfter"] = focusedWindowTitle(app.bundleIDs) ?? NSNull()
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        record["frontmostAfter"] = front ?? NSNull()
        var reading: ChatGPTScreen.Reading?
        if app == .chatGPT, let running = runningApp(app) {
            let after = await modeRecord(driver, pid: running.processIdentifier, picture: "window-\(number)-after.png")
            reading = after.reading
            record["modeAfter"] = after.record
        }
        try check("\(number).routing", task.kind == .conversation, "went through the conversation path (kind \(task.kind.rawValue))")
        try check("\(number).handled", task.answeredBy?.handled == true && task.answeredBy?.model == "darvis",
                  "Darvis did it itself with no model (\(task.answeredBy?.label ?? "no label"); answer \(task.result ?? task.error ?? ""))")
        try check("\(number).line", task.result == FastIntentExecutor.doneLine(app, surface, english: false), "one short line: \(task.result ?? "")")
        try check("\(number).frontmost", front.map(app.bundleIDs.contains) == true, "\(app.rawValue) is frontmost after the recipe (front: \(front ?? "-"))")
        if let reading {
            try check("\(number).mode", reading.mode == .chatGPT,
                      "the window shows ChatGPT at the top left and no Codex label, environment chip or Astra (\(reading.mode.rawValue): \(reading.markers))")
        }
        if let expectSwitch {
            let names = steps.map(\.step)
            let switched = names.contains("click Codex") && names.contains("click ChatGPT")
            try check("\(number).path", switched == expectSwitch,
                      expectSwitch ? "took the switch path: clicked the Codex switcher, then its ChatGPT entry (\(names))"
                                   : "took the skip path: no switcher click (\(names))")
        }
        try check("\(number).no-acknowledgement", !heard.contains { $0.acknowledgement }, "no '잠깐만요/할게요' was spoken for a fast intent")
        try check("\(number).log", decisionLines().last?.hasPrefix("done app.new:\(app.rawValue):\(surface.rawValue) ") == true,
                  "decision log: \(decisionLines().last ?? "none")")
        record["ok"] = true
    }

    private func modeRecord(_ driver: SystemFastIntentDriver, pid: Int32, picture: String) async -> (record: [String: Any], reading: ChatGPTScreen.Reading?) {
        guard let text = await driver.windowText(pid: pid) else { return (["error": "window not captured (Screen Recording?)"], nil) }
        let reading = ChatGPTScreen.read(text)
        if let png = text.png {
            do { try png.write(to: outdir.appendingPathComponent(picture)) }
            catch { failures.append(Failure(step: "evidence", reason: "\(picture) not written: \(error.localizedDescription)")) }
        }
        func box(_ rect: CGRect) -> [String: Int] { ["x": Int(rect.minX), "y": Int(rect.minY), "width": Int(rect.width), "height": Int(rect.height)] }
        return (["mode": reading.mode.rawValue, "markers": reading.markers, "switcher": reading.switcher.map(box) ?? NSNull(),
                 "window": box(text.frame), "picture": outdir.appendingPathComponent(picture).path,
                 "lines": text.lines.map { ["text": $0.text, "box": box($0.rect)] }], reading)
    }

    static func steps(_ steps: [FastIntentTrace.Step]) -> [[String: Any]] {
        steps.map { step in
            var entry: [String: Any] = ["ms": step.ms, "step": step.step, "detail": step.detail]
            if !step.lines.isEmpty {
                entry["lines"] = step.lines.map { ["text": $0.text, "box": ["x": Int($0.rect.minX), "y": Int($0.rect.minY), "width": Int($0.rect.width), "height": Int($0.rect.height)]] }
            }
            return entry
        }
    }

    private func negative(_ transcript: String) async throws {
        var record: [String: Any] = ["name": "negative", "transcript": transcript]
        defer { scenarios.append(record) }
        let (task, _, _) = try await speak("3", transcript, record: &record, timeout: 90)
        try check("3.routing", task.kind == .conversation && task.answeredBy?.handled != true,
                  "went to the conversation model (\(task.answeredBy?.label ?? "no label"))")
        try check("3.log", decisionLines().last?.hasPrefix("abstain negation ") == true, "decision log: \(decisionLines().last ?? "none")")
        record["ok"] = true
    }

    private func decisionLines() -> [String] {
        let file = logDirectory.appendingPathComponent("logs/fast-intents.log")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(6).map { $0.split(separator: "] ", maxSplits: 1).last.map(String.init) ?? String($0) }
    }
}
