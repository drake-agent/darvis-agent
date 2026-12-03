import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor final class MainConvoDemo {
    let model = DarvisViewModel()
    let agents = AgentConnectModel(mock: true, transport: MockPingTransport(delay: .milliseconds(250)))
    private let suite = "app.darvis.main-convo-demo.\(UUID().uuidString)"
    private let choiceDefaults: UserDefaults
    private var root: TaskRecord?
    private var last: TaskRecord?

    init() {
        choiceDefaults = UserDefaults(suiteName: suite) ?? .standard
        agents.soundEnabled = false
        model.offersConversationEngines = true
        model.isConnected = true
        model.connectionLabel = "이 Mac (테스트 모드)"
        model.conversationEngines = ConversationModelChoice(defaults: choiceDefaults)
        model.conversationEngines.choosePending(.claude)
        let agents = agents
        model.keyEngineConnected = { agents.isConnected($0) }
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    func connectKeys() async {
        for (provider, key) in [(AgentProvider.chatGPT, "sk-mock-demo-00000000000000c3D4"), (.grok, "xai-mock-demo-0000000000000e5F6")] {
            agents.tap(provider)
            agents.keyDraft = key
            await agents.submit()?.value
        }
        agents.selected = nil
    }

    func send(_ prompt: String) async {
        var record = TaskRecord(kind: .conversation, title: String(prompt.prefix(24)), prompt: prompt, target: "Darvis",
                                status: .running, progress: "답을 쓰는 중")
        record.parentTaskID = last?.id
        model.tasks.append(record)
        let chain = root?.id ?? record.id
        if root == nil { root = record }
        let firstTurn = chain == record.id
        let requested = firstTurn ? model.conversationEngines.pendingForRequest : nil
        let engine = model.conversationEngines.resolution(chain: chain, firstTurn: firstTurn, settings: ModelPreferences.current.conversation,
                                                          requested: requested).engine
        if firstTurn { model.conversationEngines.adoptPending(sent: requested, root: chain) }
        model.conversationEngineRevision += 1
        let history = model.tasks.filter { $0.id != record.id && $0.status == .completed }.flatMap {
            [ConversationMessage(role: .user, text: $0.prompt), ConversationMessage(id: $0.id, role: .assistant, text: $0.result ?? "")]
        }
        let answer = ConversationAnswer()
        let store = agents.store, transport = agents.transport, defaults = agents.defaults
        do {
            let text = try await ConversationAnswer.$current.withValue(answer) {
                try await MainConversationRoute.turn(engine: engine, prompt: prompt, history: history, keyEngine: { provider in
                    APIKeyConversation(provider: provider, store: store, transport: transport, defaults: defaults)
                }) { choice in
                    try? await Task.sleep(for: .milliseconds(600))
                    ConversationAnswer.requested(choice.rawValue)
                    ConversationAnswer.answered(choice.rawValue)
                    return "(데모) \(choice.title) 구독 세션의 답이에요. 테스트 모드라 Claude Code를 실행하지 않았어요." // copy:fixture
                }
            }
            record.status = .completed; record.result = text; record.progress = "답변했어요"; record.answeredBy = answer.source // copy:fixture
        } catch {
            record.status = .failed; record.error = error.localizedDescription; record.progress = "실행하지 못했어요" // copy:fixture
        }
        record.updatedAt = Date()
        if let index = model.tasks.firstIndex(where: { $0.id == record.id }) { model.tasks[index] = record }
        if record.status == .completed { last = record; model.selectFollowUpTask(record.id) }
    }

    func choose(_ engine: ConversationEngine) { model.chooseConversationEngine(engine) }

    var pickDefaults: UserDefaults { choiceDefaults }
    func menu(light: Bool) -> some View {
        ConversationModelMenu(model: model, defaults: choiceDefaults)
            .background(light ? Color.white : DarvisTheme.notchSurface)
            .environment(\.colorScheme, light ? .light : .dark)
    }

    func view(light: Bool, reduceMotion: Bool = false, notch: Bool = false) -> some View {
        DarvisConversationView(model: model, showsHeader: false, presentsPrompts: false)
            .frame(width: 520, height: 620)
            .background(notch ? DarvisTheme.notchCanvas : Color.clear)
            .environment(\.colorScheme, light && !notch ? .light : .dark)
            .environment(\.darvisNotch, notch)
            .environment(\.darvisNotchReducedMotion, reduceMotion)
    }
}

@MainActor func showMainConvoDemo(autoplay: Bool, light: Bool) {
    let demo = MainConvoDemo()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 620), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
    window.title = "Darvis · 메인 대화 모델 (테스트 모드)"
    window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
    window.contentView = NSHostingView(rootView: demo.view(light: light))
    window.center()
    window.isReleasedWhenClosed = false
    NSApp.setActivationPolicy(.regular)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    if let screen = NSScreen.screens.first {
        let frame = window.frame
        print("MAIN_CONVO_DEMO_FRAME \(Int(frame.minX)),\(Int(screen.frame.maxY - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))")
        fflush(stdout)
    }
    mainConvoDemoWindow = window
    mainConvoDemo = demo
    Task { @MainActor in
        await demo.connectKeys()
        if CommandLine.arguments.contains("--grok-unconnected") {
            demo.agents.tap(.grok); demo.agents.disconnect(); demo.agents.selected = nil
        }
        guard autoplay else { return }
        try? await Task.sleep(for: .seconds(1.5))
        await demo.send("오늘 저녁 메뉴 하나만 골라 줘")
        for (engine, prompt) in [(ConversationEngine.chatGPTKey, "ChatGPT 생각은 어때?"), (.grokKey, "Grok은?"), (.claude, "고마워, 정리해 줘")] {
            try? await Task.sleep(for: .seconds(2.2))
            demo.choose(engine)
            try? await Task.sleep(for: .seconds(1.4))
            await demo.send(prompt)
        }
        try? await Task.sleep(for: .seconds(2.2))
        demo.choose(.grokKey)
        demo.agents.tap(.grok); demo.agents.disconnect(); demo.agents.selected = nil
        try? await Task.sleep(for: .seconds(1.0))
        await demo.send("키 없이 Grok에게")
        try? await Task.sleep(for: .seconds(8))
        print("MAIN_CONVO_DEMO_DONE")
        if CommandLine.arguments.contains("--quit-after") { NSApp.terminate(nil) }
    }
}

