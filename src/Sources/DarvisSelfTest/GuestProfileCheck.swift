import Foundation
import DarvisCore
import DarvisHost

private let estateMachines = [
    Machine(id: "models", name: "Models", sshHost: "models", roles: [.localModel], home: "/Users/me", pythonBin: "/Users/me/.venvs/mlx/bin"),
    Machine(id: "memory", name: "Memory", sshHost: "memory", roles: [.memoryServer]),
]

extension SelfTest {
    static func guestProfileCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-guest-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            DarvisProfile.setGuestForTesting(nil)
        }
        try profileIdentityCheck()
        try await noEstateCheck(root: root)
        try autoPickCheck()
        try await guestFallbackCheck()
        try locatorCheck()
        try guestModelSelectionCheck()
        try await shellPathCheck()
        try chromeAndPromptCheck(root: root)
        try onboardingSupportCheck(root: root)
        try await guestChainCheck()
        print("DARVIS_GUEST_PROFILE_OK")
    }

    private static func profileIdentityCheck() throws {
        DarvisProfile.setGuestForTesting(false)
        try require(!DarvisProfile.isGuest && DarvisProfile.supportFolderName == "Darvis"
            && DarvisProfile.keychainService("app.darvis.pairing.v1") == "app.darvis.pairing.v1",
            "Alex's build keeps its folder and Keychain service names")
        try require(DasksPassphraseStore.service == "app.darvis.dasks", "Alex's build keeps the board passphrase item's service name")
        DarvisProfile.setGuestForTesting(true)
        try require(DasksPassphraseStore.service == "app.darvis.guest.dasks", "a guest build names its own board passphrase item")
        try require(DarvisProfile.isGuest && DarvisProfile.supportFolderName == "Darvis Guest"
            && DarvisProfile.supportDirectory.path.hasSuffix("Library/Application Support/Darvis Guest")
            && DarvisProfile.keychainService("app.darvis.pairing.v1") == "app.darvis.guest.pairing.v1"
            && DarvisProfile.keychainService("app.darvis.cloud-voice") == "app.darvis.guest.cloud-voice",
            "a guest build uses its own Application Support folder and Keychain services")
        DarvisProfile.setGuestForTesting(nil)
        try require(!DarvisProfile.isGuest, "a self-test binary without the Info.plist key is not a guest")
    }

    private static func noEstateCheck(root: URL) async throws {
        let launched = CommandRecorder()
        let fake: ChildProcess.Run = { command, _ in await launched.add(command); return (0, "") }

        DarvisProfile.setGuestForTesting(false)
        let alex = EstateServices.make(guest: false, directory: root.appendingPathComponent("alex"), run: fake,
                                       machines: estateMachines)
        try require(alex.proposer != nil && alex.search != nil && alex.hotSet != nil && alex.work != nil && alex.hasStudio,
                    "Alex's build keeps its estate services")
        let alexTools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("alex")), proposer: alex.proposer,
                                           estateRecall: { await alex.recall($0) })
        _ = try await alexTools.perform(.remember("대조용 사실"))
        _ = try await alexTools.perform(.recall("대조용"))
        for _ in 0..<50 where await launched.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        let controlCount = await launched.count, controlExecutables = await launched.executables
        try require(controlCount >= 2 && controlExecutables.contains("/usr/bin/ssh"),
                    "control: Alex's build sends remember/recall to the estate runner (ssh eve)")

        DarvisProfile.setGuestForTesting(true)
        await launched.reset()
        let directory = root.appendingPathComponent("guest")
        let estate = EstateServices.make(guest: DarvisProfile.isGuest, directory: directory, run: fake)
        try require(estate.proposer == nil && estate.search == nil && estate.hotSet == nil && estate.work == nil && !estate.hasStudio,
                    "a guest build makes no estate services (no hot set, proposer, eve search, one-memory, Studio)")
        let memory = ConversationMemory(directory: directory)
        estate.start(memory: memory)
        let tools = ConversationTools(memory: memory, proposer: estate.proposer, estateRecall: { await estate.recall($0) },
                                      workRecall: { await estate.workRecall($0) })
        let engines: [ModelPreferences.Conversation: GuestConversation.Engine] = [.gpt: { onDelta in
            let stored = try await tools.perform(.remember("내 고양이 이름은 나비"))
            let recalled = try await tools.perform(.recall("고양이"))
            await onDelta("답")
            return stored + "\n" + recalled
        }]
        let answer = try await GuestConversation.respond(order: [.gpt], engines: engines,
                                                         availability: .init(codexInstalled: true, codexLoggedIn: true), onDelta: { _ in })
        try require(answer.contains("기억했어요") && answer.contains("나비"), "remember and recall work locally in a guest build")
        let forgot = try await tools.perform(.forget("고양이"))
        let remaining = await memory.snapshot().facts
        try require(!forgot.isEmpty && remaining.isEmpty, "forget works locally in a guest build")
        try await Task.sleep(for: .milliseconds(200))
        let guestCount = await launched.count
        try require(guestCount == 0, "no estate command runs during guest setup and a conversation turn")

        let before = DarvisProfile.blockedEstateCalls.count
        let hits = await EstateMemorySearch().search("고양이")
        let workHits = await OneMemorySearch().search("고양이")
        let hot = await EstateHotSetSync().fetch()
        await EstateMemoryProposer().propose(MemoryProposal(kind: .remember, fact: .init(id: UUID(), text: "직접 호출", createdAt: Date())))
        var ds4Failed = false
        do { for try await _ in RemoteDS4Transport().lines(body: Data("{}".utf8)) {} } catch { ds4Failed = true }
        try await Task.sleep(for: .milliseconds(200))
        let blocked = DarvisProfile.blockedEstateCalls.dropFirst(before)
        try require(hits.isEmpty && workHits.isEmpty && hot == nil && (ds4Failed || MachineRegistry.machine(for: .localModel) != nil),
                    "eve search, one-memory, hot set and (without a machine) DS4 return nothing in guest")
        try require(blocked.filter { $0.hasPrefix("estate:") }.count == 4 && blocked.filter { $0 == "estate:ssh" }.count >= 3
                    && !blocked.contains("ds4"), "every direct estate transport was refused by the guest gate: \(Array(blocked))")
        print("PASS: guest setup and turn made 0 estate calls; direct transports refused: \(Array(blocked))")
    }

    private static func autoPickCheck() throws {
        let suite = "darvis-guest-check-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("defaults suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        func prefs(_ a: AgentAvailability, guest: Bool = true) -> ModelPreferences { ModelPreferences(defaults: defaults, availability: a, guest: guest) }
        let codexOnly = AgentAvailability(codexInstalled: true, codexLoggedIn: true)
        let claudeOnly = AgentAvailability(claudeInstalled: true, claudeLoggedIn: true)
        let both = AgentAvailability(codexInstalled: true, claudeInstalled: true, codexLoggedIn: true, claudeLoggedIn: true)
        let neither = AgentAvailability()
        let codexLoggedOut = AgentAvailability(codexInstalled: true, claudeInstalled: true, codexLoggedIn: false, claudeLoggedIn: true)
        let unchecked = AgentAvailability(codexInstalled: true, claudeInstalled: true)

        var p = prefs(codexOnly)
        try require(p.conversation == .gpt && p.conversationOrder == [.gpt] && p.coding == .codex && p.speech == .mac, "codex only → GPT, Codex, Mac speech")
        p = prefs(claudeOnly)
        try require(p.conversation == .claude && p.conversationOrder == [.claude] && p.coding == .claude, "claude only → Claude, Claude Code")
        p = prefs(both)
        try require(p.conversation == .gpt && p.conversationOrder == [.gpt, .claude] && p.coding == .codex, "both → GPT first, Claude as fallback")
        p = prefs(neither)
        try require(p.conversationOrder.isEmpty && GuestConversation.unavailableMessage(neither) == GuestConversation.installHint,
                    "neither → no engine, the install message")
        p = prefs(codexLoggedOut)
        try require(p.conversation == .claude && p.conversationOrder == [.claude, .gpt] && p.coding == .claude,
                    "Codex logged out, Claude logged in → Claude first")
        p = prefs(unchecked)
        try require(p.conversation == .gpt && p.conversationOrder == [.gpt, .claude], "logins not checked yet → GPT first")

        defaults.set("claude", forKey: ModelPreferences.conversationKey)
        defaults.set("studio", forKey: ModelPreferences.speechKey)
        p = prefs(both)
        try require(p.conversation == .claude && p.conversationOrder == [.claude, .gpt] && p.speech == .mac,
                    "a chosen Claude goes first; a stored Studio Whisper choice still listens on the Mac")
        p = prefs(codexOnly)
        try require(p.conversation == .gpt && p.conversationOrder == [.gpt], "a chosen Claude that is not installed gives way to Codex")
        defaults.set("local", forKey: ModelPreferences.conversationKey)
        defaults.set("codex", forKey: ModelPreferences.codingKey)
        p = prefs(claudeOnly)
        try require(p.conversation == .claude && p.coding == .claude, "Studio local model and a missing Codex give way to Claude")

        defaults.removeObject(forKey: ModelPreferences.conversationKey)
        defaults.removeObject(forKey: ModelPreferences.codingKey)
        defaults.removeObject(forKey: ModelPreferences.speechKey)
        MachineRegistry.save(estateMachines, to: defaults)
        p = prefs(claudeOnly, guest: false)
        try require(p.conversation == .gpt && p.coding == .codex && p.speech == .remote && p.conversationOrder == [.gpt],
                    "Alex's build keeps GPT / Codex / Studio Whisper defaults")
        DarvisProfile.setGuestForTesting(true)
        try require(ModelPreferences.conversationChoices == [.gpt, .claude] && ModelPreferences.speechChoices == [.mac],
                    "guest Settings offer no Studio choices")
        DarvisProfile.setGuestForTesting(false)
        try require(ModelPreferences.conversationChoices == ModelPreferences.Conversation.allCases, "Alex's Settings keep every choice")
        print("PASS: auto-pick matrix (codex only / claude only / both / neither / logged out)")
    }

    private static func guestFallbackCheck() async throws {
        struct Synthetic: Error {}
        let loggedIn = AgentAvailability(codexInstalled: true, claudeInstalled: true, codexLoggedIn: true, claudeLoggedIn: true)
        let failing: GuestConversation.Engine = { _ in throw Synthetic() }
        let answering: (String) -> GuestConversation.Engine = { name in { onDelta in await onDelta(name); return name } }

        var answer = try await GuestConversation.respond(order: [.gpt, .claude], engines: [.gpt: failing, .claude: answering("claude")],
                                                         availability: loggedIn, onDelta: { _ in })
        try require(answer == "claude", "codex failing before any text → Claude answers")
        answer = try await GuestConversation.respond(order: [.claude, .gpt], engines: [.claude: failing, .gpt: answering("gpt")],
                                                     availability: loggedIn, onDelta: { _ in })
        try require(answer == "gpt", "claude failing before any text → GPT answers")
        answer = try await GuestConversation.respond(order: [.gpt, .claude], engines: [.claude: answering("claude")],
                                                     availability: loggedIn, onDelta: { _ in })
        try require(answer == "claude", "an engine whose CLI was not found is skipped")
        do {
            _ = try await GuestConversation.respond(order: [.gpt, .claude], engines: [
                .gpt: { onDelta in await onDelta("절반"); throw Synthetic() }, .claude: answering("claude")],
                availability: loggedIn, onDelta: { _ in })
            throw CheckError.failed("second answer after the first engine spoke")
        } catch is Synthetic {}
        do {
            _ = try await GuestConversation.respond(order: [], engines: [:], availability: .init(), onDelta: { _ in })
            throw CheckError.failed("answered without any engine")
        } catch DarvisError.unsupported(let message) {
            try require(message == GuestConversation.installHint && message.contains("ChatGPT") && message.contains("Claude Code"),
                        "no engine → one Korean install message")
        }
        do {
            _ = try await GuestConversation.respond(order: [.gpt, .claude], engines: [.gpt: failing, .claude: failing],
                                                    availability: .init(codexInstalled: true, claudeInstalled: true, codexLoggedIn: false, claudeLoggedIn: false),
                                                    onDelta: { _ in })
            throw CheckError.failed("answered with both failing")
        } catch DarvisError.unsupported(let message) {
            try require(message == GuestConversation.loginHint, "both failing and neither logged in → the login message")
        }
        do {
            _ = try await GuestConversation.respond(order: [.gpt, .claude], engines: [.gpt: failing, .claude: failing],
                                                    availability: loggedIn, onDelta: { _ in })
            throw CheckError.failed("answered with both failing")
        } catch is Synthetic {}
        print("PASS: fallback codex→claude and claude→codex, install and login messages")
    }

    private static func locatorCheck() throws {
        let home = URL(fileURLWithPath: "/Users/friend")
        let bundled = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
        var found = AgentExecutables.locate(.codex, home: home, isExecutable: { $0 == bundled })
        try require(found?.path == bundled, "the ChatGPT app's bundled codex is found")
        found = AgentExecutables.locate(.codex, home: home, isExecutable: { $0 == bundled || $0 == "/opt/homebrew/bin/codex" })
        try require(found?.path == bundled, "the native bundled codex wins over an npm script")
        found = AgentExecutables.locate(.claude, home: home, isExecutable: { $0 == "/Users/friend/.claude/local/claude" })
        try require(found?.path == "/Users/friend/.claude/local/claude", "an older ~/.claude/local install is found")
        found = AgentExecutables.locate(.claude, home: home, searchPath: ["/Users/friend/.nvm/versions/node/v22/bin", "relative"],
                                        isExecutable: { $0 == "/Users/friend/.nvm/versions/node/v22/bin/claude" })
        try require(found?.path == "/Users/friend/.nvm/versions/node/v22/bin/claude", "a CLI only on the login-shell PATH is found")
        try require(AgentExecutables.locate(.claude, home: home, isExecutable: { _ in false }) == nil, "nothing installed → nil")
        print("PASS: CLI locator")
    }

    private static func guestModelSelectionCheck() throws {
        let models: [[String: Any]] = [
            ["id": "gpt-5.5", "isDefault": true, "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]]],
            ["id": "gpt-5.5-mini", "supportedReasoningEfforts": [["reasoningEffort": "low"]]]]
        DarvisProfile.setGuestForTesting(false)
        try require(ConversationPrompting.selectModel(models, effort: "low") == nil, "Alex's build still requires a ChatGPT model")
        DarvisProfile.setGuestForTesting(true)
        try require(ConversationPrompting.selectModel(models, effort: "low") == "gpt-5.5", "a guest without ChatGPT uses the account's default model")
        try require(ConversationPrompting.selectModel(models, effort: "max") == nil, "selectModel alone finds no model at max")
        let luna: [[String: Any]] = models + [["id": "gpt-6-luna", "supportedReasoningEfforts": [["reasoningEffort": "low"]]]]
        try require(ConversationPrompting.selectModel(luna, effort: "low") == "gpt-6-luna", "a guest with ChatGPT still uses ChatGPT")
        var picked = CodexConversationServer.selectModelAndEffort(models, effort: "max", guest: true)
        try require(picked?.model == "gpt-5.5" && picked?.effort == "high", "guest max → high on the default model")
        picked = CodexConversationServer.selectModelAndEffort(models, effort: "medium", guest: true)
        try require(picked?.model == "gpt-5.5" && picked?.effort == "low", "guest medium → low")
        let lowOnlyDefault: [[String: Any]] = [["id": "plan-default", "isDefault": true, "defaultReasoningEffort": "minimal",
                                                "supportedReasoningEfforts": [["reasoningEffort": "minimal"]]]]
        picked = CodexConversationServer.selectModelAndEffort(lowOnlyDefault, effort: "low", guest: true)
        try require(picked?.model == "plan-default" && picked?.effort == "minimal", "guest: nothing at or below → stepped to minimal")
        let noEfforts: [[String: Any]] = [["id": "plain", "isDefault": true, "defaultReasoningEffort": "medium"]]
        picked = CodexConversationServer.selectModelAndEffort(noEfforts, effort: "max", guest: true)
        try require(picked?.model == "plain" && picked?.effort == "medium", "guest: the account's default model at its default effort")
        try require(CodexConversationServer.selectModelAndEffort(models, effort: "max", guest: false) == nil,
                    "Alex's build never steps down")
        DarvisProfile.setGuestForTesting(nil)
        print("PASS: guest Codex model selection")
    }
}

