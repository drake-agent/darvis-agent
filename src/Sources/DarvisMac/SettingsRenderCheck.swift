import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func renderSettings(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "app.darvis.settings-render.\(UUID().uuidString)"
        let defaults = ScratchDefaults.suite(suite)!
        defer { ScratchDefaults.discard(suite) }
        let originalPreferences = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("darvis.") }
        defaults.set(ModelPreferences.Speech.mac.rawValue, forKey: ModelPreferences.speechKey)
        SpeechLanguages.save(["ko", "en"], to: defaults)
        defaults.set(CloudVoiceProvider.openAI.rawValue, forKey: CloudVoice.providerKey)
        defaults.set(true, forKey: CloudVoice.savedKey(.openAI))
        let report = ConnectionReport(
            statuses: Dictionary(uniqueKeysWithValues: ConnectionItem.allCases.map {
                ($0, ConnectionStatus(state: .ready, detail: "미리보기용 연결 상태"))
            }),
            availability: ModelAvailability(codex: true, claude: true, ds4: true, remoteWhisper: true, macSpeech: true, xai: true))
        var xaiReport = report
        xaiReport.availability.xai = false
        let healthPreview = HealthReport(asOf: Date(timeIntervalSince1970: 1_792_800_000), items: [
            HealthItem(machine: "local", id: "perm.accessibility", title: "손쉬운 사용 권한", state: .ok, detail: "켜져 있어요", fix: nil),
            HealthItem(machine: "local", id: "perm.calendar", title: "캘린더 권한", state: .blocked, detail: "아직 연결하지 않았어요",
                       fix: "설정 → 일반 → 캘린더에서 연결을 눌러 주세요"),
            HealthItem(machine: "local", id: "engine.key.grok", title: "Grok API 키", state: .unknown, detail: "저장된 키가 없어요",
                       fix: "필요하면 에이전트 연결에서 키를 연결해 주세요"),
            HealthItem(machine: HealthCheck.remoteKey, id: "studio.ssh", title: "Mac mini 연결", state: .ok, detail: "ssh로 연결돼요", fix: nil),
            HealthItem(machine: HealthCheck.remoteKey, id: "studio.ds4", title: "Mac mini 로컬 모델 (DS4)", state: .blocked, detail: "DS4가 응답하지 않아요",
                       fix: "Mac mini에서 DS4 서버(:8093)를 켜 주세요"),
            HealthItem(machine: HealthCheck.remoteKey, id: "studio.permissions", title: "Mac mini 권한", state: .unknown,
                       detail: "다른 Mac에서는 Mac mini의 권한을 읽을 수 없어요", fix: "Mac mini에서 darvis --health-check 를 실행해 주세요")])
        let model = DarvisViewModel()
        let sharing = HostSharing(restorePairing: false)
        var scenes: [(String, AnyView, ColorScheme)] = []
        let pages = [("일반", "general"), ("통화", "call"), ("에이전트", "agents"), ("모양", "look"), ("음성", "voice"), ("단축키", "shortcuts"), ("모델", "models"),
                     ("연결", "connect"), ("컴퓨터", "machines"), ("권한", "permissions"), ("정보", "about")]
        for (page, name) in pages {
            for scheme in ["모양", "권한", "모델", "통화"].contains(page) ? [ColorScheme.light, .dark] : [.dark] {
                scenes.append(("settings-\(name)-\(scheme == .dark ? "dark" : "light")",
                               AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true,
                                                          embedded: true, initialPage: page, forceSettings: true,
                                                          defaults: defaults, injected: report, injectedHealth: healthPreview)), scheme))
            }
        }
        for (query, name) in [("화면", "screen"), ("목소리", "voice"), ("없는말", "none"), ("에이전트", "agentwork")] {
            print("SETTINGS_SEARCH \(name): " + SettingsIndexEntry.matches(query).map(\.title).joined(separator: " | "))
            scenes.append(("settings-search-\(name)-dark",
                           AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true,
                                                      embedded: true, initialPage: "모양", forceSettings: true, initialSearch: query,
                                                      defaults: defaults, injected: report)), .dark))
        }
        for level in [0.1, 0.55, 0.9] {
            scenes.append(("settings-look-tiles-\(Int(level * 100))",
                           AnyView(DarvisNotchLookTiles(glassIntensity: level).frame(width: 420).frame(maxHeight: .infinity, alignment: .top)), .dark))
        }
        let missing: [ConnectionItem: ConnectionStatus] = [
            .chrome: .init(state: .missing, detail: "Chrome 연결 프로그램 없음"),
            .aside: .init(state: .missing, detail: AsideSetup.cliMissing.detail)]
        for scheme in [ColorScheme.light, .dark] {
            scenes.append(("settings-connect-actions-\(scheme == .dark ? "dark" : "light")",
                           AnyView(Form { Section("연결 상태") { ConnectionRows(statuses: missing, checking: false, items: [.chrome, .aside]) } }
                            .formStyle(.grouped).scrollContentBackground(.hidden)), scheme))
        }
        let agentsMissing: [ConnectionItem: ConnectionStatus] = [
            .codex: .init(state: .missing, detail: "Codex CLI를 찾지 못했어요."),  // copy:fixture
            .claude: .init(state: .missing, detail: "Claude Code CLI를 찾지 못했어요.")]  // copy:fixture
        let machineSuite = "app.darvis.settings-render.machines.\(UUID().uuidString)"
        let machineDefaults = ScratchDefaults.suite(machineSuite)!
        defer { ScratchDefaults.discard(machineSuite) }
        let shownMachines = [Machine(name: "Mac mini", sshHost: "me@mac-mini", roles: [.localModel]),  // copy:fixture
                             Machine(name: "MacBook", sshHost: "macbook.local", roles: []),  // copy:fixture
                             Machine(name: "사무실 Mac", sshHost: "office", roles: []),  // copy:fixture
                             Machine(name: "집 Mac", sshHost: "home-mac", roles: [])]  // copy:fixture
        MachineRegistry.save(shownMachines, to: machineDefaults)
        let reach: [MachineReach.Result] = [.ok, .needsKey, .unknownHostKey, .unreachable]
        let previewReach = Dictionary(uniqueKeysWithValues: zip(MachineRegistry.load(machineDefaults).map(\.id), reach))
        func board(_ url: URL) -> DasksTurnsModel {
            DasksTurnsModel(client: DasksBoardClient(board: url, passphrases: .memory(nil), transport: { request in
                (Data(#"{"tasks":[],"items":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }))
        }
        let blocks: [(String, AnyView)] = [
            ("agents-install", AnyView(Form { Section("연결 상태") { ConnectionRows(statuses: agentsMissing, checking: false, items: [.codex, .claude]) } })),
            ("chrome-found", AnyView(Form { Section("Chrome 탭") {
                ChromeConnectActions(recheck: {}, preview: .some(.init(id: "abcdefghijklmnopabcdefghijklmnop", match: .path))) } })),
            ("chrome-manual", AnyView(Form { Section("Chrome 탭") { ChromeConnectActions(recheck: {}, preview: .some(nil)) } })),
            ("machines", AnyView(Form { MachineSettings(defaults: machineDefaults, previewReach: previewReach) })),
            ("dasks-off", AnyView(Form { DasksBoardSettings(model: board(DasksRequests.unsetBoard)) })),
            ("dasks-login", AnyView(Form { DasksBoardSettings(model: board(URL(string: "http://localhost:4747")!)) })),
        ]
        for (name, view) in blocks {
            scenes.append(("settings-block-\(name)-dark", AnyView(view.formStyle(.grouped).scrollContentBackground(.hidden)), .dark))
        }
        scenes.append(("settings-cloud-voice-dark", AnyView(Form { CloudVoiceSettings(defaults: defaults) }.formStyle(.grouped).scrollContentBackground(.hidden)), .dark))
        let notes = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../assets/release-notes.txt"), encoding: .utf8)) ?? "· 제목: 설명\n· 두 번째: 설명"
        scenes.append(("settings-release-notes-dark", AnyView(Form { Section("이번 설치에서 바뀐 것") { ReleaseNotesList(text: notes) } }
            .formStyle(.grouped).scrollContentBackground(.hidden)), .dark))
        for step in DarvisOnboardingView.steps {
            scenes.append(("onboarding-\(step.rawValue + 1)",
                           AnyView(DarvisOnboardingView(step: step, model: model, shortcutAvailable: true,
                                                       defaults: defaults, injected: report, onFinish: {})), .dark))
        }
        let tall: Set<String> = ["settings-general-full-dark", "settings-call-full-dark", "settings-call-off-dark", "settings-agents-agentwork-dark",
                                 "settings-look-full-dark", "settings-connect-full-dark", "settings-models-local-dark",
                                 "settings-voice-xai-dark", "settings-voice-xai-light",
                                 "settings-voice-cortex-dark", "settings-models-cortex-dark", "settings-machines-cortex-dark",
                                 "settings-shortcuts-full-dark", "settings-shortcuts-full-light"]
        for scheme in [ColorScheme.light, .dark] {
            scenes.append(("settings-shortcuts-full-\(scheme == .dark ? "dark" : "light")",
                           AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true, embedded: true,
                                                      initialPage: "단축키", forceSettings: true, defaults: defaults, injected: report)), scheme))
        }
        for (name, page) in [("settings-general-full-dark", "일반"), ("settings-call-full-dark", "통화"), ("settings-look-full-dark", "모양"),
                             ("settings-connect-full-dark", "연결"), ("settings-models-local-dark", "모델"),
                             ("settings-call-off-dark", "통화"), ("settings-agents-agentwork-dark", "에이전트")] {
            scenes.append((name, AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true, embedded: true,
                                                            initialPage: page, forceSettings: true, defaults: defaults, injected: report)), .dark))
        }
        for scheme in [ColorScheme.light, .dark] {
            scenes.append(("settings-voice-xai-\(scheme == .dark ? "dark" : "light")",
                           AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true, embedded: true,
                                                      initialPage: "음성", forceSettings: true, defaults: defaults, injected: xaiReport)), scheme))
        }
        let cortexSuite = "app.darvis.settings-render.cortex.\(UUID().uuidString)"
        let cortexDefaults = ScratchDefaults.suite(cortexSuite)!
        defer { ScratchDefaults.discard(cortexSuite) }
        _ = CortexConfig.configure(url: "192.0.2.119:18090", enabled: true, autoRoute: true, defaults: cortexDefaults)
        cortexDefaults.set("remote-1", forKey: RemoteAgentConfig.hostKey)
        cortexDefaults.set("/Users/alex/work", forKey: RemoteAgentConfig.workspaceRootKey)
        cortexDefaults.set(ModelPreferences.Speech.remote.rawValue, forKey: ModelPreferences.speechKey)
        SpeechLanguages.save(["ko", "en"], to: cortexDefaults)
        ConversationModelPick.setModel("gpt-6.2-sol", for: .gpt, defaults: cortexDefaults)
        ConversationModelPick.setEffort("high", for: .gpt, defaults: cortexDefaults)
        for (name, page) in [("settings-voice-cortex-dark", "음성"), ("settings-models-cortex-dark", "모델"), ("settings-machines-cortex-dark", "컴퓨터")] {
            scenes.append((name, AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true, embedded: true,
                                                            initialPage: page, forceSettings: true, defaults: cortexDefaults, injected: report)), .dark))
        }
        for (name, view, scheme) in scenes {
            if name.hasPrefix("settings-voice-xai") {
                defaults.set(ModelPreferences.Speech.xai.rawValue, forKey: ModelPreferences.speechKey)
                defaults.set(true, forKey: CallMode.xaiRealtimeKey)
            }
            if name == "settings-models-local-dark" {
                LocalModels.save(LocalModel(name: "Ollama · qwen3", baseURL: "http://localhost:11434/v1", model: "qwen3:32b"), to: defaults)
            }
            if name == "settings-call-off-dark" { defaults.set(false, forKey: CallMode.enabledKey) }
            if name == "settings-agents-agentwork-dark" { defaults.set(true, forKey: AgentWork.enabledKey) }
            let size = tall.contains(name) ? CGSize(width: 636, height: 1_600)
                : name.hasPrefix("settings-block-") ? CGSize(width: 560, height: 900)
                : name.hasPrefix("settings-") && !name.contains("connect-actions") && !name.contains("cloud-voice") ? CGSize(width: 636, height: 640) : CGSize(width: 440, height: 760)
            let content = view.frame(width: size.width, height: size.height)
                .background(scheme == .dark ? Color(white: 0.08) : Color(white: 0.96))
                .environment(\.colorScheme, scheme)
                .defaultAppStorage(defaults)
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(900))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw RenderSettingsFailure.noImage }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw RenderSettingsFailure.noImage }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            window.orderOut(nil)
        }
        guard SpeechLanguages.current(defaults) == ["ko"] else { throw RenderSettingsFailure.languageNormalization }
        let currentPreferences = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("darvis.") }
        guard NSDictionary(dictionary: originalPreferences).isEqual(to: currentPreferences) else {
            throw RenderSettingsFailure.preferencesChanged
        }
        print("SETTINGS_PREFERENCES_ISOLATED: on-appear language normalization used the render suite")
        print("RENDER_SETTINGS_OK: \(scenes.count)")
    } catch {
        print("RENDER_SETTINGS_FAILED: \(error)")
        exit(1)
    }
    NSApp.terminate(nil)
}

private enum RenderSettingsFailure: Error { case noImage, languageNormalization, preferencesChanged }
