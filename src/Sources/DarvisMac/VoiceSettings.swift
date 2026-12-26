import AppKit
import AVFoundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor enum VoiceSettings {
    static func registry(model: DarvisViewModel, guest: Bool = DarvisProfile.isGuest) -> SettingsRegistry {
        nonisolated(unsafe) let defaults = UserDefaults.standard
        let modelOwned: [(setting: Setting<Bool>, property: ReferenceWritableKeyPath<DarvisViewModel, Bool>)] = [
            (DarvisViewModel.voiceReplies, \.voiceRepliesEnabled), (DarvisViewModel.openingOnly, \.speaksOpeningOnly)]
        let store = SettingsStore(read: { defaults.object(forKey: $0) }, write: { [weak model] key, value in
            if let model, let owned = modelOwned.first(where: { $0.setting.key == key }) {
                model[keyPath: owned.property] = (value as? Bool) ?? owned.setting.defaultValue
                if value == nil { defaults.removeObject(forKey: key) }
                return
            }
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        })
        let keys = Keys(satellites: NotchSatellites.setting, openingOnly: DarvisViewModel.openingOnly, qwenVoice: QwenSpeechOutput.voiceID)
        return SettingsRegistry(specs: specs(guest: guest, keys: keys), store: store,
                                oneLanguage: { ModelPreferences.hearsOneLanguage(guest: guest, speech: defaults.string(forKey: ModelPreferences.speechKey)) },
                                reduceTransparency: { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency },
                                openPage: { [weak model] page in model?.openSettings(page: SettingsPage(rawValue: page)) })
    }

    struct Keys: Sendable {
        let satellites: Setting<Bool>
        let openingOnly: Setting<Bool>
        let qwenVoice: String
    }

    nonisolated static func specs(guest: Bool, keys: Keys) -> [SettingSpec] {
        func toggle(_ id: String, _ label: String, _ key: String, _ defaultValue: Bool, risk: SettingRisk = .direct,
                    aliases: [String] = []) -> SettingSpec {
            SettingSpec(id: id, label: label, risk: risk, kind: .toggle(defaultValue: defaultValue), key: key, aliases: aliases)
        }
        func toggle(_ id: String, _ label: String, _ setting: Setting<Bool>, risk: SettingRisk = .direct, aliases: [String] = []) -> SettingSpec {
            toggle(id, label, setting.key, setting.defaultValue, risk: risk, aliases: aliases)
        }
        func choice(_ id: String, _ label: String, _ setting: Setting<String>, _ options: [SettingOption], risk: SettingRisk = .direct,
                    followUp: (@Sendable (String, SettingsStore) -> [(key: String, value: Any?)])? = nil) -> SettingSpec {
            choice(id, label, setting.key, setting.defaultValue, options, risk: risk, followUp: followUp)
        }
        func choice(_ id: String, _ label: String, _ key: String, _ defaultValue: String, _ options: [SettingOption],
                    risk: SettingRisk = .direct, followUp: (@Sendable (String, SettingsStore) -> [(key: String, value: Any?)])? = nil) -> SettingSpec {
            SettingSpec(id: id, label: label, risk: risk, kind: .choice(defaultValue: defaultValue), key: key, options: options, followUp: followUp)
        }
        func locked(_ id: String, _ label: String, page: SettingsPage) -> SettingSpec {
            SettingSpec(id: id, label: label, risk: .critical, kind: .locked(page: page.rawValue), key: nil)
        }
        let looks = DarvisNotchLook.allCases.map { SettingOption($0.rawValue, $0.title, aliases: $0 == .black ? ["까만", "블랙"] : ["glass"]) }
        let displays: [(id: String, label: String, setting: Setting<String>)] = [
            ("notch_look_notched", "노치 있는 화면의 노치 모양", DarvisNotchLookTiles.Display.notched.setting),
            ("notch_look_plain", "노치 없는 화면의 노치 모양", DarvisNotchLookTiles.Display.plain.setting),
            ("notch_look_external", "외부 화면의 노치 모양", DarvisNotchLookTiles.Display.external.setting)]
        let colors = DarvisCharacterColor.presets.map { SettingOption($0.color.hex, $0.name) }
        let keepOneLanguage: @Sendable (String, SettingsStore) -> [(key: String, value: Any?)] = { value, store in
            guard value == ModelPreferences.Speech.mac.rawValue else { return [] }
            let current = SpeechLanguages.parse(store.read(SpeechLanguages.key) as? String)
            return current.count > 1 ? [(SpeechLanguages.key, current[0])] : []
        }
        let speechOptions = ModelPreferences.speechChoices.map {
            SettingOption($0.rawValue, $0.title, aliases: $0 == .mac ? ["맥", "로컬"] : $0 == .xai ? ["xai", "grok", "그록"] : ["whisper", "원격 컴퓨터"]) }

        var specs: [SettingSpec] = [
            toggle("minimize_when_idle", SettingsRowTitle.minimizeIdle, NotchPanelController.minimizeIdle),
            toggle("notch_bubbles", SettingsRowTitle.notchBubbles, keys.satellites, aliases: ["노치 옆 방울"]),
            toggle("bubble_bar", SettingsRowTitle.bubbleBar, BubbleBar.setting, aliases: ["방울을 누르면 노치에서 바로 처리"]),
            toggle("answer_strip", SettingsRowTitle.answerStrip, AnswerStrip.setting),
            toggle("result_card", SettingsRowTitle.resultCard, ResultCard.setting),
            choice("agent_live_line", SettingsRowTitle.agentLiveLine, AgentLiveLine.setting,
                   AgentLiveLine.Mode.allCases.map { SettingOption($0.rawValue, $0.title, aliases: $0 == .bubble ? ["방울만"] : []) }),
            toggle("worker_chips", SettingsRowTitle.workerChips, WorkerChips.setting, aliases: ["노치 일꾼 칩"]),
            toggle("hide_in_fullscreen", SettingsRowTitle.hideInFullscreen, NotchVisibility.hideInFullscreenSetting),
            choice("external_monitor", SettingsRowNames.externalMonitor.spoken, NotchVisibility.externalSetting,
                   NotchVisibility.External.allCases.map { SettingOption($0.rawValue, $0.title) }),
            toggle("agent_work_mode", SettingsRowTitle.agentWorkMode, AgentWork.enabledSetting),
            toggle("agent_detail", SettingsRowTitle.agentDetail, AgentWorkCard.setting),
            toggle("signal_watch", SettingsRowTitle.signalWatch, SignalWatch.enabledSetting),
            toggle("team_run", SettingsRowTitle.teamRun, TeamRun.setting),
        ]
        specs += [
            toggle("call_window", SettingsRowTitle.callWindow, CallMode.enabledSetting),
            toggle("call_share_screen", SettingsRowNames.callShareScreen.spoken, CallMode.shareScreenSetting),
            choice("call_style", SettingsRowTitle.callStyle, CallMode.styleSetting, [
                SettingOption(CallMode.Style.full.rawValue, CallMode.Style.full.title, aliases: ["full", "큰 창", "기본 창"]),
                SettingOption(CallMode.Style.lite.rawValue, CallMode.Style.lite.title, aliases: ["lite", "작게", "미니", "작은 막대", "알약"]),
            ]),
            toggle("call_xai_realtime", SettingsRowNames.callVoice.spoken, CallMode.xaiRealtimeSetting),
        ]
        specs += [
            toggle("call_addressee", SettingsRowNames.callAddressee.spoken, AddresseeSettings.enabledSetting),
            choice("call_addressee_unsure", SettingsRowNames.callAddresseeUnsure.spoken, AddresseeSettings.unsureSetting,
                   AddresseeSettings.Unsure.allCases.map { SettingOption($0.rawValue, $0.title, aliases: $0 == .ask ? ["확인", "묻기"] : $0 == .drop ? ["버리기", "안 보내기"] : ["그냥 보내기"]) }),
            toggle("call_addressee_show_ignored", SettingsRowNames.callAddresseeShowIgnored.spoken, AddresseeSettings.showIgnoredSetting),
            toggle("call_recall", SettingsRowTitle.callRecall, CallRecap.enabledSetting),
            SettingSpec(id: "glass_intensity", label: SettingsRowTitle.glassIntensity, risk: .direct,
                        kind: .fraction(defaultValue: DarvisNotchLook.glassIntensity.defaultValue, step: 0.05, more: ["투명", "연하게", "연한", "옅게", "흐리게", "밝게"],
                                        less: ["진하게", "진한", "짙게", "불투명", "어둡게", "선명하게"]),
                        key: DarvisNotchLook.glassIntensity.key),
            SettingSpec(id: "character_color", label: SettingsRowTitle.characterColor, risk: .direct, kind: .color(defaultValue: DarvisCharacterColor.setting.defaultValue),
                        key: DarvisCharacterColor.setting.key, options: colors),
            toggle("hide_from_capture", SettingsRowTitle.hideFromCapture, NotchPanelController.hideFromCapture, risk: .confirm),
            SettingSpec(id: "listening_languages", label: SettingsRowTitle.listeningLanguages, risk: .direct, kind: .languages, key: SpeechLanguages.key),
            toggle("reply_by_voice", SettingsRowTitle.replyByVoice, DarvisViewModel.voiceReplies),
            toggle("speak_opening_only", SettingsRowTitle.speakOpeningOnly, keys.openingOnly),
            voice("korean_voice", SettingsRowTitle.koreanVoice, language: "ko-KR", guest: guest, qwen: keys.qwenVoice),
            voice("english_voice", SettingsRowTitle.englishVoice, language: "en-US", guest: guest, qwen: keys.qwenVoice),
            choice("cortex_tts_voice", "Cortex 목소리", CortexConfig.ttsVoiceKey, CortexConfig.defaultTTSVoice,
                   CortexConfig.ttsVoiceChoices.map { SettingOption($0.id, $0.title, aliases: $0.id == "ara" ? ["아라"] : ["이브"]) }),
            choice("cloud_voice_service", SettingsRowNames.cloudVoiceService.spoken, CloudVoice.providerKey, "",
                   [SettingOption("", "사용 안 함", aliases: ["없음", "끄기", "끔"])]
                   + CloudVoiceProvider.allCases.map { SettingOption($0.rawValue, $0.title, aliases: $0 == .elevenLabs ? ["일레븐랩스"] : $0 == .typecast ? ["타입캐스트"] : $0 == .xAI ? ["엑스에이아이", "그록", "grok"] : ["오픈에이아이"]) }),
            SettingSpec(id: "cloud_voice", label: SettingsRowTitle.cloudVoice, risk: .direct, kind: .identifier(defaultValue: ""),
                        dynamicKey: { CloudVoiceProvider(rawValue: UserDefaults.standard.string(forKey: CloudVoice.providerKey) ?? "").map(CloudVoice.voiceKey) },
                        options: {
                            CloudVoiceProvider(rawValue: UserDefaults.standard.string(forKey: CloudVoice.providerKey) ?? "")?
                                .fixedVoices?.map { SettingOption($0, $0) } ?? []
                        },
                        unavailable: "외부 목소리 서비스를 먼저 골라 주세요 (cloud_voice_service)."),
            toggle("cortex_auto_route", SettingsRowTitle.cortexAutoRoute, CortexConfig.autoRouteSetting),
            choice("conversation_model", SettingsRowTitle.conversationModel, ModelPreferences.conversationSetting,
                   ModelPreferences.conversationChoices.map {
                       let aliases: [String]
                       switch $0 {
                       case .gpt: aliases = ["지피티", "chatgpt", "챗지피티"]
                       case .claude: aliases = ["클로드"]
                       case .antigravity: aliases = ["안티그래비티", "antigravity", "제미나이", "gemini", "네온", "neon", "agy"]
                       case .local: aliases = ["로컬", "local", "ds4"]
                       }
                       return SettingOption($0.rawValue, $0.title, aliases: aliases)
                   },
                   risk: .confirm, followUp: SettingsRegistry.followActiveConversationEngine),
            SettingSpec(id: "local_model", label: SettingsRowNames.localModel.spoken, risk: .confirm, kind: .choice(defaultValue: LocalModels.remoteID),
                        dynamicKey: { LocalModels.selectedKey },
                        options: { LocalModels.all().map { SettingOption($0.id, $0.name, aliases: [$0.model]) } }),
            choice("coding_tool", SettingsRowTitle.codingTool, ModelPreferences.codingSetting,
                   ModelPreferences.Coding.allCases.map { SettingOption($0.rawValue, $0.title, aliases: $0 == .codex ? ["코덱스"] : ["클로드", "클로드 코드", "claude"]) },
                   risk: .confirm),
            toggle("deep_reasoning", SettingsRowNames.deepReasoning.spoken, ModelPreferences.deepReasoning),
            toggle("darvis_self", SettingsRowNames.darvisSelf.spoken, DarvisSelfCore.enabledSetting),
            locked("approval_rules", SettingsRowTitle.approvalRules, page: .permissions),
            locked("macos_permissions", "macOS 권한(마이크·손쉬운 사용·화면 기록)", page: .permissions),
            locked("phone_sharing", SettingsRowTitle.phoneSharing, page: .connections),
            locked("chrome_registration", SettingsRowNames.chromeRegistration.spoken, page: .connections),
            locked("coding_project_folder", SettingsRowNames.codingProjectFolder.spoken, page: .connections),
            locked("api_keys", "API 키", page: .voice),
            locked("dasks_board", SettingsRowNames.dasksBoard.spoken, page: .machines),
            locked("add_local_model", "로컬 모델 추가", page: .models),
            locked("shortcuts", "단축키", page: .shortcuts)
        ]
        specs.insert(contentsOf: displays.map { choice($0.id, $0.label, $0.setting, looks) },
                     at: specs.firstIndex { $0.id == "glass_intensity" }!)
        if guest { specs.removeAll { $0.id == "conversation_model" || $0.id == "coding_tool" || $0.id == "local_model" } }
        if guest { specs.removeAll { $0.id == "dasks_board" || $0.id == "add_local_model" } }
        if guest { specs.removeAll { $0.id == "darvis_self" } }
        if guest { specs.removeAll { $0.id == "call_xai_realtime" || $0.id == "cortex_tts_voice" || $0.id == "cortex_auto_route" } }
        if !guest {
            specs.insert(choice("speech_recognition", SettingsRowTitle.speechRecognition, ModelPreferences.speechSetting, speechOptions, followUp: keepOneLanguage),
                         at: specs.firstIndex { $0.id == "deep_reasoning" }!)
        }
        return specs
    }

    nonisolated static func voice(_ id: String, _ label: String, language: String, guest: Bool, qwen: String) -> SettingSpec {
        SettingSpec(id: id, label: label, risk: .direct, kind: .voice(defaultValue: ""), dynamicKey: { ReplyVoices.key(language) }, options: {
            var options = [SettingOption("", "자동", aliases: ["기본", "auto"]),
                           SettingOption(ReplyVoices.system, "Mac 시스템 음성 (Siri 포함)", aliases: ["시스템 음성", "시스템", "Siri", "시리"])]
            if language == "ko-KR" && !guest {
                options.append(SettingOption(qwen, "맑고 부드러운 중고음 · Qwen", aliases: ["Qwen", "큐웬"]))
            }
            if let cloud = CloudVoice.current() {
                options.append(SettingOption(CloudVoice.voiceID, "외부 목소리 · \(cloud.title)", aliases: ["외부 목소리", cloud.title]))
            }
            options += ReplyVoices.choices(for: language).map { SettingOption($0.identifier, ReplyVoices.label($0), aliases: [$0.name]) }
            return options
        })
    }
}
