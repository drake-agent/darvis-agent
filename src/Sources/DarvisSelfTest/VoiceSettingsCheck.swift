import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

func voiceSettingsCheck() async throws {
    let suiteName = "darvis-voice-settings-check-\(UUID().uuidString)"
    guard let suite = ScratchDefaults.suite(suiteName) else { throw CheckError.failed("isolated defaults suite") }
    defer { ScratchDefaults.discard(suiteName) }
    let pages = LockedBox<[String]>([])
    let oneLanguage = LockedBox(false)
    let reduceTransparency = LockedBox(false)
    nonisolated(unsafe) let store = suite
    let keepOne: @Sendable (String, SettingsStore) -> [(key: String, value: Any?)] = { value, store in
        guard value == "mac" else { return [] }
        let current = SpeechLanguages.parse(store.read(SpeechLanguages.key) as? String)
        return current.count > 1 ? [(SpeechLanguages.key, current[0])] : []
    }
    let specs: [SettingSpec] = [
        SettingSpec(id: "agent_work_mode", label: "에이전트 작업 모드", risk: .direct, kind: .toggle(defaultValue: false), key: AgentWork.enabledKey),
        SettingSpec(id: "external_monitor", label: "외부 모니터에 노치", risk: .direct, kind: .choice(defaultValue: "always"), key: NotchVisibility.externalKey,
                    options: NotchVisibility.External.allCases.map { SettingOption($0.rawValue, $0.title) }),
        SettingSpec(id: "glass_intensity", label: "유리 레벨", risk: .direct,
                    kind: .fraction(defaultValue: 0.55, step: 0.05, more: ["투명", "연하게"], less: ["진하게", "불투명"]), key: "darvis.notch.glassIntensity"),
        SettingSpec(id: "character_color", label: "캐릭터 색", risk: .direct, kind: .color(defaultValue: "#171820"), key: "darvis.character.color",
                    options: [SettingOption("#171820", "밤"), SettingOption("#4A3A78", "보라")]),
        SettingSpec(id: "korean_voice", label: "한국어 목소리", risk: .direct, kind: .voice(defaultValue: ""), key: "darvis.voice.ko-KR",
                    options: [SettingOption("", "자동", aliases: ["기본"]),
                              SettingOption("system", "Mac 시스템 음성 (Siri 포함)", aliases: ["시스템 음성", "시스템", "Siri"]),
                              SettingOption("com.apple.voice.enhanced.ko-KR.Yuna", "Yuna · 향상", aliases: ["Yuna"]),
                              SettingOption("com.apple.voice.premium.ko-KR.Yuna", "Yuna · 프리미엄", aliases: ["Yuna"]),
                              SettingOption("com.apple.voice.compact.ko-KR.Minsu", "Minsu", aliases: ["Minsu"])]),
        SettingSpec(id: "listening_languages", label: "알아들을 언어", risk: .direct, kind: .languages, key: SpeechLanguages.key),
        SettingSpec(id: "speech_recognition", label: "음성 인식", risk: .direct, kind: .choice(defaultValue: "studio"), key: ModelPreferences.speechKey,
                    options: ModelPreferences.Speech.allCases.map { SettingOption($0.rawValue, $0.title, aliases: $0 == .xai ? ["xai", "grok", "그록"] : []) },
                    followUp: keepOne),
        SettingSpec(id: "conversation_model", label: "대화 모델", risk: .confirm, kind: .choice(defaultValue: "gpt"), key: ModelPreferences.conversationKey,
                    options: ModelPreferences.Conversation.allCases.map { SettingOption($0.rawValue, $0.title, aliases: $0 == .claude ? ["클로드"] : ($0 == .local ? ["로컬"] : [])) },
                    followUp: SettingsRegistry.followActiveConversationEngine),
        SettingSpec(id: "hide_from_capture", label: "화면 캡처에서 노치 숨기기", risk: .confirm, kind: .toggle(defaultValue: false), key: "darvis.notch.hideFromCapture"),
        SettingSpec(id: "approval_rules", label: "자동 허용 규칙", risk: .critical, kind: .locked(page: "권한"), key: nil),
        SettingSpec(id: "api_keys", label: "API 키", risk: .critical, kind: .locked(page: "음성"), key: nil)
    ]
    let registry = SettingsRegistry(specs: specs, store: .defaults(suite), oneLanguage: { oneLanguage.value },
                                    reduceTransparency: { reduceTransparency.value }, openPage: { page in pages.mutate { $0.append(page) } })
    func snapshot() -> [String: String] {
        store.dictionaryRepresentation().filter { key, _ in key.hasPrefix("darvis.") }.mapValues { "\($0)" }
    }
    func change(_ id: String, _ value: String) async -> String { await registry.perform(.change(setting: id, value: value)) }

    try require(try ConversationTools.parse("change_setting", arguments: #"{"setting":"agent_work_mode","value":"켜줘"}"#)
                == .settings(.change(setting: "agent_work_mode", value: "켜줘")), "change_setting parses setting and value")
    try require(try ConversationTools.parse("undo_setting", arguments: nil) == .settings(.undo), "undo_setting parses with no arguments")
    try require(try ConversationTools.parse("setting_options", arguments: ["setting": "korean_voice"]) == .settings(.options(setting: "korean_voice"))
                && ConversationTools.parse("setting_options", arguments: ["setting": ""]) == .settings(.options(setting: "")),
                "setting_options parses an id or an empty string")
    try require((try? ConversationTools.parse("change_setting", arguments: ["setting": "x", "value": "1", "key": "darvis.anything"])) == nil
                && (try? ConversationTools.parse("change_setting", arguments: ["setting": "x"])) == nil
                && (try? ConversationTools.parse("change_setting", arguments: ["setting": " ", "value": "1"])) == nil,
                "change_setting refuses extra keys (no raw key writes), a missing value and a blank id")
    try require(Set(ConversationTools.settingsNames).isDisjoint(with: ConversationTools.names), "settings tools are not in the always-offered list")
    let plainNames = ConversationTools().lunaDefinitions.compactMap { $0["name"] as? String }
    let tools = ConversationTools(settings: registry)
    let settingNames = tools.lunaDefinitions.compactMap { $0["name"] as? String }
    let mcpNames = tools.mcpDefinitions.compactMap { $0["name"] as? String }
    try require(plainNames == ConversationTools.names && settingNames == ConversationTools.names + ConversationTools.settingsNames
                && mcpNames == settingNames, "settings tools are offered to ChatGPT and Claude only when the host passes a registry")
    do { _ = try await ConversationTools().perform(.settings(.undo)); throw CheckError.failed("settings call without a registry must fail") }
    catch DarvisError.unsupported(_) { print("PASS: a settings call without a registry is refused") }

    var before = snapshot()
    try await require(tools.approval(for: .settings(.change(setting: "agent_work_mode", value: "켜줘")))?.irreversible == "change_setting",
                "a direct setting asks the irreversible card")
    let turnedOn = try await tools.perform(.settings(.change(setting: "agent_work_mode", value: "켜줘")))
    try require(suite.bool(forKey: AgentWork.enabledKey) && turnedOn == "에이전트 작업 모드: 끔 → 켬", "에이전트 작업 모드 켜줘 applies at once (\(turnedOn))")
    try require(await change("agent_work_mode", "on").contains("이미"), "turning on what is on writes nothing new")

    for (word, expected) in [("꺼", false), ("on", true), ("사용 안 함", false), ("켜기", true), ("off", false), ("true", true)] {
        _ = await change("agent_work_mode", word)
        try require(suite.bool(forKey: AgentWork.enabledKey) == expected, "‘\(word)’ means \(expected ? "on" : "off")")
    }
    before = snapshot()
    let unclear = await change("agent_work_mode", "글쎄")
    try require(snapshot() == before && unclear.contains("바꾸지 않았어요"), "an unclear on/off word changes nothing (\(unclear))")

    _ = await change("external_monitor", "쓸 때만")
    try require(suite.string(forKey: NotchVisibility.externalKey) == "active", "외부 모니터에 노치 ‘쓸 때만’ stores active")
    _ = await change("외부 모니터에 노치", "never")
    try require(suite.string(forKey: NotchVisibility.externalKey) == "never", "a raw value and the Korean label as the setting name work")
    before = snapshot()
    let badChoice = await change("external_monitor", "가운데")
    try require(snapshot() == before && badChoice.contains("말할 때만") && badChoice.contains("항상"), "an unknown choice lists what is allowed")

    _ = await change("glass_intensity", "좀 더 진하게")
    try require(abs(suite.double(forKey: "darvis.notch.glassIntensity") - 0.4) < 0.0001, "더 진하게 from the default 55% gives 40%")
    for _ in 0..<4 { _ = await change("glass_intensity", "더 진하게") }
    try require(suite.double(forKey: "darvis.notch.glassIntensity") == 0, "더 진하게 clamps at 0%")
    _ = await change("glass_intensity", "93")
    try require(abs(suite.double(forKey: "darvis.notch.glassIntensity") - 0.95) < 0.0001, "93 is read as percent and snapped to 95%")
    _ = await change("glass_intensity", "더 투명하게")
    try require(suite.double(forKey: "darvis.notch.glassIntensity") == 1, "더 투명하게 clamps at 100%")
    _ = await change("glass_intensity", "더 불투명하게")
    try require(abs(suite.double(forKey: "darvis.notch.glassIntensity") - 0.85) < 0.0001,
                "더 불투명하게 lowers (불투명 is not also read as 투명)")
    _ = await change("glass_intensity", "0.3")
    try require(abs(suite.double(forKey: "darvis.notch.glassIntensity") - 0.3) < 0.0001, "0.3 is a fraction")
    before = snapshot()
    _ = await change("glass_intensity", "150")
    try require(snapshot() == before, "out-of-range glass changes nothing")
    reduceTransparency.set(true)
    let reduced = await change("glass_intensity", "더 투명하게")
    try require(snapshot() == before && reduced.contains("투명도 줄이기"), "glass is not changed while macOS reduces transparency")
    reduceTransparency.set(false)

    _ = await change("character_color", "보라")
    try require(suite.string(forKey: "darvis.character.color") == "#4A3A78", "a preset colour by name")
    _ = await change("character_color", "1e2a5a")
    try require(suite.string(forKey: "darvis.character.color") == "#1E2A5A", "a hex colour is normalised to #RRGGBB")
    before = snapshot()
    _ = await change("character_color", "무지개")
    try require(snapshot() == before, "an unknown colour changes nothing")

    let system = await change("korean_voice", "시스템 음성으로")
    try require(suite.string(forKey: "darvis.voice.ko-KR") == "system", "목소리 시스템 음성으로 picks the Mac system voice (\(system))")
    before = snapshot()
    let ambiguous = await change("korean_voice", "yuna")
    try require(snapshot() == before && ambiguous.contains("Yuna · 향상") && ambiguous.contains("Yuna · 프리미엄"),
                "two matching voices change nothing and list both (\(ambiguous))")
    let none = await change("korean_voice", "차분한 남자 목소리")
    try require(snapshot() == before && none.contains("Minsu"), "no matching voice changes nothing and lists the voices")
    _ = await change("korean_voice", "minsu")
    try require(suite.string(forKey: "darvis.voice.ko-KR") == "com.apple.voice.compact.ko-KR.Minsu", "a unique voice name is applied")
    let options = await registry.perform(.options(setting: "korean_voice"))
    try require(options.contains("Minsu") && options.contains("지금: Minsu"), "setting_options lists voices and the current one")
    let list = await registry.perform(.options(setting: ""))
    try require(list.contains("agent_work_mode") && list.contains("자동 허용 규칙") && !list.contains("approval_rules("), "an empty setting_options lists the ids")

    _ = await registry.perform(.undo)
    try require(suite.string(forKey: "darvis.voice.ko-KR") == "system", "undo restores the previous voice")
    _ = await registry.perform(.undo)
    try require(suite.object(forKey: "darvis.voice.ko-KR") == nil, "undo of the first change removes the key again (back to the default)")

    try await require(tools.approval(for: .settings(.change(setting: "conversation_model", value: "클로드")))?.command == "설정 바꾸기: 대화 모델 → Claude",
                "a confirm-class change asks on screen")
    try await require(tools.approval(for: .settings(.change(setting: "conversation_model", value: "아무거나"))) == nil,
                "an invalid value is refused without asking")
    before = snapshot()
    let declined = try await tools.performConfirmed(.settings(.change(setting: "conversation_model", value: "claude")), confirm: { _ in .declined })
    let expired = try await tools.performConfirmed(.settings(.change(setting: "hide_from_capture", value: "켜")), confirm: { _ in .expired })
    try require(snapshot() == before && declined == ConversationTools.declined && expired == ConversationTools.expired,
                "a declined or expired confirmation changes nothing")
    do { _ = try await tools.performConfirmed(.settings(.change(setting: "conversation_model", value: "claude")), confirm: nil)
         throw CheckError.failed("a confirm-class change without a screen must not run") }
    catch DarvisError.unsupported(_) { try require(snapshot() == before, "a confirm-class change with no screen to ask is refused") }
    let accepted = try await tools.performConfirmed(.settings(.change(setting: "conversation_model", value: "claude")), confirm: { _ in .accepted })
    try require(suite.string(forKey: ModelPreferences.conversationKey) == "claude" && accepted == "대화 모델: GPT → Claude",
                "an accepted confirmation applies the change (\(accepted))")
    let agentModeBefore = suite.object(forKey: AgentWork.enabledKey)
    _ = try await tools.performConfirmed(.settings(.change(setting: "agent_work_mode", value: suite.bool(forKey: AgentWork.enabledKey) ? "끄" : "켜")),
                                         confirm: { _ in .accepted })
    try require(suite.object(forKey: AgentWork.enabledKey) as? Bool != agentModeBefore as? Bool, "the direct change on top applied")
    try await require(tools.approval(for: .settings(.undo))?.irreversible == "undo_setting", "undo asks the irreversible card")
    async let firstUndo = tools.performConfirmed(.settings(.undo), confirm: { _ in .accepted })
    async let secondUndo = tools.performConfirmed(.settings(.undo), confirm: { _ in .accepted })
    let undos = try await [firstUndo, secondUndo]
    try require(suite.string(forKey: ModelPreferences.conversationKey) == "claude" && isSame(suite.object(forKey: AgentWork.enabledKey), agentModeBefore),
                "parallel undos revert only the direct change; the model stays (\(undos))")
    try require(undos.contains { ($0.contains("확인이 필요한 설정") && $0.contains("change_setting")) || $0 == ConversationTools.changedMeanwhile },
                "the second undo reverts nothing: a confirm-class undo is refused, a stale undo card changed meanwhile (\(undos))")
    let refusedUndo = try await tools.performConfirmed(.settings(.undo), confirm: { _ in .accepted })
    try require(refusedUndo.contains("확인이 필요한 설정") && refusedUndo.contains("change_setting") && suite.string(forKey: ModelPreferences.conversationKey) == "claude",
                "a confirm-class undo is refused and points to change_setting (\(refusedUndo))")
    let back = try await tools.performConfirmed(.settings(.change(setting: "conversation_model", value: "gpt")), confirm: { _ in .accepted })
    try require(suite.string(forKey: ModelPreferences.conversationKey) == "gpt", "changing it back goes through the confirmation (\(back))")

    before = snapshot()
    try await require(tools.approval(for: .settings(.change(setting: "approval_rules", value: "다 허용"))) == nil, "a critical setting is not even offered for confirmation")
    let refused = try await tools.performConfirmed(.settings(.change(setting: "approval_rules", value: "다 허용")), confirm: { _ in .accepted })
    let key = await change("api_keys", "sk-test")
    try require(snapshot() == before && refused.contains("말로 바꿀 수 없어요") && pages.value == ["권한", "음성"] && key.contains("설정 → 음성"),
                "critical settings refuse and open 권한 / 음성 (\(refused))")

    before = snapshot()
    let unknown = await change("darvis.notch.glassIntensity", "1")
    let unknown2 = await change("phone_pairing_secret", "on")
    try require(snapshot() == before && unknown.hasPrefix("그런 설정은 없어요") && unknown2.hasPrefix("그런 설정은 없어요")
                && !unknown.contains("approval_rules"), "an unknown id (even a raw key name) writes nothing")

    _ = await change("listening_languages", "일본어 추가")
    try require(suite.string(forKey: SpeechLanguages.key) == "ko,en,ja", "일본어 추가 adds to ko,en")
    _ = await change("listening_languages", "영어 빼")
    try require(suite.string(forKey: SpeechLanguages.key) == "ko,ja", "영어 빼 removes English")
    _ = await change("listening_languages", "한국어만")
    before = snapshot()
    let last = await change("listening_languages", "한국어 빼")
    try require(snapshot() == before && last.contains("하나 이상"), "the last language cannot be removed")
    _ = await change("listening_languages", "한국어, 영어")
    try require(suite.string(forKey: SpeechLanguages.key) == "ko,en", "a list sets the languages")
    oneLanguage.set(true)
    before = snapshot()
    let two = await change("listening_languages", "한국어랑 일본어")
    try require(snapshot() == before && two.contains("하나만"), "with one-language recognition, two languages are refused")
    _ = await change("listening_languages", "영어 추가")
    try require(suite.string(forKey: SpeechLanguages.key) == "en", "with one-language recognition, turning one on replaces the other")
    oneLanguage.set(false)
    _ = await change("listening_languages", "ko,en")
    _ = await change("speech_recognition", "이 Mac")
    try require(suite.string(forKey: ModelPreferences.speechKey) == "mac" && suite.string(forKey: SpeechLanguages.key) == "ko",
                "switching recognition to this Mac keeps only the first language")
    _ = await registry.perform(.undo)
    try require(suite.object(forKey: ModelPreferences.speechKey) == nil && suite.string(forKey: SpeechLanguages.key) == "ko,en",
                "one undo restores both the recognizer and the languages")
    _ = await change("speech_recognition", "그록")
    try require(suite.string(forKey: ModelPreferences.speechKey) == "xai" && suite.string(forKey: SpeechLanguages.key) == "ko,en",
                "switching recognition to xAI (Grok) keeps all chosen languages")
    _ = await registry.perform(.undo)
    try require(suite.object(forKey: ModelPreferences.speechKey) == nil, "undo removes the xAI choice again")

    let allowed = Set(specs.compactMap { $0.key() })
    try require(Set(snapshot().keys).isSubset(of: allowed), "only keys named by the registry were written (\(snapshot().keys.sorted()))")

    let activeChain = UUID()
    let choices = ConversationModelChoice(defaults: suite)
    _ = choices.bind(chain: activeChain, firstTurn: true, requested: nil, settings: .claude)
    try require(choices.stored(activeChain) == .claude && !choices.picked(activeChain), "active chain starts bound to Claude from Settings")
    let movedToGPT = try await ConversationTurn.$chain.withValue(activeChain) {
        try await tools.performConfirmed(.settings(.change(setting: "conversation_model", value: "gpt")), confirm: { _ in .accepted })
    }
    try require(movedToGPT == "대화 모델: Claude → GPT" && choices.stored(activeChain) == .gpt && choices.isSupersededPhonePick(.claude, for: activeChain),
                "switching an active Claude chain when global is already GPT reports Claude → GPT and supersedes stale Claude phone pick (\(movedToGPT))")
    let switched = try await ConversationTurn.$chain.withValue(activeChain) {
        try await tools.performConfirmed(.settings(.change(setting: "conversation_model", value: "로컬")), confirm: { _ in .accepted })
    }
    let resolvedAfter = choices.resolution(chain: activeChain, firstTurn: false, settings: .local, requested: nil)
    try require(suite.string(forKey: ModelPreferences.conversationKey) == "local"
                && choices.stored(activeChain) == .local && choices.picked(activeChain)
                && choices.isSupersededPhonePick(.claude, pickedAt: Date().addingTimeInterval(-60), for: activeChain)
                && choices.isSupersededPhonePick(.gpt, pickedAt: nil, for: activeChain)
                && !choices.isSupersededPhonePick(.claude, pickedAt: Date().addingTimeInterval(60), for: activeChain)
                && !choices.isSupersededPhonePick(.antigravity, for: activeChain)
                && resolvedAfter.engine == .local,
                "changing conversation_model inside a conversation updates its bound engine immediately, blocks stale phone picks, and honors newer explicit re-picks (\(switched))")

    try await oldSettingNamesCheck()

    for phrase in ["에이전트 작업 모드 켜줘", "유리 더 진하게 해줘", "유리 좀 더 진하게", "목소리 시스템 음성으로 바꿔줘", "목소리 시스템 음성으로 바꿔"] {
        let taken = [
            ((try? AgentCommand.parse(phrase)) ?? nil) != nil ? "AgentCommand" : nil,
            ((try? AppControlCommand.parse(phrase)) ?? nil) != nil ? "AppControl" : nil,
            ((try? LaunchableApp.parse(phrase)) ?? nil) != nil ? "LaunchableApp" : nil,
            ((try? CalculationCommand.parse(phrase)) ?? nil) != nil ? "Calculation" : nil,
            MissionCommand.parse(phrase) != nil ? "Mission" : nil,
            ((try? BrowserCommand.parse(phrase)) ?? nil) != nil ? "Browser" : nil,
            ((try? WebReadCommand.parse(phrase)) ?? nil) != nil ? "WebRead" : nil,
            ((try? ResearchCommand.parse(phrase)) ?? nil) != nil ? "Research" : nil,
            ChromeTabCommand.matches(phrase) ? "ChromeTab" : nil,
            CodingCommand.matches(phrase) ? "Coding" : nil,
            WorkPlanCommand.parse(phrase) != nil ? "WorkPlan" : nil,
            WorkPlanSuggestion.shouldSuggest(phrase) ? "WorkPlanSuggestion" : nil,
            FastIntent.match(phrase) != nil ? "FastIntent" : nil,
            AgentWorkIntent.isCodingWork(phrase, isQuestion: CodingCommand.isQuestion(phrase)) ? "AgentWorkIntent" : nil
        ].compactMap { $0 }
        try require(taken.isEmpty, "‘\(phrase)’ goes to the conversation (taken by: \(taken))")
    }
    print("VOICE_SETTINGS_CHECK_OK")
}

// Real case: after the Settings rows were renamed, "노치 옆 방울 꺼 줘" answered 그런 설정은 없어요.
/// A setting's old name reaches it through change_setting and setting_options exactly as its id does (same key and value
/// written, same reply, same undo entry), replies keep the current label, and the real registry carries the old names.
private func oldSettingNamesCheck() async throws {
    let suiteName = "darvis-old-setting-names-check-\(UUID().uuidString)"
    guard let suite = ScratchDefaults.suite(suiteName) else { throw CheckError.failed("isolated defaults suite") }
    defer { ScratchDefaults.discard(suiteName) }
    let rows: [(id: String, label: String, old: String, key: String)] = [
        ("notch_bubbles", "노치 알림", "노치 옆 방울", "darvis.check.notchBubbles"),
        ("bubble_bar", "알림을 누르면 노치에서 바로 처리", "방울을 누르면 노치에서 바로 처리", "darvis.check.bubbleBar"),
        ("worker_chips", "노치 작업 표시", "노치 일꾼 칩", "darvis.check.workerChips"),
    ]
    let specs = rows.map {
        SettingSpec(id: $0.id, label: $0.label, risk: .direct, kind: .toggle(defaultValue: true), key: $0.key, aliases: [$0.old])
    }
    let registry = SettingsRegistry(specs: specs, store: .defaults(suite), oneLanguage: { false },
                                    reduceTransparency: { false }, openPage: { _ in })
    nonisolated(unsafe) let store = suite
    func snapshot() -> [String: String] {
        store.dictionaryRepresentation().filter { key, _ in key.hasPrefix("darvis.") }.mapValues { "\($0)" }
    }

    for row in rows {
        var seen: [(name: String, reply: String, stored: String, undo: String, options: String)] = []
        for name in [row.id, row.label, row.old, "  \(row.old) "] {
            store.removeObject(forKey: row.key)
            let reply = await registry.perform(.change(setting: name, value: "꺼"))
            let undo = await MainActor.run { registry.pin(.undo)?.line ?? "" }
            let options = await registry.perform(.options(setting: name))
            seen.append((name, reply, "\(store.object(forKey: row.key) ?? "nil")", undo, options))
        }
        let byId = seen[0]
        try require(byId.reply == "\(row.label): 켬 → 끔" && byId.stored == "0", "change_setting \(row.id) turns it off (\(byId.reply))")
        for other in seen.dropFirst() {
            try require(other.reply == byId.reply && other.stored == byId.stored && other.undo == byId.undo && other.options == byId.options,
                        "‘\(other.name)’ acts exactly as \(row.id): \(other) vs \(byId)")
        }
        try require(!byId.reply.contains(row.old) && !byId.undo.contains(row.old) && !byId.options.contains(row.old),
                    "\(row.id) is shown by its current label, never by ‘\(row.old)’")
    }
    let list = await registry.perform(.options(setting: ""))
    try require(!rows.contains { list.contains($0.old) }, "the settings list shows current labels only (\(list))")

    let before = snapshot()
    for name in ["방울", "노치 옆", "일꾼", "노치 옆 방울 칩"] {
        let refused = await registry.perform(.change(setting: name, value: "꺼"))
        try require(refused.hasPrefix("그런 설정은 없어요") && snapshot() == before, "‘\(name)’ matches no setting and writes nothing (\(refused))")
        let options = await registry.perform(.options(setting: name))
        try require(options.hasPrefix("그런 설정은 없어요"), "setting_options ‘\(name)’ is refused (\(options))")
    }

    // The real registry (`VoiceSettings.specs`, in the app target this check cannot link): each setting carries its old name.
    let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized
    let voice = try String(contentsOf: src.appendingPathComponent("DarvisMac/VoiceSettings.swift"), encoding: .utf8)
    for row in rows {
        let lines = voice.split(separator: "\n").filter { $0.contains("(\"\(row.id)\",") }
        try require(lines.count == 1 && lines[0].contains("aliases: [\"\(row.old)\"]"),
                    "VoiceSettings.specs gives \(row.id) the old name ‘\(row.old)’ (\(lines))")
    }
    print("PASS: old setting names reach notch_bubbles, bubble_bar and worker_chips as their ids do")
}

private func isSame(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x as Bool, y as Bool): return x == y
    default: return false
    }
}