extension SelfTest {
    fileprivate static func shellPathCheck() async throws {
        let noisy = "Welcome!\n__B__/a/bin:/opt/homebrew/bin:relative__E__\nbye __B__ignored"
        try require(AgentExecutables.parseMarkedPath(noisy, begin: "__B__", end: "__E__") == ["/a/bin", "/opt/homebrew/bin"],
                    "only the text between the markers is read; rc noise and relative entries are dropped")
        try require(AgentExecutables.parseMarkedPath("no markers", begin: "__B__", end: "__E__").isEmpty, "no markers → no PATH")
        let home = URL(fileURLWithPath: "/Users/friend")
        let folders = AgentExecutables.nodeBinFolders(home: home) { path in
            path.hasSuffix(".nvm/versions/node") ? ["v20.1.0", "v22.3.0"] : path.hasSuffix(".local/share/fnm/node-versions") ? ["v22.0.0"] : []
        }
        try require(folders.contains("/Users/friend/.nvm/versions/node/v22.3.0/bin")
                    && folders.contains("/Users/friend/.local/share/fnm/node-versions/v22.0.0/installation/bin")
                    && folders.contains("/Users/friend/.volta/bin") && folders.contains("/Users/friend/.bun/bin"),
                    "nvm, fnm, volta and bun bin folders are looked at")
        let found = AgentExecutables.locate(.codex, home: home, isExecutable: { $0 == "/Users/friend/.volta/bin/codex" })
        try require(found?.path == "/Users/friend/.volta/bin/codex", "a CLI in a version-manager folder is found without the shell PATH")
        let fixed = "/Users/x/.local/bin:/opt/homebrew/bin:/usr/bin:/bin"
        try require(AgentExecutables.childPath(fixed, guest: false, current: "/nvm/bin:/usr/bin") == fixed,
                    "Alex's build: codex keeps exactly the fixed PATH")
        try require(AgentExecutables.childPath(fixed, guest: true, current: "/nvm/bin:/usr/bin")
                    == "/nvm/bin:/usr/bin:/Users/x/.local/bin:/opt/homebrew/bin:/bin", "guest: the merged PATH reaches codex (node found)")
        let started = Date()
        let real = await AgentExecutables.loginShellPath(timeout: 3)
        try require(Date().timeIntervalSince(started) < 6 && real.allSatisfy { $0.hasPrefix("/") },
                    "the real interactive login shell probe answers within the limit (\(real.count) folders)")
        let hungStart = Date()
        let hung = await AgentExecutables.boundedRun(shell: "/bin/sh",
            arguments: ["-c", "trap '' TERM; printf early; (sleep 30) & sleep 30"], timeout: 1)
        let hungTime = Date().timeIntervalSince(hungStart)
        try require(hungTime < 3 && hung == "early", "a hung shell is killed and returns within the limit (\(hungTime)s, \"\(hung)\")")
        let survivor = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-job-\(UUID().uuidString)")
        _ = await AgentExecutables.boundedRun(shell: "/bin/bash",
            arguments: ["--noprofile", "--norc", "-i", "-c", "(sleep 2; touch '\(survivor.path)') & wait"], timeout: 1)
        try? await Task.sleep(for: .seconds(2.5))
        try require(!FileManager.default.fileExists(atPath: survivor.path), "a job in its own process group ends with the probe")
        let acceptLog = ProcessLog(directory: FileManager.default.temporaryDirectory, name: "accept-check")
        final class Flag: @unchecked Sendable { var value = false }
        let silent = Flag(), working = Flag()
        for try await _ in ClaudeConversation.lines(executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf '{\\\"type\\\":\\\"system\\\"}\\n'; exit 1"], input: "hello",
            directory: FileManager.default.temporaryDirectory, timeout: 5, log: acceptLog, onAccepted: { silent.value = true }) {}
        try require(!silent.value, "Claude: a process that never works on the input is not accepted")
        for try await _ in ClaudeConversation.lines(executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "cat >/dev/null; printf '{\\\"type\\\":\\\"system\\\"}\\n{\\\"type\\\":\\\"result\\\",\\\"result\\\":\\\"ok\\\"}\\n'"],
            input: "hello", directory: FileManager.default.temporaryDirectory, timeout: 5, log: acceptLog,
            onAccepted: { working.value = true }) {}
        try require(working.value, "Claude: the first result event marks the input accepted")
        let quick = await AgentExecutables.boundedRun(shell: "/bin/sh", arguments: ["-c", "printf ok"], timeout: 3)
        try require(quick == "ok", "a quick shell returns its output (\"\(quick)\")")
        print("PASS: login-shell PATH, version-manager folders, child PATH")
    }

    fileprivate static func chromeAndPromptCheck(root: URL) throws {
        let folder = root.appendingPathComponent("chrome", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent("app.darvis.chrome.json")
        let id = "nhipfbdgiikjlapcdeeamegggdpcepde"
        let alexs = try ChromeRegistration.manifestData(bridgePath: "/Applications/Darvis.app/Contents/MacOS/darvis-chrome-bridge", extensionID: id)
        try alexs.write(to: destination)
        let guestBridge = "/Applications/Darvis Guest.app/Contents/MacOS/darvis-chrome-bridge"
        do {
            _ = try ChromeRegistration.register(extensionID: id, bridgePath: guestBridge, destination: destination,
                                                backupDirectory: folder.appendingPathComponent("backups"), keepOtherApp: true)
            throw CheckError.failed("guest replaced another Darvis's Chrome registration")
        } catch ChromeRegistration.Failure.otherApp(let path) {
            try require(path == "/Applications/Darvis.app/Contents/MacOS/darvis-chrome-bridge" && (try Data(contentsOf: destination)) == alexs,
                        "guest refuses to replace Alex's Chrome registration and leaves the file unchanged")
        }
        let outcome = try ChromeRegistration.register(extensionID: id, bridgePath: guestBridge, destination: destination,
                                                      backupDirectory: folder.appendingPathComponent("backups"), keepOtherApp: false)
        if case .registered = outcome {} else { throw CheckError.failed("Alex's build no longer re-registers") }
        try require(ChromeRegistration.registeredBridgePath(in: try Data(contentsOf: destination)) == guestBridge,
                    "Alex's build keeps replacing (with a backup) as before")
        try FileManager.default.removeItem(at: destination)
        let fresh = try ChromeRegistration.register(extensionID: id, bridgePath: guestBridge, destination: destination,
                                                    backupDirectory: folder.appendingPathComponent("backups"), keepOtherApp: true)
        if case .registered = fresh {} else { throw CheckError.failed("guest could not register on a Mac without Darvis") }
        print("PASS: guest registers Chrome only where no other Darvis is registered")

        DarvisProfile.setGuestForTesting(true)
        let guestPrompt = ConversationPrompting.instructions
        DarvisProfile.setGuestForTesting(false)
        let alexPrompt = ConversationPrompting.instructions
        DarvisProfile.setGuestForTesting(nil)
        try require(!guestPrompt.contains("Alex") && !guestPrompt.contains("알렉스") && guestPrompt.contains("민준"),
                    "guest conversation instructions name no Alex")
        try require(alexPrompt.contains("내 이름은 알렉스야 → 기억했어요, Alex."), "Alex's instructions keep his example")
        try require(!EstateLiterals.compiledForGuest && MachineMigration.legacyMachines.isEmpty,
                    "this self-test binary is the default compile with no built-in machines")
    }
}

