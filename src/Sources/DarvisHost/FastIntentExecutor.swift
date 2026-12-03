import Foundation
import DarvisCore

public actor FastIntentExecutor {
    private let driver: any FastIntentDriver
    private let stopWatch: @Sendable () -> (@Sendable () -> Bool)
    private let verifyWindow: Double
    private let poll: Duration
    private let chatGPTBudget: Double
    private var running = false
    private let lease: ScreenInputLease?
    private var held: (owner: ScreenWorkOwner, epoch: Int)?

    public init(driver: any FastIntentDriver, stopWatch: @escaping @Sendable () -> (@Sendable () -> Bool) = { { false } },
                verifyWindow: Double = 2, poll: Duration = .milliseconds(100), chatGPTBudget: Double = 8, lease: ScreenInputLease? = nil) {
        self.driver = driver
        self.lease = lease
        self.chatGPTBudget = chatGPTBudget
        self.stopWatch = stopWatch
        self.verifyWindow = verifyWindow
        self.poll = poll
    }

    public func run(_ intent: FastIntent, english: Bool = false) async -> FastIntentOutcome {
        if case .ideaCapture(let text) = intent { return .done(await IdeaCapture.reply(text)) }
        guard !running else { return .failed(english ? "Darvis was already doing another quick action." : "Darvis가 다른 빠른 동작을 하던 중이었어요.") }
        running = true
        defer { running = false }
        let stopped = stopWatch()
        if let lease {
            let owner = ScreenWorkOwner(id: "fast-intent:\(UUID().uuidString)", parentID: nil, label: "빠른 동작")
            defer { lease.end(owner.id); held = nil }
            switch await lease.acquire(owner) {
            case .granted(let epoch): held = (owner, epoch)
            case .busy(let label):
                return .failed(english ? "Another task (\(label)) was using the screen." : ScreenInputLease.busyText(label))
            case .cancelled: return .stopped
            case .refused(let text): return .failed(text)
            }
            return await perform(intent, english: english, stopped: stopped)
        }
        return await perform(intent, english: english, stopped: stopped)
    }

    private func perform(_ intent: FastIntent, english: Bool, stopped: @escaping @Sendable () -> Bool) async -> FastIntentOutcome {
        FastIntentTrace.shared.begin()
        FastIntentTrace.shared.add("intent", intent.logName)
        do {
            let outcome: FastIntentOutcome
            switch intent {
            case .newItem(let app, let surface): outcome = try await newItem(app, surface, english: english, stopped: stopped)
            case .media(let command, let app): outcome = try await media(command, app: app, english: english, stopped: stopped)
            case .ideaCapture(let text): outcome = .done(await IdeaCapture.reply(text))
            }
            try check(stopped)
            return outcome
        } catch is CancellationError {
            return .stopped
        } catch let failure as FastIntentFailure {
            return stopped() ? .stopped : .failed(failure.note)
        } catch {
            return stopped() ? .stopped : .failed(error.localizedDescription)
        }
    }

    private func check(_ stopped: @Sendable () -> Bool) throws {
        try Task.checkCancellation()
        if stopped() { throw CancellationError() }
    }

    private func checkLease() throws {
        guard let lease, let held else { return }
        guard lease.isCurrent(held.owner, epoch: held.epoch) else { throw CancellationError() }
    }

    private func touchLease() {
        if let lease, let held { lease.touch(held.owner) }
    }

    private func checkDialog(pid: Int32, name: String, english: Bool, stopped: @Sendable () -> Bool) async throws {
        let dialog = await driver.blockingDialog(pid: pid)
        try check(stopped)
        if let dialog {
            FastIntentTrace.shared.add("hand-off", "dialog: \(dialog)")
            throw FastIntentFailure(english ? "\(name) is showing a dialog (\(dialog)); the user has to answer it before any further action."
                                            : "\(name)에 확인 창이 떠 있어서(\(dialog)) 더 누르지 않았어요. 사용자가 먼저 답해야 해요.")
        }
    }

    private func newItem(_ app: FastIntentApp, _ surface: FastIntentSurface, english: Bool, stopped: @Sendable () -> Bool) async throws -> FastIntentOutcome {
        let name = app.title
        guard driver.accessibilityTrusted() else {
            throw FastIntentFailure(english ? "Darvis has no Accessibility permission, so it could not press \(name)'s menu."
                                            : "손쉬운 사용 권한이 없어 \(name) 메뉴를 누르지 못했어요.")
        }
        try check(stopped)
        let launched = try await driver.open(app)
        let pid = launched.pid
        let combined = Self.isCombinedChatGPT(app, bundleID: launched.bundleID)
        let state = try await settledWindows(pid: pid, name: name, launched: !launched.wasRunning, stopped: stopped)
        guard state.frontmost else {
            throw FastIntentFailure(english ? "\(name) was opened but did not come to the front." : "\(name)\(Self.josa(app, "을", "를")) 열었지만 앞으로 가져오지 못했어요.")
        }
        if let dialog = await driver.blockingDialog(pid: pid) {
            FastIntentTrace.shared.add("hand-off", "dialog: \(dialog)")
            throw FastIntentFailure(english ? "\(name) is showing a dialog (\(dialog)), so nothing was pressed; the user has to answer it first."
                                            : "\(name)에 확인 창이 떠 있어서(\(dialog)) 아무것도 누르지 않았어요. 사용자가 먼저 답해야 해요."
                                    + (combined ? Self.codexWarning(english: english) : ""))
        }
        var items = await driver.menuItems(pid: pid)
        if items.isEmpty {
            try await Task.sleep(for: .milliseconds(500))
            try check(stopped)
            items = await driver.menuItems(pid: pid)
        }
        let chosen = Self.choose(items, app: app, surface: surface, combined: combined)
        if combined {
            do {
                return try await combinedChatGPT(pid: pid, surface: surface, explicit: chosen,
                                                 english: english, stopped: stopped)
            }
            catch let failure as FastIntentFailure { throw FastIntentFailure(failure.note + Self.codexWarning(english: english)) }
        }
        guard let item = chosen else { throw FastIntentFailure(Self.missingNote(items, app: app, surface: surface, english: english)) }
        try check(stopped)
        let before = await driver.windowState(pid: pid, content: true)
        try await checkDialog(pid: pid, name: name, english: english, stopped: stopped)
        try checkLease()
        let accepted = await driver.press(item, pid: pid)
        touchLease()
        guard accepted else {
            throw FastIntentFailure(english ? "\(name) did not accept its '\(item.title)' menu item." : "\(name)의 '\(item.title)' 메뉴를 눌렀지만 앱이 받지 않았어요.")
        }
        if try await changed(pid: pid, since: before, stopped: stopped) { return .done(Self.doneLine(app, surface, english: english)) }
        throw FastIntentFailure(english ? "Pressed '\(item.title)' in \(name), but could not see a new \(Self.noun(surface, english: true)) open."
                                        : "\(name)에서 '\(item.title)' 메뉴를 눌렀지만 새 \(Self.noun(surface, english: false))\(Self.nounJosa(surface, "이", "가")) 열린 것을 확인하지 못했어요.")
    }

    private func settledWindows(pid: Int32, name: String, launched: Bool, stopped: @Sendable () -> Bool) async throws -> FastWindowState {
        var previous: FastWindowState?
        var state = await driver.windowState(pid: pid, content: false)
        let deadline = Deadline(seconds: launched ? 6 : 3)
        while !deadline.expired {
            try check(stopped)
            if state.frontmost, !(launched && state.windows.isEmpty), let previous, previous.frontmost, previous.windows == state.windows { return state }
            previous = state
            try await Task.sleep(for: poll)
            state = await driver.windowState(pid: pid, content: false)
        }
        if launched, state.windows.isEmpty {
            throw FastIntentFailure("\(name)의 첫 창이 나타나지 않아 아무것도 누르지 않았어요.")
        }
        return state
    }

    private func changed(pid: Int32, since before: FastWindowState, stopped: @Sendable () -> Bool) async throws -> Bool {
        let end = Deadline(seconds: verifyWindow)
        var rounds = 0
        repeat {
            try await Task.sleep(for: poll)
            try check(stopped)
            rounds += 1
            let after = await driver.windowState(pid: pid, content: rounds % 3 == 0)
            var comparable = before
            if after.content == nil { comparable.content = nil }
            if after.frontmost, after.changed(from: comparable) { return true }
        } while !end.expired
        return false
    }

    public static func isCombinedChatGPT(_ app: FastIntentApp, bundleID: String) -> Bool {
        app == .chatGPT && FastIntentApp.codex.bundleIDs.contains(bundleID)
    }

    static func codexWarning(english: Bool) -> String {
        english ? " Note: in this ChatGPT app ⌘N and File > New Chat open Codex/Work threads, even in ChatGPT mode. Choose ChatGPT in the window's top-left mode switcher (Codex ▾), select the 'Chat' half of the Chat | Work toggle, then click the sidebar's New chat; a regular chat shows 'ChatGPT에게 물어보세요' and no 'GPT-6 Astra' model."
                : " 참고: 이 ChatGPT 앱에서 ⌘N과 파일 > 새 채팅은 ChatGPT 모드에서도 Codex/Work 스레드를 열어요. 창 왼쪽 위 모드 전환(Codex ▾)에서 ChatGPT를 고르고, 위쪽 Chat | Work 토글에서 Chat을 고른 뒤 사이드바의 '새 채팅'을 누르세요. 일반 대화는 'ChatGPT에게 물어보세요'가 보이고 'GPT-6 Astra' 모델이 없어요."
    }

    private func combinedChatGPT(pid: Int32, surface: FastIntentSurface, explicit: FastMenuItem?, english: Bool, stopped: @Sendable () -> Bool) async throws -> FastIntentOutcome {
        let line = Self.doneLine(.chatGPT, surface, english: english)
        let deadline = Deadline(seconds: chatGPTBudget)
        let switchEnd = Deadline(seconds: min(chatGPTBudget, 7))
        let trace = FastIntentTrace.shared
        func note(_ korean: String, _ englishText: String) -> FastIntentFailure {
            trace.add("hand-off", korean)
            return FastIntentFailure(english ? englishText : korean)
        }
        func step() throws {
            try check(stopped)
            guard !deadline.expired else { throw note("ChatGPT 일반 대화 전환이 \(Int(chatGPTBudget))초 안에 끝나지 않았어요.", "Switching ChatGPT to a regular chat did not finish in \(Int(chatGPTBudget)) s.") }
        }
        func read(_ label: String) async throws -> (FastWindowText, ChatGPTScreen.Reading) {
            try step()
            try await checkDialog(pid: pid, name: "ChatGPT", english: english, stopped: stopped)
            guard let text = await driver.windowText(pid: pid) else {
                throw note("ChatGPT 창을 캡처하지 못해 아무것도 누르지 않았어요.", "Could not capture the ChatGPT window, so nothing was pressed.")
            }
            try step()
            let reading = ChatGPTScreen.read(text)
            trace.add(label, "mode=\(reading.mode.rawValue) proven=\(reading.proven) empty=\(ChatGPTScreen.isBlankChat(text)) switcher=\(reading.switcher.map(Self.point) ?? "-") markers=\(reading.markers)"
                      + (reading.blocked.map { " blocked=\($0)" } ?? ""), lines: text.lines)
            if let dialog = reading.blocked {
                throw note("ChatGPT 창에 확인 창이 떠 있어서('\(dialog.prefix(40))') 아무것도 누르지 않았어요. 사용자가 먼저 답해야 해요.",
                           "A confirmation is open over the ChatGPT window ('\(dialog.prefix(40))'), so nothing was clicked; the user has to answer it first.")
            }
            return (text, reading)
        }
        func click(_ rect: CGRect, _ label: String) async throws {
            try step()
            try await checkDialog(pid: pid, name: "ChatGPT", english: english, stopped: stopped)
            let point = CGPoint(x: rect.midX, y: rect.midY)
            try checkLease()
            let ok = await driver.click(point, pid: pid)
            touchLease()
            trace.add("click \(label)", "\(Self.point(rect)) \(ok ? "ok" : "refused")")
            guard ok else { throw note("'\(label)'을(를) 누르지 못했어요 (그 자리에 ChatGPT 창이 없어요).", "Could not click '\(label)' (no ChatGPT window there).") }
        }
        func reread(_ label: String, until end: Deadline, _ done: (ChatGPTScreen.Reading) -> Bool) async throws -> (FastWindowText, ChatGPTScreen.Reading) {
            var last = try await read(label)
            while !done(last.1), !end.expired {
                try await Task.sleep(for: .milliseconds(500))
                last = try await read(label)
            }
            return last
        }
        func confirmFront() async throws -> Bool {
            try await checkDialog(pid: pid, name: "ChatGPT", english: english, stopped: stopped)
            let after = await driver.windowState(pid: pid, content: true)
            try step()
            return after.frontmost
        }
        func chatStartLoop(screen first: FastWindowText, reading firstReading: ChatGPTScreen.Reading) async throws -> FastIntentOutcome {
            var screen = first, reading = firstReading
            var newChatClicks = 0, chatTabClicks = 0, lastClick: (kind: String, at: ContinuousClock.Instant)?
            func act(_ rect: CGRect, _ kind: String) async throws {
                let state = await driver.windowState(pid: pid, content: true)
                try check(stopped)
                trace.add("before \(kind)", "frontmost=\(state.frontmost) windows=\(state.windows.count)")
                try await click(rect, kind)
                lastClick = (kind, ContinuousClock.now)
            }
            func mayClick(_ count: Int) -> Bool {
                guard count < 2 else { return false }
                guard let lastClick else { return true }
                return ContinuousClock.now - lastClick.at >= .milliseconds(1500)
            }
            while true {
                if newChatClicks > 0, reading.mode == .codex {
                    throw note("'새 채팅'을 눌렀더니 창이 Codex 모드로 읽혀요 (\(reading.markers.joined(separator: ", "))). Codex 스레드가 열렸을 수 있어요.",
                               "After 'New chat' the window reads as Codex mode (\(reading.markers.joined(separator: ", "))); a Codex thread may have opened.")
                }
                if reading.proven, ChatGPTScreen.isBlankChat(screen), try await confirmFront() {
                    trace.add("evidence", lastClick?.kind == "Chat" ? "chat-tab-empty-new-chat" : lastClick == nil ? "already-empty-new-chat" : "blank-new-chat")
                    trace.add("done")
                    return .done(line)
                }
                if reading.mode == .chatGPT, reading.workTab, let tab = reading.chatToggle, mayClick(chatTabClicks) {
                    try await act(tab, "Chat")
                    chatTabClicks += 1
                } else if reading.mode == .chatGPT, !ChatGPTScreen.isBlankChat(screen), mayClick(newChatClicks),
                          let control = ChatGPTScreen.newChatControl(screen) {
                    try await act(control, "새 채팅")
                    newChatClicks += 1
                }
                guard deadline.remaining > .milliseconds(600) else { break }
                try await Task.sleep(for: .milliseconds(500))
                guard !deadline.expired else { break }
                (screen, reading) = try await read(lastClick == nil ? "re-read" : "after click")
            }
            let missing = reading.mode != .chatGPT ? "ChatGPT 모드"
                : reading.workTab && reading.chatToggle == nil && ChatGPTScreen.newChatControl(screen) == nil ? "'Chat' 탭 표시나 사이드바의 '새 채팅'"
                : ChatGPTScreen.newChatControl(screen) == nil && newChatClicks == 0 ? "사이드바의 '새 채팅'" : "빈 새 대화 화면(인사말과 빈 입력창)"
            let missingEnglish = reading.mode != .chatGPT ? "ChatGPT mode"
                : reading.workTab && reading.chatToggle == nil && ChatGPTScreen.newChatControl(screen) == nil ? "the 'Chat' tab label or the sidebar's 'New chat'"
                : ChatGPTScreen.newChatControl(screen) == nil && newChatClicks == 0 ? "the sidebar's 'New chat'" : "a blank new chat (greeting and empty composer)"
            throw note("ChatGPT 모드에서 \(missing)을(를) 읽지 못해 \(Int(chatGPTBudget))초 안에 새 대화를 확인하지 못했어요 (\(reading.mode.rawValue)\(reading.workTab ? ", Work 탭" : ""): \(reading.markers.joined(separator: ", "))). 메뉴의 파일 > 새 채팅은 Work 스레드를 열어 쓰지 않았어요.\(newChatClicks > 0 ? " Codex 스레드가 열렸을 수 있어요." : "")",
                       "In ChatGPT mode, \(missingEnglish) was not read, so no new chat was confirmed within \(Int(chatGPTBudget)) s (\(reading.mode.rawValue)\(reading.workTab ? ", Work tab" : ""): \(reading.markers.joined(separator: ", "))); File > New Chat opens a Work thread and was not used.\(newChatClicks > 0 ? " A Codex thread may have opened." : "")")
        }
        var (screen, reading) = try await read("read")
        try step()
        if surface == .chat, ChatGPTScreen.isBlankChat(screen), try await confirmFront() {
            trace.add("evidence", "already-empty-new-chat")
            trace.add("done", "regular ChatGPT already shows a blank composer under its empty-state greeting")
            return .done(line)
        }
        let before: FastWindowState
        if let explicit, surface == .chat {
            before = await driver.windowState(pid: pid, content: true)
            try await checkDialog(pid: pid, name: "ChatGPT", english: english, stopped: stopped)
            try step()
            try checkLease()
            let accepted = await driver.press(explicit, pid: pid)
            touchLease()
            guard accepted else { throw note("ChatGPT의 '\(explicit.title)' 메뉴를 눌렀지만 앱이 받지 않았어요.", "ChatGPT did not accept '\(explicit.title)'.") }
            trace.add("menu", explicit.path.joined(separator: " > "))
        } else {
            if reading.mode != .chatGPT {
                guard let switcher = reading.switcher, reading.mode == .codex else {
                    throw note("ChatGPT 창 왼쪽 위에서 Codex/ChatGPT 모드 표시를 읽지 못해 아무것도 누르지 않았어요 (\(reading.mode.rawValue)).",
                               "Could not read the Codex/ChatGPT mode label at the top left of the ChatGPT window, so nothing was pressed.")
                }
                try await click(switcher, "Codex")
                var entry: CGRect?
                let popupEnd = deadline.capped(at: .milliseconds(1500))
                repeat {
                    try await Task.sleep(for: .milliseconds(150))
                    (screen, _) = try await read("popup read")
                    entry = ChatGPTScreen.chatGPTEntry(screen, switcher: switcher)
                } while entry == nil && !popupEnd.expired
                guard let entry else {
                    throw note("Codex 모드 전환 메뉴를 열었지만 'ChatGPT' 항목을 읽지 못했어요. 메뉴가 열린 채일 수 있어요.",
                               "Opened the Codex mode menu but could not read a 'ChatGPT' entry; the menu may still be open.")
                }
                try await click(entry, "ChatGPT")
                try await Task.sleep(for: .milliseconds(500))
                (screen, reading) = try await reread("after switch", until: switchEnd) {
                    $0.mode == .chatGPT && ($0.proven || $0.workTab)
                }
                guard reading.mode == .chatGPT else {
                    throw note("모드 메뉴에서 ChatGPT를 눌렀지만 창이 아직 ChatGPT 모드로 읽히지 않아요 (\(reading.markers.joined(separator: ", "))).",
                               "Clicked ChatGPT in the mode menu but the window does not read as ChatGPT mode yet (\(reading.markers.joined(separator: ", "))).")
                }
            }
            if surface == .chat {
                return try await chatStartLoop(screen: screen, reading: reading)
            }
            if reading.workTab {
                guard let chatTab = reading.chatToggle else {
                    throw note("ChatGPT 창이 Work 탭인데 'Chat' 탭 표시를 읽지 못해 더 누르지 않았어요.", "The ChatGPT window is on its Work tab and the 'Chat' tab label was not read; nothing more was pressed.")
                }
                try await click(chatTab, "Chat")
                try await Task.sleep(for: .milliseconds(400))
                (screen, reading) = try await reread("after Chat tab", until: deadline.capped(at: .seconds(3))) { $0.proven }
                guard reading.proven else {
                    throw note("'Chat' 탭을 눌렀지만 창이 일반 ChatGPT 대화로 읽히지 않아요 (\(reading.markers.joined(separator: ", "))).",
                               "Clicked the 'Chat' tab but the window does not read as a regular ChatGPT chat (\(reading.markers.joined(separator: ", "))).")
                }
            }
            before = await driver.windowState(pid: pid, content: true)
            try await checkDialog(pid: pid, name: "ChatGPT", english: english, stopped: stopped)
            try step()
            guard let explicit else { throw note("ChatGPT 모드에서 새 창 메뉴를 실행하지 못했어요.", "Could not open a new window in ChatGPT mode.") }
            try checkLease()
            let accepted = await driver.press(explicit, pid: pid)
            touchLease()
            guard accepted else {
                throw note("ChatGPT 모드에서 새 창 메뉴를 실행하지 못했어요.", "Could not open a new window in ChatGPT mode.")
            }
            trace.add("menu", explicit.path.joined(separator: " > "))
        }
        repeat {
            try await Task.sleep(for: .milliseconds(400))
            try check(stopped)
            guard let text = await driver.windowText(pid: pid) else { continue }
            try check(stopped)
            reading = ChatGPTScreen.read(text)
            trace.add("proof read", "mode=\(reading.mode.rawValue) proven=\(reading.proven) markers=\(reading.markers)", lines: text.lines)
            if let dialog = reading.blocked {
                throw note("ChatGPT 창에 확인 창이 떠 있어서('\(dialog.prefix(40))') 새 대화를 확인할 수 없어요.",
                           "A confirmation is open over ChatGPT ('\(dialog.prefix(40))'); the new chat cannot be confirmed.")
            }
            try await checkDialog(pid: pid, name: "ChatGPT", english: english, stopped: stopped)
            let after = await driver.windowState(pid: pid, content: true)
            try check(stopped)
            let created = surface == .window ? !after.windows.subtracting(before.windows).isEmpty
                : ChatGPTScreen.isBlankChat(text)
            if reading.proven, after.frontmost, created {
                trace.add("evidence", surface == .window ? "new-window" : "blank-new-chat")
                trace.add("done")
                return .done(line)
            }
        } while !deadline.expired
        throw note("새 \(Self.noun(surface, english: false)) 동작 뒤 변화를 확인하지 못했거나 일반 ChatGPT 대화로 확인되지 않았어요 (\(reading.mode.rawValue): \(reading.markers.joined(separator: ", "))). Codex 스레드가 열렸을 수 있어요.",
                   "Could not confirm a new \(Self.noun(surface, english: true)) in regular ChatGPT mode (\(reading.mode.rawValue): \(reading.markers.joined(separator: ", "))); a Codex thread may have opened.")
    }

    static func point(_ rect: CGRect) -> String { "(\(Int(rect.midX)), \(Int(rect.midY)))" }

    static func titles(app: FastIntentApp, surface: FastIntentSurface, combined: Bool = false) -> [String] {
        switch (app, surface) {
        case (.chatGPT, .chat) where combined: ["새 ChatGPT 채팅", "New ChatGPT chat", "New ChatGPT Chat"]
        case (.chatGPT, .chat): ["새 채팅", "New Chat", "새 대화", "New Conversation"]
        case (.claudeCode, .chat): ["새 Code 세션", "New Code Session", "새 Claude Code 세션", "New Claude Code Session"]
        case (.messages, .chat): ["새로운 메시지", "새 메시지", "New Message"]
        case (_, .chat): ["새 채팅", "New Chat", "새 대화", "New Conversation"]
        case (_, .window): ["새 윈도우", "새로운 윈도우", "새 창", "New Window"]
        case (_, .tab): ["새 탭", "New Tab"]
        case (_, .document): ["새로운 문서", "새 문서", "New Document", "New"]
        case (_, .note): ["새로운 메모", "새 메모", "New Note"]
        }
    }

    static func missingNote(_ items: [FastMenuItem], app: FastIntentApp, surface: FastIntentSurface, english: Bool) -> String {
        let name = app.title
        if items.isEmpty {
            return english ? "\(name) is open, but its menu bar could not be read, so nothing was pressed."
                           : "\(name)\(josa(app, "은", "는")) 열었지만 메뉴 막대를 읽지 못해 아무것도 누르지 않았어요."
        }
        let looked = titles(app: app, surface: surface).prefix(2).map { "'\($0)'" }.joined(separator: english ? " or " : "·")
        return english ? "\(name) is open, but no enabled \(looked) menu item was found." : "\(name)\(josa(app, "은", "는")) 열었지만 \(looked) 메뉴 항목을 찾지 못했어요."
    }

    static func normalizeTitle(_ title: String) -> String {
        title.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func choose(_ items: [FastMenuItem], app: FastIntentApp, surface: FastIntentSurface, combined: Bool = false) -> FastMenuItem? {
        let wanted = titles(app: app, surface: surface, combined: combined).map(normalizeTitle)
        let candidates = items.filter { item in
            let title = normalizeTitle(item.title)
            guard item.enabled, wanted.contains(title) else { return false }
            if title == "new", !["file", "파일"].contains(normalizeTitle(item.path.first ?? "")) { return false }
            if app != .codex, item.path.dropLast().contains(where: { normalizeTitle($0).contains("codex") || $0.contains("코덱스") }) { return false }
            return !ComputerControl.sendWords.contains { title.contains($0) }
        }
        return candidates.min { a, b in
            let rankA = wanted.firstIndex(of: normalizeTitle(a.title)) ?? .max, rankB = wanted.firstIndex(of: normalizeTitle(b.title)) ?? .max
            if rankA != rankB { return rankA < rankB }
            if a.path.count != b.path.count { return a.path.count < b.path.count }
            return (a.menuIndex, a.id) < (b.menuIndex, b.id)
        }
    }

    private func media(_ command: MediaCommand, app: FastIntentApp?, english: Bool, stopped: @Sendable () -> Bool) async throws -> FastIntentOutcome {
        if let app {
            try check(stopped)
            let pid = try await driver.open(app).pid
            let deadline = Deadline(seconds: 4)
            while !deadline.expired, !(await driver.windowState(pid: pid, content: false).frontmost) {
                try check(stopped)
                try await Task.sleep(for: poll)
            }
            try await Task.sleep(for: .milliseconds(600))
        }
        try check(stopped)
        switch command {
        case .play, .pause, .next, .previous:
            if command != .play, app == nil, await driver.runningPlayers().isEmpty {
                throw FastIntentFailure(english ? "No music player (Music, Spotify, …) is running, so no media key was pressed; it would have started Music."
                                                : "음악·Spotify 같은 재생 앱이 실행 중이 아니어서 미디어 키를 누르지 않았어요. 누르면 음악 앱이 켜져요.")
            }
            try check(stopped)
            try await driver.mediaKey(command)
            return .done(Self.mediaLine(command, app: app, english: english))
        case .volumeUp, .volumeDown:
            guard let current = await driver.volume() else {
                throw FastIntentFailure(english ? "Could not read the output volume." : "출력 볼륨을 읽지 못했어요.")
            }
            try check(stopped)
            let up = command == .volumeUp
            let target = min(1, max(0, (current + (up ? 0.1 : -0.1)) * 100).rounded() / 100)
            guard await driver.setVolume(target), let now = await driver.volume() else {
                throw FastIntentFailure(english ? "Could not change the output volume." : "출력 볼륨을 바꾸지 못했어요.")
            }
            let moved = up ? now > current + 0.001 : now < current - 0.001
            let atEnd = up ? now >= 0.99 : now <= 0.01
            guard moved || atEnd || abs(now - target) < 0.07 else {
                throw FastIntentFailure(english ? "Could not change the output volume." : "출력 볼륨을 바꾸지 못했어요.")
            }
            try check(stopped)
            if up, await driver.isMuted() == true {
                try check(stopped)
                _ = await driver.setMuted(false)
            }
            let percent = Int((now * 100).rounded())
            return .done(english ? "Volume \(up ? "up" : "down") to \(percent)%." : "볼륨을 \(percent)%로 \(up ? "올렸어요" : "낮췄어요").")
        case .mute, .unmute:
            let wanted = command == .mute
            guard await driver.setMuted(wanted), await driver.isMuted() == wanted else {
                throw FastIntentFailure(english ? "Could not change mute." : "음소거를 바꾸지 못했어요.")
            }
            return .done(wanted ? (english ? "Muted." : "음소거했어요.") : (english ? "Unmuted." : "음소거를 풀었어요."))
        }
    }

    static func noun(_ surface: FastIntentSurface, english: Bool) -> String {
        switch surface {
        case .chat: english ? "chat" : "대화"
        case .window: english ? "window" : "창"
        case .tab: english ? "tab" : "탭"
        case .document: english ? "document" : "문서"
        case .note: english ? "note" : "메모"
        }
    }

    public static func doneLine(_ app: FastIntentApp, _ surface: FastIntentSurface, english: Bool) -> String {
        english ? "Opened a new \(noun(surface, english: true)) in \(app.rawValue)." : "\(app.title) 새 \(noun(surface, english: false)) 열었어요."
    }

    static func mediaLine(_ command: MediaCommand, app: FastIntentApp?, english: Bool) -> String {
        let player = app.map { english ? "Opened \($0.rawValue) and " : "\($0.title)\(josa($0, "을", "를")) 열고 " } ?? ""
        switch command {
        case .play: return player + (english ? (app == nil ? "Pressed play." : "pressed play.") : "재생 키를 눌렀어요.")
        case .pause: return english ? "Pressed pause." : "일시정지 키를 눌렀어요."
        case .next: return english ? "Skipped to the next track." : "다음 곡으로 넘겼어요."
        case .previous: return english ? "Went back to the previous track." : "이전 곡으로 돌렸어요."
        default: return ""
        }
    }

    static func josa(_ app: FastIntentApp, _ withFinal: String, _ withoutFinal: String) -> String {
        [.chrome, .music].contains(app) ? withFinal : withoutFinal
    }

    static func nounJosa(_ surface: FastIntentSurface, _ withFinal: String, _ withoutFinal: String) -> String {
        [.window, .tab].contains(surface) ? withFinal : withoutFinal
    }
}
