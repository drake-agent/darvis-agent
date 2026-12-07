import SwiftUI
import DarvisCore
import DarvisUI

struct LocalModelSettings: View {
    @AppStorage private var selectedID: String
    @AppStorage private var cortexEnabled: Bool
    @AppStorage private var cortexLLMModel: String
    @State private var models: [LocalModel]
    @State private var adding = false
    @State private var address = ""
    @State private var found: [String] = []
    @State private var foundBase: URL?
    @State private var pickedModel = ""
    @State private var name = ""
    @State private var loading = false
    @State private var message: String?
    @Environment(\.colorScheme) private var colorScheme
    private let defaults: UserDefaults
    private let changed: () -> Void

    private static let presets: [(title: String, address: String)] = [
        ("Ollama", "localhost:11434"), ("LM Studio", "localhost:1234"), ("llama.cpp", "localhost:8080")]

    init(defaults: UserDefaults = .standard, changed: @escaping () -> Void = {}) {
        self.defaults = defaults
        self.changed = changed
        _selectedID = AppStorage(wrappedValue: LocalModels.remoteID, LocalModels.selectedKey, store: defaults)
        _cortexEnabled = AppStorage(CortexConfig.enabledSetting, store: defaults)
        _cortexLLMModel = AppStorage(wrappedValue: "", CortexConfig.llmModelKey, store: defaults)
        _models = State(initialValue: LocalModels.all(defaults))
    }

    var body: some View {
        let cortexOn = !DarvisProfile.isGuest && cortexEnabled && CortexConfig.isEnabled(defaults)
        let cortexModel = cortexLLMModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cortexName = "Cortex · \(cortexModel.isEmpty ? CortexConfig.defaultLLMModel : cortexModel)"
        let displayModels: [LocalModel] = {
            var list = models.map { item in
                item.isRemote && cortexOn ? LocalModel(id: item.id, name: cortexName, baseURL: item.baseURL, model: item.model) : item
            }
            if cortexOn, !list.contains(where: { $0.isRemote }) {
                list.insert(LocalModel(id: LocalModels.remoteID, name: cortexName, baseURL: "", model: CortexConfig.llmModel(defaults: defaults)), at: 0)
            }
            return list
        }()
        let activeID = displayModels.first(where: { $0.id == selectedID })?.id ?? displayModels.first?.id ?? selectedID
        Section {
            if displayModels.isEmpty {
                LabeledContent(SettingsRowNames.localModel.screen, value: "없음")
            } else {
                Picker(selection: Binding(get: { activeID }, set: { selectedID = $0 })) {
                    ForEach(displayModels) { item in
                        Text(item.name).tag(item.id)
                    }
                } label: {
                    Text(SettingsRowNames.localModel.screen)
                    if cortexOn, activeID == LocalModels.remoteID { Text("Cortex HTTP 직결") }
                }
            }
            ForEach(models.filter { !$0.isRemote }) { model in
                LabeledContent {
                    Button("지우기", role: .destructive) {
                        LocalModels.remove(model.id, from: defaults)
                        reload()
                        changed()
                    }
                } label: {
                    Text(model.name)
                    Text("\(model.baseURL) · \(model.model)").textSelection(.enabled)
                }
            }
            if adding { addForm } else {
                Button { adding = true } label: { Label("로컬 모델 추가…", systemImage: "plus") }
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
        } header: {
            Text("로컬 모델")
        }
        .onChange(of: selectedID) { changed() }
    }

    @ViewBuilder private var addForm: some View {
        LabeledContent {
            HStack(spacing: DarvisSpace.compact.value) {
                TextField("주소", text: $address, prompt: Text("localhost:11434")).labelsHidden().frame(width: 200).onSubmit { Task { await load() } }
                Button(loading ? "불러오는 중…" : "모델 불러오기") { Task { await load() } }
                    .disabled(loading || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } label: {
            Text("주소")
            HStack(spacing: DarvisSpace.compact.value) {
                ForEach(Self.presets, id: \.title) { preset in
                    Button(preset.title) { address = preset.address }
                        .buttonStyle(.link).font(.callout)
                }
            }
        }
        if !found.isEmpty {
            Picker("모델", selection: $pickedModel) {
                ForEach(found, id: \.self) { Text($0).tag($0) }
            }
            .onChange(of: pickedModel) { _, model in name = model }
            LabeledContent("보여 줄 이름") {
                TextField("보여 줄 이름", text: $name, prompt: Text(pickedModel)).labelsHidden().frame(width: 200)
            }
        }
        HStack {
            Button("취소") { resetForm() }
            Spacer()
            Button("추가") { add() }
                .buttonStyle(.borderedProminent)
                .disabled(found.isEmpty || pickedModel.isEmpty || foundBase == nil)
        }
        .onChange(of: address) { found = []; foundBase = nil; pickedModel = ""; message = nil }
    }

    private func load() async {
        guard let base = LocalModels.normalizedBase(address) else {
            message = "주소 읽기 실패 · 예: localhost:11434 또는 http://192.168.0.5:1234/v1"
            return
        }
        let typed = address
        loading = true
        defer { loading = false }
        do {
            let list = try await LocalModels.models(at: base)
            guard adding, address == typed else { return }
            found = list
            foundBase = base
            pickedModel = list.first ?? ""
            name = pickedModel
            message = list.isEmpty ? "받아 둔 모델 없음 · 모델 먼저 내려받기" : nil
        } catch {
            guard adding, address == typed else { return }
            found = []
            foundBase = nil
            message = "\(base.absoluteString) 연결 실패 · 켜져 있는지 확인하고 다시 불러오기 · \(error.localizedDescription)"
        }
    }

    private func add() {
        guard let base = foundBase, LocalModels.normalizedBase(address) == base, found.contains(pickedModel) else { return }
        let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
        LocalModels.save(LocalModel(name: shown.isEmpty ? pickedModel : shown, baseURL: base.absoluteString, model: pickedModel), to: defaults)
        selectedID = defaults.string(forKey: LocalModels.selectedKey) ?? selectedID
        resetForm()
        reload()
    }

    private func resetForm() {
        adding = false; address = ""; found = []; foundBase = nil; pickedModel = ""; name = ""; message = nil
    }

    private func reload() { models = LocalModels.all(defaults) }
}