@MainActor private var mainConvoDemoWindow: NSWindow?
@MainActor private var mainConvoDemo: MainConvoDemo?

@MainActor func renderMainConvo(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var count = 0
        func shot(_ demo: MainConvoDemo, _ name: String, light: Bool, reduceMotion: Bool = false, notch: Bool = false) async throws {
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 520, height: 620), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
            let hosting = NSHostingView(rootView: demo.view(light: light, reduceMotion: reduceMotion, notch: notch))
            window.contentView = hosting
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(900))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw MainConvoRenderFailure.noImage }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw MainConvoRenderFailure.noImage }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            window.orderOut(nil)
            count += 1
        }
        let demo = MainConvoDemo()
        await demo.connectKeys()
        try await shot(demo, "01-picker-new-claude-dark", light: false)
        try await shot(demo, "02-picker-new-claude-light", light: true)
        await demo.send("오늘 저녁 메뉴 하나만 골라 줘")
        demo.choose(.chatGPTKey)
        try await shot(demo, "03-picker-chatgpt-api-billing-dark", light: false)
        try await shot(demo, "04-picker-chatgpt-api-billing-light", light: true)
        await demo.send("ChatGPT 생각은 어때?")
        try await shot(demo, "05-chatgpt-answer-billing-dark", light: false)
        try await shot(demo, "05n-chatgpt-answer-billing-notch-panel", light: false, notch: true)
        try await shot(demo, "06-chatgpt-answer-billing-light", light: true)
        demo.choose(.grokKey)
        await demo.send("Grok은?")
        try await shot(demo, "07-grok-answer-billing-dark", light: false)
        try await shot(demo, "08-grok-answer-reduce-motion-light", light: true, reduceMotion: true)
        demo.agents.tap(.grok); demo.agents.disconnect(); demo.agents.selected = nil
        await demo.send("키 없이 Grok에게")
        try await shot(demo, "09-missing-key-error-button-dark", light: false)
        try await shot(demo, "10-missing-key-error-button-light", light: true)
        func menuShot(_ name: String, light: Bool) async throws {
            let hosting = NSHostingView(rootView: demo.menu(light: light))
            hosting.setFrameSize(hosting.fittingSize)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: hosting.fittingSize), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
            window.contentView = hosting
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(600))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw MainConvoRenderFailure.noImage }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw MainConvoRenderFailure.noImage }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            window.orderOut(nil)
            count += 1
        }
        ConversationModelPick.setModel("gpt-6.2-astra", for: .gpt, defaults: demo.pickDefaults)
        ConversationModelPick.setEffort("xhigh", for: .gpt, defaults: demo.pickDefaults)
        demo.choose(.gpt)
        try await menuShot("11-model-menu-gpt-light", light: true)
        try await menuShot("12-model-menu-gpt-dark", light: false)
        demo.choose(.claude)
        try await menuShot("13-model-menu-claude-auto-light", light: true)
        demo.choose(.local)
        try await menuShot("14-model-menu-local-light", light: true)
        print("RENDER_MAIN_CONVO_OK: \(count)")
    } catch {
        print("RENDER_MAIN_CONVO_FAILED: \(error)")
        exit(1)
    }
    NSApp.terminate(nil)
}

private enum MainConvoRenderFailure: Error { case noImage }
