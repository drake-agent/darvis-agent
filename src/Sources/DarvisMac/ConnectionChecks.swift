import AppKit
import AVFoundation
import CoreGraphics
import Speech
import DarvisCore
import DarvisHost
import DarvisUI

struct ConnectionStatus: Equatable {
    enum State: Equatable { case checking, ready, missing, off }
    var state: State
    var detail: String
}

struct ModelAvailability: Equatable {
    var codex: Bool
    var claude: Bool
    var antigravity: Bool = false
    var ds4: Bool
    var remoteWhisper: Bool
    var macSpeech: Bool
    var xai = XAIKey.isSaved()
    var codexInstalled = false
    var claudeInstalled = false

    func available(_ choice: ModelPreferences.Conversation) -> Bool {
        switch choice { case .gpt: codex; case .claude: claude; case .antigravity: antigravity; case .local: ds4 }
    }
    func available(_ choice: ModelPreferences.Coding) -> Bool {
        switch choice { case .codex: codex; case .claude: claude }
    }
    func available(_ choice: ModelPreferences.Speech) -> Bool {
        switch choice { case .remote: remoteWhisper; case .mac: macSpeech; case .xai: xai }
    }
}

struct ConnectionReport {
    var statuses: [ConnectionItem: ConnectionStatus]
    var availability: ModelAvailability
}

enum ConnectionItem: String, CaseIterable, Identifiable {
    case conversation, codex, claude, cortex, machine = "studio", whisper, chrome, aside
    var id: String { rawValue }

    static var visible: [ConnectionItem] {
        if DarvisProfile.isGuest {
            return MachineRegistry.machine(for: .localModel) == nil ? [.codex, .claude, .chrome] : [.codex, .claude, .machine, .whisper, .chrome]
        }
        let hasMachine = MachineRegistry.machine(for: .localModel) != nil
        let hasCortex = CortexConfig.isEnabled()
        return allCases.filter { ($0 != .cortex || hasCortex) && ($0 != .machine || hasMachine) && ($0 != .aside || asideInstalled) }
    }

    static var asideInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: AsideSetup.appBundleID) != nil
    }

    var title: String {
        let preferences = ModelPreferences.current
        if DarvisProfile.isGuest {
            switch self {
            case .codex: return "ChatGPT (Codex)"
            case .claude: return "Claude (Claude Code)"
            default: break
            }
        }
        switch self {
        case .conversation: return CortexConfig.autoRouteEnabled() ? "대화 (Cortex 자동)" : "대화 (\(preferences.conversation.title))"
        case .codex: return "Codex 코딩"
        case .claude: return "Claude Code 코딩"
        case .cortex: return "Cortex"
        case .machine: return MachineRegistry.machine(for: .localModel)?.name ?? "로컬 모델 컴퓨터"
        case .whisper: return "음성 인식 (\(preferences.speech.title))"
        case .chrome: return "Chrome 탭"
        case .aside: return "Aside 검색 비교"
        }
    }

    var symbol: String {
        switch self {
        case .conversation: "bubble.left.and.text.bubble.right"
        case .codex, .claude: "chevron.left.forwardslash.chevron.right"
        case .cortex: "sparkles"
        case .machine: "macstudio"
        case .whisper: "waveform"
        case .chrome: "globe"
        case .aside: "magnifyingglass"
        }
    }
}

enum ConnectionChecks {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func executable(_ name: String) -> URL? {
        if DarvisProfile.isGuest, let agent = AgentExecutables.Agent(rawValue: name) {
            let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            return AgentExecutables.locate(agent, searchPath: path)
        }
        return AgentExecutables.installed(name, home: home.path)
    }

