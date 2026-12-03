import SwiftUI
import AppKit
import DarvisCore
import DarvisUI

struct DictationStyleSettings: View {
    @State private var styles: DictationStyles
    @State private var typedBundleID = ""
    @State private var addStyle: DictationStyle = .terse
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _styles = State(initialValue: DictationStyles.load(defaults))
    }

    var body: some View {
        Section {
            ForEach(styles.rules) { rule in
                LabeledContent {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Picker("문체", selection: Binding(get: { rule.style }, set: { style in change { $0.setStyle(style, for: rule.bundleID) } })) {
                            ForEach(DictationStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button("지우기", role: .destructive) { change { $0.remove(rule.bundleID) } }
                    }
                } label: {
                    Text(rule.name)
                    Text(rule.bundleID).textSelection(.enabled)
                }
            }
            LabeledContent("그 밖의 앱", value: DictationStyle.passthrough.title)
            LabeledContent {
                HStack(spacing: DarvisSpace.compact.value) {
                    Menu("앱 고르기") {
                        ForEach(Self.runningApps(), id: \.bundleID) { app in
                            Button(app.name) { add(bundleID: app.bundleID, name: app.name) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    TextField("번들 ID", text: $typedBundleID, prompt: Text("또는 번들 ID")).labelsHidden().frame(width: 140)
                    Picker("문체", selection: $addStyle) {
                        ForEach(DictationStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("추가") { add(bundleID: typedBundleID, name: typedBundleID); typedBundleID = "" }
                        .disabled(typedBundleID.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } label: {
                Text("규칙 추가")
            }
            Button(SettingsRowTitle.restoreDefaults) { change { $0 = .seed } }
                .disabled(styles == .seed)
        } header: {
            Text(SettingsRowTitle.dictationStyle)
        } footer: {
            Text("받아쓰기는 늘 이 Mac에서 듣기 · 문체도 이 Mac에서 바꿈")
        }
    }

    private func change(_ edit: (inout DictationStyles) -> Void) {
        edit(&styles)
        styles.save(defaults)
    }

    private func add(bundleID: String, name: String) {
        change { $0.upsert(DictationStyleRule(bundleID: bundleID, name: name, style: addStyle)) }
    }

    private static func runningApps() -> [(bundleID: String, name: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? $0) } }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
}
