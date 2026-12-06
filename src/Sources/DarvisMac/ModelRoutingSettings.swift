import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

struct CortexAutoRouteRow: View {
    @AppStorage private var autoRoute: Bool

    init(defaults: UserDefaults = .standard) {
        _autoRoute = AppStorage(CortexConfig.autoRouteSetting, store: defaults)
    }

    var body: some View {
        Toggle(isOn: $autoRoute) {
            Text(SettingsRowTitle.cortexAutoRoute)
            Text("Qwen4 · Claude · GPT · Neon 자동 선택")
        }
    }
}

struct ComposerPickResetRow: View {
    let defaults: UserDefaults
    @State private var revision = 0

    var body: some View {
        let _ = revision
        if let summary = currentSummary {
            LabeledContent {
                Button("초기화") {
                    for engine in [ConversationEngine.gpt, .claude] {
                        ConversationModelPick.setModel(nil, for: engine, defaults: defaults)
                        ConversationModelPick.setEffort(nil, for: engine, defaults: defaults)
                    }
                    revision += 1
                }
            } label: {
                Text("대화창 모델 고정")
                Text(summary)
            }
        }
    }

    private var currentSummary: String? {
        var parts: [String] = []
        for engine in [ConversationEngine.gpt, .claude] {
            let modelID = ConversationModelPick.model(for: engine, defaults: defaults)
            let effort = ConversationModelPick.effort(for: engine, defaults: defaults)
            guard modelID != nil || effort != nil else { continue }
            let modelText = modelID.map { "\(engine.title) \(ConversationModelPick.modelTitle($0, engine: engine))" } ?? engine.title
            let effortText = effort.map { ConversationModelPick.effortTitle($0) }
            parts.append([modelText, effortText].compactMap { $0 }.joined(separator: " · "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }
}

struct DarvisSelfStatusGroup: View {
    @State private var state: DarvisSelfState?

    var body: some View {
        DisclosureGroup("본체 상태") {
            if let state {
                if let gen = state.generation {
                    LabeledContent("현재 세대", value: "#\(gen.number) · \(gen.preset.title)")
                    LabeledContent("대화 수", value: "\(gen.turns)회")
                } else {
                    LabeledContent("현재 세대", value: "시작 전")
                }
                LabeledContent("모델 순서", value: state.order.map(\.title).joined(separator: " → "))
                LabeledContent("상시 지시", value: "\(state.instructions.count)개")
            } else {
                Text("기록 없음").foregroundStyle(.darvisSecondary)
            }
        }
        .onAppear { state = loadState() }
    }

    private func loadState() -> DarvisSelfState? {
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--render") }) else { return nil }
        let file = DarvisProfile.supportDirectory.appendingPathComponent(DarvisSelfStore.fileName)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(DarvisSelfState.self, from: data)
    }
}

struct GeneralAdvancedSection: View {
    @AppStorage private var windowSuggest: Bool
    @AppStorage private var weatherCity: String
    @AppStorage private var traceEnabled: Bool

    init(defaults: UserDefaults = .standard) {
        _windowSuggest = AppStorage(wrappedValue: true, WindowTilingSuggestions.enabledKey, store: defaults)
        _weatherCity = AppStorage(wrappedValue: "", Weather.defaultCityKey, store: defaults)
        _traceEnabled = AppStorage(wrappedValue: false, TraceRecorder.enabledKey, store: defaults)
    }

    var body: some View {
        Section {
            DisclosureGroup("고급") {
                Toggle(SettingsRowTitle.windowSuggest, isOn: $windowSuggest)
                LabeledContent(SettingsRowTitle.weatherCity) {
                    TextField("도시", text: $weatherCity, prompt: Text("서울"))
                        .labelsHidden().frame(width: 160) // design-ok:
                }
                Toggle(isOn: $traceEnabled) {
                    Text(SettingsRowTitle.traceRecording)
                    Text("다시 열 때 적용 · 민감 정보 제외")
                }
            }
        }
    }
}