    static func guestAll(preferences: ModelPreferences = .current) async -> ConnectionReport {
        GuestEngineSlots.shared.relocate()
        async let machine = machineProbe()
        let login = codexStatus(), claudeState = claudeStatus()
        let codexFound = executable("codex") != nil, claudeFound = executable("claude") != nil
        let macSpeech = macSpeechStatus()
        let (reachable, whisper, ds4) = await machine
        let availability = ModelAvailability(codex: login.state == .ready, claude: claudeState.state == .ready, ds4: false,
                                             remoteWhisper: reachable, macSpeech: macSpeech.state != .missing,
                                             codexInstalled: codexFound, claudeInstalled: claudeFound)
        var statuses: [ConnectionItem: ConnectionStatus] = [.codex: login, .claude: claudeState, .chrome: chrome(), .whisper: macSpeech]
        let machineHost = MachineRegistry.host(for: .localModel)
        if !machineHost.isEmpty {
            statuses[.machine] = machineStatus(host: machineHost, reachable: reachable, ds4: ds4)
            statuses[.whisper] = speechStatus(preferences.speech, whisper: whisper, reachable: reachable, macSpeech: macSpeech, availability: availability)
        }
        return ConnectionReport(statuses: statuses, availability: availability)
    }

    static func machineStatus(host: String, reachable: Bool, ds4: Bool) -> ConnectionStatus {
        host.isEmpty ? .init(state: .off, detail: "컴퓨터 없음 · 설정 → 컴퓨터")
            : reachable
            ? .init(state: .ready, detail: ds4 ? "연결됨 · 로컬 모델(DS4) 응답함" : "연결됨 · 로컬 모델(DS4)은 응답 없음")
            : .init(state: .missing, detail: "ssh \(host) 연결 실패 · 네트워크·Tailscale 확인")
    }

    static func speechStatus(_ speech: ModelPreferences.Speech, whisper: Bool, reachable: Bool, macSpeech: ConnectionStatus,
                             availability: ModelAvailability, cortex: CortexHealthProbe.Status? = nil) -> ConnectionStatus {
        switch speech {
        case .remote:
            if let cortex, cortex.ok && cortex.stt {
                return .init(state: .ready, detail: "Cortex Qwen3-ASR 준비됨")
            }
            let name = MachineRegistry.name(for: .localModel)
            return whisper
                ? .init(state: .ready, detail: "\(name) 받아쓰기 준비됨")
                : .init(state: reachable ? .off : .missing,
                        detail: reachable ? "\(name) 받아쓰기 꺼짐 · 말할 때마다 새로 불러와 느림" : "\(name) 끊김 · 말로 맡기기 안 됨")
        case .mac:
            return macSpeech
        case .xai:
            return availability.xai
                ? .init(state: .ready, detail: "xAI 키 연결됨 · 키가 틀리면 \(ModelPreferences.Speech.remote.title)")
                : .init(state: .missing, detail: "xAI 키 없음 · 지금은 \(ModelPreferences.Speech.remote.title)")
        }
    }

    static func all(preferences: ModelPreferences = .current) async -> ConnectionReport {
        if DarvisProfile.isGuest { return await guestAll(preferences: preferences) }
        async let machine = machineProbe()
        async let cortexProbe: CortexHealthProbe.Status? = {
            guard let base = CortexConfig.baseURL() else { return nil }
            return await CortexHealthProbe.check(base: base)
        }()
        var result: [ConnectionItem: ConnectionStatus] = [:]
        let login = codexStatus()
        let claudeState = claudeStatus()
        let agyState = antigravityStatus()
        let chosenLocal = LocalModels.selected()
        async let addedLocal: Bool = {
            guard let chosenLocal, !chosenLocal.isRemote, let base = chosenLocal.base else { return false }
            return (try? await LocalModels.models(at: base)) != nil
        }()
        let (reachable, whisper, ds4) = await machine
        let cortex = await cortexProbe
        let cortexLLM = cortex?.ok == true && cortex?.llm == true
        let localAnswers = chosenLocal?.isRemote == false ? await addedLocal : (cortexLLM || ds4)
        let macSpeech = macSpeechStatus()
        let availability = ModelAvailability(codex: login.state == .ready, claude: claudeState.state == .ready,
                                             antigravity: agyState.state == .ready, ds4: localAnswers,
                                             remoteWhisper: (cortex?.ok == true && cortex?.stt == true) || reachable,
                                             macSpeech: macSpeech.state != .missing)
        result[.codex] = login
        result[.claude] = claudeState
        if let cortex {
            result[.cortex] = cortex.ok
                ? .init(state: .ready, detail: cortex.summary)
                : .init(state: .missing, detail: "끊김 · 설정 → 컴퓨터에서 Cortex 확인")
        }
        result[.conversation] = conversationStatus(preferences.conversation, availability: availability, claude: claudeState, antigravity: agyState, reachable: reachable, cortex: cortex)
        result[.machine] = machineStatus(host: MachineRegistry.host(for: .localModel), reachable: reachable, ds4: ds4)
        result[.whisper] = speechStatus(preferences.speech, whisper: whisper, reachable: reachable, macSpeech: macSpeech, availability: availability, cortex: cortex)
        result[.chrome] = chrome()
        let aside = await MainActor.run { AsideConnectActions.current() }
        result[.aside] = .init(state: aside == .ready ? .ready : .missing, detail: aside.detail)
        return ConnectionReport(statuses: result, availability: availability)
    }

