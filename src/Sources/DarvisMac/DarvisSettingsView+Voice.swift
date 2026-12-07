import Combine
import SwiftUI
import AppKit
import EventKit
import DarvisCore
import DarvisHost
import DarvisUI

extension DarvisSettingsView {
    func choiceTitle(_ title: String, available: Bool?) -> String {
        available == false ? "\(title) · 끊김" : title
    }

    private func caption(for choice: ModelPreferences.Speech) -> String? {
        switch choice {
        case .remote, .mac: nil
        case .xai: XAIKey.isSaved(defaults) ? "xAI 키 저장됨" : "xAI 키 필요"
        }
    }

    static let dasksModel: DasksTurnsModel = CommandLine.arguments.contains { $0.hasPrefix("--render") }
        ? DasksTurnsModel(previewTurns: []) : .shared

    @ViewBuilder var voiceSettings: some View {
        if !DarvisProfile.hearsOnThisMacOnly {
            let speech = Binding(get: { shownSpeech }, set: { speechModel = $0.rawValue })
            Section {
                Picker(selection: speech) {
                    ForEach(ModelPreferences.speechChoices) { option in
                        let label = option == .remote && isCortexActive ? "Cortex (Qwen3-ASR)" : option.title(defaults: defaults)
                        Text(choiceTitle(label, available: availability?.available(option))).tag(option)
                    }
                } label: {
                    Text(SettingsRowTitle.speechRecognition)
                    if let caption = caption(for: speech.wrappedValue) { Text(caption) }
                }
                if speech.wrappedValue == .xai { ServiceKeyRow(provider: .xAI, defaults: defaults) }
            } header: {
                Text("듣기")
            }
            .onChange(of: speechModel) {
                keepOneLanguageOnMac()
                Task { await checkConnections() }
            }
        }
        Section {
            if listensForOneLanguage {
                Picker(SettingsRowTitle.listeningLanguages, selection: Binding(
                    get: { speechLanguages.first ?? SpeechLanguages.current(defaults)[0] },
                    set: { code in
                        SpeechLanguages.save([code], to: defaults)
                        speechLanguages = SpeechLanguages.current(defaults)
                    })) {
                    ForEach(SpeechLanguages.options, id: \.code) { option in Text(option.title).tag(option.code) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            } else {
                let primary = SpeechLanguages.options.filter { ["ko", "en"].contains($0.code) || speechLanguages.contains($0.code) }
                let extra = SpeechLanguages.options.filter { !["ko", "en"].contains($0.code) && !speechLanguages.contains($0.code) }
                ForEach(primary, id: \.code) { option in
                    languageToggle(option)
                }
                if !extra.isEmpty {
                    DisclosureGroup("다른 언어") {
                        ForEach(extra, id: \.code) { option in
                            languageToggle(option)
                        }
                    }
                }
            }
        } header: {
            Text(listensForOneLanguage ? SettingsRowTitle.listeningLanguages : SettingsRowTitle.listeningLanguages + " · 여러 개 선택")
        } footer: {
            if isCortexActive, shownSpeech == .remote {
                Text("Cortex 자동 감지 · 받아쓰기·대체 인식용").foregroundStyle(.darvisSecondary)
            }
        }
        .onReceive(languageChanges) { _ in refreshLanguages() }
        Section {
            Toggle(SettingsRowTitle.replyByVoice, isOn: $model.voiceRepliesEnabled)
            Toggle(isOn: $model.speaksOpeningOnly) {
                Text(SettingsRowTitle.speakOpeningOnly)
                if !model.voiceRepliesEnabled { autoLocked("음성으로 답하기 꺼짐") }
            }
            .disabled(!model.voiceRepliesEnabled)
            if isCortexActive {
                CortexVoicePicker(defaults: defaults)
                    .disabled(!model.voiceRepliesEnabled || model.isListening || model.isPreparingSpeech || model.isFinishingSpeech || model.isDemo)
            }
            ForEach(ReplyVoices.languages, id: \.self) { language in
                ReplyVoicePicker(language: language, model: model, defaults: defaults)
                    .disabled(!model.voiceRepliesEnabled || model.isListening || model.isPreparingSpeech || model.isFinishingSpeech || model.isDemo)
            }
            Button {
                if model.isSpeaking { model.stopSpeaking() } else { model.previewVoiceReply() }
            } label: {
                Label(model.isSpeaking ? "읽기 중지" : "목소리 들어보기",
                      systemImage: model.isSpeaking ? "stop.fill" : "speaker.wave.2")
            }
            .disabled(!model.voiceRepliesEnabled || model.isListening || model.isPreparingSpeech || model.isFinishingSpeech || model.isDemo)
        } header: {
            Text("음성 답변")
        }
        if !DarvisProfile.isGuest {
            Section {
                Picker(selection: $callXAIRealtime) {
                    Text(isCortexActive ? "Cortex (\(cortexTTSVoiceTitle))" : "Darvis 기본").tag(false)
                    Text("xAI 실시간 (Grok)").tag(true)
                } label: {
                    Text(SettingsRowNames.callVoiceOnVoicePage.screen)
                }
                if callXAIRealtime, speechModel != ModelPreferences.Speech.xai.rawValue { ServiceKeyRow(provider: .xAI, defaults: defaults) }
            } header: {
                Text("통화 음성")
            } footer: {
                if !callEnabled { Text("통화 창 꺼짐 · 통화 페이지에서 켜기").foregroundStyle(.darvisSecondary) }
            }
        }
        CloudVoiceSettings(defaults: defaults)
    }

    private func languageToggle(_ option: (code: String, title: String, locale: String)) -> some View {
        Toggle(option.title, isOn: Binding(
            get: { speechLanguages.contains(option.code) },
            set: { on in
                var next = SpeechLanguages.current(defaults).filter { $0 != option.code }
                if on { next += [option.code] }
                if !next.isEmpty { SpeechLanguages.save(next, to: defaults) }
                speechLanguages = SpeechLanguages.current(defaults)
            }))
            .disabled(speechLanguages == [option.code])
    }

    func characterSwatch(_ preset: (name: String, color: DarvisRGB)) -> some View {
        let selected = DarvisCharacterColor.body(characterColor) == preset.color
        return Button { characterColor = preset.color.hex } label: {
            VStack(spacing: DarvisSpace.tight.value) {
                Circle().fill(preset.color.color())
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.6), lineWidth: 0.5))
                    .frame(width: 22, height: 22)
                    .darvisPadding(.tight)
                    .overlay(Circle().strokeBorder(selected ? DarvisTheme.accent(for: colorScheme) : .clear, lineWidth: 2))
                Text(preset.name).font(.caption)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("캐릭터 색 \(preset.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(preset.name)
    }

}

private struct CortexVoicePicker: View {
    @AppStorage private var voice: String
    @AppStorage private var koVoice: String

    init(defaults: UserDefaults) {
        _voice = AppStorage(wrappedValue: CortexConfig.defaultTTSVoice, CortexConfig.ttsVoiceKey, store: defaults)
        _koVoice = AppStorage(wrappedValue: "", ReplyVoices.key("ko-KR"), store: defaults)
    }

    var body: some View {
        Picker(selection: $voice) {
            ForEach(CortexConfig.ttsVoiceChoices, id: \.id) { choice in
                Text(verbatim: choice.title).tag(choice.id)
            }
        } label: {
            Text("Cortex 목소리 (Drama-3)")
            if !koVoice.isEmpty && koVoice != QwenSpeechOutput.voiceID {
                Text("자동 선택 시 사용")
            }
        }
        .pickerStyle(.segmented)
    }
}