extension SelfTest {
    fileprivate static func onboardingSupportCheck(root: URL) throws {
        try require(TalkShortcut.Role.voice.standard.spoken == "Ctrl + Option" && TalkShortcut.Role.point.standard.spoken == "Ctrl + Shift",
                    "default holds read as Ctrl + Option / Ctrl + Shift")
        try require(TalkShortcut.legacyLetter.spoken == "Ctrl + Option + D"
                    && TalkShortcut(keyCode: 49, modifiers: TalkShortcut.command | TalkShortcut.shift, key: "Space").spoken == "Shift + Command + Space",
                    "a changed shortcut reads in words, never ⌃⌥⇧⌘")
        let slots = GuestEngineSlots()
        var made = (codex: 0, claude: 0)
        slots.configure(makeCodex: { made.codex += 1; return CodexConversationServer(executable: $0) },
                        makeClaude: { made.claude += 1; return ClaudeConversation(executable: $0, tools: .init(),
                                                                                  workingDirectory: root.appendingPathComponent("claude-slot"),
                                                                                  logDirectory: root) })
        let home = URL(fileURLWithPath: "/Users/friend")
        var installed: Set<String> = []
        AgentAvailability.update { $0 = AgentAvailability() }
        var found = slots.relocate(home: home, path: [], isExecutable: { installed.contains($0) })
        try require(found.codex == nil && found.claude == nil && slots.codex == nil && slots.claude == nil
                    && !AgentAvailability.current.codexInstalled, "nothing installed → no engine")
        installed.insert("/Users/friend/.local/bin/claude")
        found = slots.relocate(home: home, path: [], isExecutable: { installed.contains($0) })
        try require(found.claude?.path == "/Users/friend/.local/bin/claude" && slots.claude != nil && made.claude == 1
                    && AgentAvailability.current.claudeInstalled, "Claude Code installed while open → adopted on 다시 확인 without reopening")
        found = slots.relocate(home: home, path: [], isExecutable: { installed.contains($0) })
        try require(made.claude == 1, "an engine that exists is never replaced")
        installed.insert("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
        found = slots.relocate(home: home, path: [], isExecutable: { installed.contains($0) })
        try require(slots.codex != nil && made.codex == 1 && AgentAvailability.current.codexInstalled, "ChatGPT installed later → Codex adopted too")
        AgentAvailability.update { $0 = AgentAvailability() }
        DarvisProfile.setGuestForTesting(true)
        let guestThought = ThoughtOrganizer.system
        DarvisProfile.setGuestForTesting(false)
        let alexThought = ThoughtOrganizer.system
        DarvisProfile.setGuestForTesting(nil)
        try require(!guestThought.contains("Alex") && guestThought.contains("사용자 자신의 생각") && alexThought == ThoughtOrganizer.alexSystem,
                    "생각 녹음 prompt names no Alex in guest; Alex's prompt unchanged")
        print("PASS: shortcut words, CLIs re-located while open")
    }
}

private actor CommandRecorder {
    private var commands: [ChildProcess.Command] = []
    func add(_ command: ChildProcess.Command) { commands.append(command) }
    func reset() { commands = [] }
    var count: Int { commands.count }
    var executables: [String] { commands.map(\.executable.path) }
}
