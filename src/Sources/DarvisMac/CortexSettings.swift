import SwiftUI
import DarvisCore
import DarvisUI

enum CortexHealthProbe {
    struct Status: Sendable, Equatable {
        let ok: Bool
        let llm: Bool
        let tts: Bool
        let stt: Bool
        let ambient: Bool

        var summary: String {
            guard ok else { return "끊김" }
            let parts = [(llm, "Qwen4"), (tts, "Drama-3"), (stt, "Qwen3-ASR"), (ambient, "Ambient")]
                .compactMap { $0.0 ? $0.1 : nil }
            return parts.isEmpty ? "연결됨" : "연결됨 · " + parts.joined(separator: " · ")
        }
    }

    static func check(base: URL, timeout: TimeInterval = 2.0) async -> Status {
        var request = URLRequest(url: base.appendingPathComponent("v1/health"))
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return Status(ok: false, llm: false, tts: false, stt: false, ambient: false)
            }
            let models = obj["models"] as? [String: Any]
            let llm = boolFlag(obj["llm"]) || boolFlag(models?["llm"]) || (obj["llm_model"] as? String)?.isEmpty == false
            let tts = boolFlag(obj["tts"]) || boolFlag(models?["tts"]) || boolFlag(obj["tts_loaded"])
            let stt = boolFlag(obj["stt"]) || boolFlag(models?["stt"]) || boolFlag(obj["stt_loaded"])
            let ambient = boolFlag(obj["ambient"]) || boolFlag(models?["ambient"])
            return Status(ok: true, llm: llm, tts: tts, stt: stt, ambient: ambient)
        } catch {
            return Status(ok: false, llm: false, tts: false, stt: false, ambient: false)
        }
    }

    private static func boolFlag(_ raw: Any?) -> Bool {
        if let flag = raw as? Bool { return flag }
        if let dict = raw as? [String: Any] {
            return (dict["loaded"] as? Bool) == true || (dict["ok"] as? Bool) == true || (dict["enabled"] as? Bool) == true
        }
        return false
    }
}

struct CortexServerSettings: View {
    @AppStorage private var enabled: Bool
    @AppStorage private var urlText: String
    @AppStorage private var llmURLText: String
    @AppStorage private var llmModelText: String
    @State private var draftURL = ""
    @State private var checking = false
    @State private var status: CortexHealthProbe.Status?
    @State private var errorText: String?
    @Environment(\.colorScheme) private var colorScheme
    private let defaults: UserDefaults
    private let onChange: () -> Void

    init(defaults: UserDefaults = .standard, onChange: @escaping () -> Void = {}) {
        self.defaults = defaults
        self.onChange = onChange
        _enabled = AppStorage(CortexConfig.enabledSetting, store: defaults)
        _urlText = AppStorage(wrappedValue: "", CortexConfig.urlKey, store: defaults)
        _llmURLText = AppStorage(wrappedValue: "", CortexConfig.llmURLKey, store: defaults)
        _llmModelText = AppStorage(wrappedValue: "", CortexConfig.llmModelKey, store: defaults)
    }

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Text("Cortex 사용")
                Text("Drama-3 음성 · 자동 모델 선택 · 로컬 Qwen4")
            }
            if enabled {
                LabeledContent {
                    HStack(spacing: DarvisSpace.compact.value) {
                        TextField("주소", text: $draftURL, prompt: Text("100.x.x.x:18090"))
                            .labelsHidden().frame(width: 220).onSubmit(saveURL) // design-ok:
                        Button("저장", action: saveURL).disabled(!urlChanged)
                    }
                } label: {
                    Text("Cortex 주소")
                }
                if let errorText {
                    Text(errorText).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
                }
                if let base = CortexConfig.baseURL(defaults: defaults) {
                    LabeledContent {
                        Button(checking ? "확인 중…" : "연결 확인") { Task { await check(base) } }
                            .disabled(checking)
                    } label: {
                        Text("상태")
                        Text(status?.summary ?? "확인 전")
                            .foregroundStyle(statusColor)
                    }
                }
                DisclosureGroup("고급") {
                    LabeledContent("LLM 주소") {
                        TextField("LLM 주소", text: $llmURLText, prompt: Text("자동 (:18080)"))
                            .labelsHidden().frame(width: 200) // design-ok:
                    }
                    LabeledContent("LLM 모델") {
                        TextField("LLM 모델", text: $llmModelText, prompt: Text(CortexConfig.defaultLLMModel))
                            .labelsHidden().frame(width: 200) // design-ok:
                    }
                }
            }
        } header: {
            Text(SettingsRowTitle.cortex)
        }
        .onAppear {
            draftURL = urlText
            if enabled, let base = CortexConfig.baseURL(defaults: defaults),
               !CommandLine.arguments.contains(where: { $0.hasPrefix("--render") }) {
                Task { await check(base) }
            }
        }
        .onChange(of: enabled) { onChange() }
    }

    private var urlChanged: Bool {
        draftURL.trimmingCharacters(in: .whitespacesAndNewlines) != urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var statusColor: Color {
        guard let status else { return .secondary }
        return status.ok ? DarvisTheme.success(for: colorScheme) : DarvisTheme.attention(for: colorScheme)
    }

    private func saveURL() {
        let trimmed = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            urlText = ""; errorText = nil; status = nil; onChange(); return
        }
        guard let normalized = CortexConfig.normalizedURL(trimmed) else {
            errorText = "주소 형식 오류 · 예: 100.x.x.x:18090"
            return
        }
        errorText = nil
        urlText = normalized.absoluteString
        draftURL = normalized.absoluteString
        onChange()
        Task { await check(normalized) }
    }

    private func check(_ base: URL) async {
        checking = true
        status = await CortexHealthProbe.check(base: base)
        checking = false
    }
}