    static func conversationStatus(_ choice: ModelPreferences.Conversation, availability: ModelAvailability,
                                   claude: ConnectionStatus, antigravity: ConnectionStatus = .init(state: .missing, detail: "Antigravity CLI(agy) 없음"),
                                   reachable: Bool, cortex: CortexHealthProbe.Status? = nil) -> ConnectionStatus {
        if CortexConfig.autoRouteEnabled(), let cortex {
            return cortex.ok
                ? .init(state: .ready, detail: "Cortex 자동 모델 선택 · 본체 통합")
                : .init(state: .off, detail: "Cortex 끊김 · \(choice.title) 대체")
        }
        let gptCovers = availability.codex ? " · 지금은 GPT가 대신 답함" : ""
        switch choice {
        case .gpt:
            return availability.codex
                ? .init(state: .ready, detail: "Codex 로그인으로 GPT 대화 · 실패하면 \(MachineRegistry.name(for: .localModel)) 로컬 모델")
                : .init(state: .missing, detail: "Codex CLI 없음 · 대화에 필요")
        case .claude:
            return availability.claude
                ? .init(state: .ready, detail: "Claude 구독으로 대화 · 실패하면 GPT")
                : .init(state: .missing, detail: claude.detail + gptCovers)
        case .antigravity:
            return availability.antigravity
                ? .init(state: .ready, detail: "Antigravity(agy) 공식 CLI 로그인으로 직접 대화")
                : .init(state: .missing, detail: antigravity.detail)
        case .local:
            guard let chosen = LocalModels.selected() else { return .init(state: .missing, detail: "로컬 모델 없음 · 설정 → 모델에서 추가" + gptCovers) }
            if chosen.isRemote, cortex?.ok == true, cortex?.llm == true {
                return .init(state: .ready, detail: "Cortex · \(CortexConfig.llmModel()) · 웹은 GPT")
            }
            if availability.ds4 { return .init(state: .ready, detail: "로컬 모델 \(chosen.name) · 웹은 GPT") }
            if !chosen.isRemote { return .init(state: .missing, detail: "로컬 모델 \(chosen.name) 응답 없음" + gptCovers) }
            return .init(state: .missing, detail: (reachable ? "\(MachineRegistry.name(for: .localModel)) 로컬 모델(DS4) 응답 없음" : "\(MachineRegistry.name(for: .localModel)) 연결 실패") + gptCovers)
        }
    }

