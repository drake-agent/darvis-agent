import SwiftUI
import AppKit
import DarvisUI

struct CloudVoiceSettings: View {
    @AppStorage private var providerRaw: String
    @State private var voices: [CloudVoiceProvider: [(id: String, name: String)]] = [:]
    @State private var loading = false
    @State private var message: String?
    @State private var keyChanges = 0
    @State private var voiceChanges = 0
    @Environment(\.colorScheme) private var colorScheme
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _providerRaw = AppStorage(wrappedValue: "", CloudVoice.providerKey, store: defaults)
    }

    private var provider: CloudVoiceProvider? { CloudVoiceProvider(rawValue: providerRaw) }

    private func hasKey(_ provider: CloudVoiceProvider) -> Bool {
        _ = keyChanges
        return defaults.bool(forKey: CloudVoice.savedKey(provider))
    }

    var body: some View {
        Section {
            Picker(SettingsRowNames.cloudVoiceService.screen, selection: $providerRaw) {
                Text("사용 안 함").tag("")
                ForEach(CloudVoiceProvider.allCases) { Text($0.title).tag($0.rawValue) }
            }
            if let provider {
                ServiceKeyRow(provider: provider, defaults: defaults) { saved in
                    message = nil
                    keyChanges += 1
                    if !saved { voices[provider] = nil } else if provider.fixedVoices == nil { Task { await load(provider) } }
                }
                .id(provider)
                if hasKey(provider) { voiceRow(provider) }
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
        } header: {
            Text(SettingsRowTitle.cloudVoice)
        }
        .onChange(of: providerRaw) { message = nil }
    }

    @ViewBuilder private func voiceRow(_ provider: CloudVoiceProvider) -> some View {
        let _ = voiceChanges
        let selection = Binding(
            get: { CloudVoice.voice(provider, defaults: defaults) },
            set: {
                defaults.set($0, forKey: CloudVoice.voiceKey(provider))
                voiceChanges += 1
            })
        let list = provider.fixedVoices?.map { (id: $0, name: $0) } ?? (voices[provider] ?? [])
        HStack(spacing: DarvisSpace.compact.value) {
            Picker("목소리", selection: selection) {
                if !list.contains(where: { $0.id == selection.wrappedValue }) {
                    Text(list.isEmpty ? "기본 목소리" : "지금 고른 목소리").tag(selection.wrappedValue)
                }
                ForEach(list, id: \.id) { Text($0.name).tag($0.id) }
            }
            if provider.fixedVoices == nil {
                Button(loading ? "불러오는 중…" : "목록 불러오기") { Task { await load(provider) } }
                    .disabled(loading)
            }
        }
    }

    private func load(_ provider: CloudVoiceProvider) async {
        guard let key = CloudVoiceKeychain.read(provider) else { message = "저장된 키 없음 · 키 다시 저장"; return }
        loading = true
        defer { loading = false }
        do {
            voices[provider] = try await CloudVoiceAPI.voices(provider, key: key)
            message = voices[provider]?.isEmpty == true ? "목소리 없음 · 서비스에서 추가한 뒤 목록 불러오기" : nil
        } catch {
            message = "목록 불러오기 실패 · 키를 확인하고 다시 불러오기 · \(error.localizedDescription)"
        }
    }
}

struct ServiceKeyRow: View {
    let provider: CloudVoiceProvider
    private let defaults: UserDefaults
    private let changed: (Bool) -> Void
    @AppStorage private var saved: Bool
    @State private var draft = ""
    @State private var error: String?
    @Environment(\.colorScheme) private var colorScheme

    init(provider: CloudVoiceProvider, defaults: UserDefaults = .standard, changed: @escaping (Bool) -> Void = { _ in }) {
        self.provider = provider
        self.defaults = defaults
        self.changed = changed
        _saved = AppStorage(wrappedValue: false, CloudVoice.savedKey(provider), store: defaults)
    }

    var body: some View {
        Group {
            if saved {
                LabeledContent("\(provider.title) API 키") {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Label("저장됨", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(DarvisTheme.success(for: colorScheme))
                        Button("지우기", role: .destructive) {
                            do { try CloudVoiceKeychain.delete(provider, defaults: defaults); error = nil; changed(false) }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }
            } else {
                LabeledContent {
                    HStack(spacing: DarvisSpace.compact.value) {
                        SecureField("API 키", text: $draft, prompt: Text("붙여넣기")).labelsHidden().frame(width: 200).onSubmit(save)
                        Button("저장", action: save)
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } label: {
                    Text("\(provider.title) API 키")
                    Link("\(provider.title)에서 키 만들기", destination: provider.keyPage).font(.callout)
                }
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
        }
    }

    private func save() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try CloudVoiceKeychain.save(draft, for: provider, defaults: defaults)
            draft = ""; error = nil
            changed(true)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