struct RemoteAgentSettings: View {
    @AppStorage private var host: String
    @AppStorage private var workspaceRoot: String
    @AppStorage private var claudePath: String
    @AppStorage private var codexPath: String
    @AppStorage private var agyPath: String
    @State private var customMode = false
    @State private var draftHost = ""
    @State private var errorText: String?
    @Environment(\.colorScheme) private var colorScheme
    private let defaults: UserDefaults
    private let onChange: () -> Void

    private static let customTag = "__custom__"

    init(defaults: UserDefaults = .standard, onChange: @escaping () -> Void = {}) {
        self.defaults = defaults
        self.onChange = onChange
        _host = AppStorage(wrappedValue: "", RemoteAgentConfig.hostKey, store: defaults)
        _workspaceRoot = AppStorage(wrappedValue: "", RemoteAgentConfig.workspaceRootKey, store: defaults)
        _claudePath = AppStorage(wrappedValue: "", RemoteAgentConfig.claudePathKey, store: defaults)
        _codexPath = AppStorage(wrappedValue: "", RemoteAgentConfig.codexPathKey, store: defaults)
        _agyPath = AppStorage(wrappedValue: "", RemoteAgentConfig.agyPathKey, store: defaults)
    }

    var body: some View {
        let machines = MachineRegistry.load(defaults).filter { !$0.isThisMac() }
        let selection = Binding<String>(
            get: {
                if customMode { return Self.customTag }
                if host.isEmpty { return "" }
                return machines.contains(where: { $0.sshHost == host }) ? host : Self.customTag
            },
            set: { picked in
                errorText = nil
                if picked == Self.customTag {
                    customMode = true
                    draftHost = host
                } else {
                    customMode = false
                    host = picked
                    draftHost = picked
                    onChange()
                }
            }
        )
        Section {
            Picker(selection: selection) {
                Text("이 Mac").tag("")
                ForEach(machines) { machine in
                    Text("\(machine.name) (\(machine.sshHost))").tag(machine.sshHost)
                }
                Text("직접 입력").tag(Self.customTag)
            } label: {
                Text("실행 위치")
                Text("Claude · Codex · Antigravity")
            }
            if selection.wrappedValue == Self.customTag {
                LabeledContent {
                    HStack(spacing: DarvisSpace.compact.value) {
                        TextField("ssh 주소", text: $draftHost, prompt: Text("remote-1"))
                            .labelsHidden().frame(width: 180).onSubmit(saveCustomHost) // design-ok:
                        Button("저장", action: saveCustomHost)
                            .disabled(draftHost.trimmingCharacters(in: .whitespacesAndNewlines) == host)
                    }
                } label: {
                    Text("ssh 주소")
                }
            }
            if let errorText {
                Text(errorText).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            if !host.isEmpty {
                LabeledContent("작업 폴더") {
                    TextField("작업 폴더", text: $workspaceRoot, prompt: Text("/Users/name/work"))
                        .labelsHidden().frame(width: 220) // design-ok:
                }
                DisclosureGroup("고급") {
                    LabeledContent("Claude 경로") {
                        TextField("Claude 경로", text: $claudePath, prompt: Text("자동"))
                            .labelsHidden().frame(width: 220) // design-ok:
                    }
                    LabeledContent("Codex 경로") {
                        TextField("Codex 경로", text: $codexPath, prompt: Text("자동"))
                            .labelsHidden().frame(width: 220) // design-ok:
                    }
                    LabeledContent("Antigravity 경로") {
                        TextField("Antigravity 경로", text: $agyPath, prompt: Text("자동"))
                            .labelsHidden().frame(width: 220) // design-ok:
                    }
                }
            }
        } header: {
            Text(SettingsRowTitle.remoteAgent)
        }
        .onAppear { draftHost = host }
    }

    private func saveCustomHost() {
        let trimmed = draftHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            host = ""; customMode = false; errorText = nil; onChange(); return
        }
        guard Machine.isValidHost(trimmed) else {
            errorText = "ssh 주소 오류 · 예: remote-1"
            return
        }
        errorText = nil
        host = trimmed
        onChange()
    }
}