    static func macSpeechStatus() -> ConnectionStatus {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR")), recognizer.supportsOnDeviceRecognition else {
            return .init(state: .missing, detail: "이 Mac은 한국어 받아쓰기 미지원")
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .init(state: .ready, detail: "이 Mac 안에서 받아쓰기 · 영어는 덜 정확")
        case .notDetermined: return .init(state: .off, detail: "처음 말할 때 음성 인식 권한 확인")
        default: return .init(state: .missing, detail: "음성 인식 꺼짐 · 시스템 설정 → 개인정보 보호 및 보안 → 음성 인식")
        }
    }

    static let loginNotChecked = "설치됨 · 로그인은 실행할 때 확인"

    private static func claudeStatus() -> ConnectionStatus {
        if !DarvisProfile.isGuest, let remoteHost = RemoteAgentConfig.remoteHost() {
            return .init(state: .ready, detail: "\(remoteHost) 원격 실행")
        }
        guard executable("claude") != nil else {
            return .init(state: .missing, detail: DarvisProfile.isGuest
                         ? "Claude Code가 없어요. claude.ai/download의 안내대로 Claude Code를 설치하고 로그인한 뒤 다시 확인을 눌러 주세요."
                         : "Claude Code CLI를 찾지 못했어요.")
        }
        return .init(state: .ready, detail: loginNotChecked)
    }

    private static func antigravityStatus() -> ConnectionStatus {
        guard executable("agy") != nil || RemoteAgentConfig.isEnabled() else {
            return .init(state: .missing, detail: "Antigravity CLI(agy) 없음 · 대화에 필요")
        }
        return .init(state: .ready, detail: loginNotChecked)
    }

    static func chrome() -> ConnectionStatus {
        let manifest = home.appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts/app.darvis.chrome.json")
        guard let data = try? Data(contentsOf: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = json["path"] as? String else {
            return .init(state: .missing, detail: "Chrome 연결 프로그램 없음")
        }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/darvis-chrome-bridge").path
        guard path == bundled || !Bundle.main.bundlePath.hasSuffix(".app") else {
            return .init(state: .missing, detail: "다른 위치의 Darvis에 연결됨: \(path)")
        }
        let registered = ChromeRegistration.registeredIDs(in: data)
        if let found = ChromeRegistration.detectExtensionID(bundledFolder: ChromeSetupInfo.extensionFolder, preferredIDs: registered),
           !registered.contains(found.id) {
            return .init(state: .missing, detail: "확장 ID 다름 · 아래에서 다시 설치")
        }
        if CFMessagePortCreateRemote(nil, ChromeTabReader.portName as CFString) != nil {
            return .init(state: .ready, detail: "탭 하나 연결됨")
        }
        return .init(state: .off, detail: "설치됨 · 탭 연결은 Chrome 확장의 ‘이 탭 연결하기’")
    }

    private static func codexStatus() -> ConnectionStatus {
        if !DarvisProfile.isGuest, let remoteHost = RemoteAgentConfig.remoteHost() {
            return .init(state: .ready, detail: "\(remoteHost) 원격 실행")
        }
        guard executable("codex") != nil else {
            return .init(state: .missing, detail: DarvisProfile.isGuest
                         ? "ChatGPT 앱이 없어요. chatgpt.com/download에서 설치하고 로그인한 뒤 다시 확인을 눌러 주세요."
                         : "Codex CLI를 찾지 못했어요.")
        }
        return .init(state: .ready, detail: loginNotChecked)
    }

    private static func machineProbe() async -> (Bool, Bool, Bool) {
        await RemoteProbe.check()
    }
}

enum PermissionItem: String, CaseIterable, Identifiable {
    case microphone, accessibility, screen
    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: "마이크"
        case .accessibility: "손쉬운 사용"
        case .screen: "화면 기록"
        }
    }

    var purpose: String {
        switch self {
        case .microphone: "누른 채 말하기에 필요해요."
        case .accessibility: "앱 안 버튼 누르기·글 입력·클릭에 필요해요."
        case .screen: "화면을 보고 가리키거나 읽어 줄 때 필요해요."
        }
    }

    var withoutIt: String {
        switch self {
        case .microphone: "말로 요청할 수 없어요."
        case .accessibility: "단축키와 화면 조작(클릭·입력)을 쓸 수 없어요."
        case .screen: "화면을 읽거나 가리킬 수 없어요."
        }
    }

    var needsRelaunch: Bool { self == .screen }

    var symbol: String {
        switch self {
        case .microphone: "mic"
        case .accessibility: "hand.point.up.left"
        case .screen: "rectangle.dashed.badge.record"
        }
    }

    @MainActor var granted: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: NativeAppAccess.isTrusted
        case .screen: CGPreflightScreenCaptureAccess()
        }
    }

    @MainActor func request() async {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else { open("Privacy_Microphone") }
        case .accessibility: NativeAppAccess.openSettings()
        case .screen:
            if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
        }
    }

    @MainActor private func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
}
