import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

struct ACPWorkerSettings: View {
    @State private var workers: [ACPWorker]
    @State private var editing: ACPWorker?
    @State private var name = ""
    @State private var executable = ""
    @State private var arguments = ""
    @State private var environment = ""
    @State private var model = ""
    @State private var authMethod = ""
    @State private var keyVariable = ""
    @State private var keyValue = ""
    @State private var message: String?
    @State private var courierBusy = false
    @State private var formGeneration = 0
    private let courier = CourierKeys.installed()
    @Environment(\.colorScheme) private var colorScheme
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _workers = State(initialValue: ACPWorkers.all(defaults))
    }

    var body: some View {
        Section {
            ForEach(workers) { worker in
                LabeledContent {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Button("고치기") { edit(worker) }
                        Button("지우기", role: .destructive) {
                            ACPWorkers.remove(worker.id, from: defaults)
                            ACPWorkerKeys.delete(worker.id)
                            if editing?.id == worker.id { resetForm() }
                            reload()
                        }
                    }
                } label: {
                    Text(worker.name)
                    Text(([worker.executable] + worker.arguments).joined(separator: " ")).textSelection(.enabled)
                    if !worker.environment.isEmpty {
                        Text("환경 변수: " + worker.environment.keys.sorted().joined(separator: ", "))
                    }
                    if let line = detail(worker) { Text(line) }
                }
            }
            if editing != nil { form } else {
                HStack(spacing: DarvisSpace.compact.value) {
                    Button { formGeneration += 1; editing = ACPWorker(name: "", executable: "") } label: { Label("일꾼 추가…", systemImage: "plus") }
                    ForEach(ACPWorker.presets.filter { preset in !workers.contains { $0.name == preset.name } }, id: \.name) { preset in
                        Button(preset.name) { start(from: preset) }
                    }
                }
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
        } header: {
            Text("ACP 일꾼")
        } footer: {
            Text("Gemini·Antigravity·OpenCode · 계획·리뷰는 읽기 전용")
        }
    }

    @ViewBuilder private var form: some View {
        LabeledContent("이름") {
            TextField("이름", text: $name, prompt: Text("opencode")).labelsHidden().frame(width: 240)
        }
        LabeledContent {
            TextField("실행 파일", text: $executable, prompt: Text("opencode")).labelsHidden().frame(width: 240)
        } label: {
            Text("실행 파일")
            Text("절대 경로나 이름 하나")
        }
        LabeledContent {
            TextEditor(text: $arguments).font(.body.monospaced()).frame(width: 240, height: 54)
        } label: {
            Text("인자")
            Text("한 줄에 하나 · 예: acp")
        }
        LabeledContent {
            TextEditor(text: $environment).font(.body.monospaced()).frame(width: 240, height: 54)
        } label: {
            Text("환경 변수")
            Text("한 줄에 하나 · 이름=값 · 키는 넣지 않기")
        }
        LabeledContent {
            TextField("모델", text: $model, prompt: Text("에이전트 기본")).labelsHidden().frame(width: 240)
        } label: {
            Text("모델")
            if let id = editing?.id, !ACPWorkerModels.known(id, in: defaults).isEmpty {
                Text("있는 모델: " + ACPWorkerModels.known(id, in: defaults).prefix(6).joined(separator: ", "))
            } else {
                Text("첫 실행 후 모델 목록 표시")
            }
        }
        LabeledContent {
            TextField("로그인 방법", text: $authMethod, prompt: Text("자동")).labelsHidden().frame(width: 240)
        } label: {
            Text("로그인 방법")
            Text("비우면 에이전트가 고르는 방법")
        }
        LabeledContent {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                TextField("키 변수", text: $keyVariable, prompt: Text("GEMINI_API_KEY")).labelsHidden().frame(width: 240)
                SecureField("키", text: $keyValue, prompt: Text(keyPrompt)).labelsHidden().frame(width: 240)
                if courier != nil, let label = CourierKeys.label(forVariable: keyVariable) {
                    Button(courierBusy ? "코리어 승인 중…" : "코리어에서 받기") { fetchFromCourier() }
                        .disabled(courierBusy)
                        .help(label)
                }
            }
        } label: {
            Text("키")
            Text("Keychain에만 저장")
        }
        HStack {
            Button("취소") { resetForm() }
            Spacer()
            Button(editing?.name.isEmpty == false ? "저장" : "추가") { save() }
                .buttonStyle(.borderedProminent)
                .disabled(name.isEmpty || executable.isEmpty)
        }
    }

    private func detail(_ worker: ACPWorker) -> String? {
        let parts = [worker.model.map { "모델: \($0)" }, worker.keyVariable.map { "키: \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var keyPrompt: String {
        guard let id = editing?.id, editing?.keyVariable != nil else { return "키 값" }
        return ACPWorkerKeys.read(id) == .none ? "키 값" : "저장됨 · 바꿀 때만 입력"
    }

    private func start(from preset: ACPWorker) {
        edit(ACPWorker(name: preset.name, executable: preset.executable, arguments: preset.arguments, keyVariable: preset.keyVariable))
        editing?.name = ""
    }

    private func edit(_ worker: ACPWorker) {
        formGeneration += 1
        editing = worker
        model = worker.model ?? ""
        authMethod = worker.authMethod ?? ""
        keyVariable = worker.keyVariable ?? ""
        keyValue = ""
        name = worker.name
        executable = worker.executable
        arguments = worker.arguments.joined(separator: "\n")
        environment = worker.environment.keys.sorted().map { "\($0)=\(worker.environment[$0] ?? "")" }.joined(separator: "\n")
        message = nil
    }

    private func save() {
        guard var worker = editing else { return }
        worker.name = name.trimmingCharacters(in: .whitespaces)
        worker.executable = executable.trimmingCharacters(in: .whitespaces)
        worker.arguments = arguments.split(separator: "\n", omittingEmptySubsequences: true).map { String($0) }
        var variables: [String: String] = [:]
        for line in environment.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let equals = line.firstIndex(of: "=") else { message = "환경 변수는 이름=값 · 한 줄에 하나"; return }
            variables[String(line[..<equals]).trimmingCharacters(in: .whitespaces)] = String(line[line.index(after: equals)...])
        }
        worker.environment = variables
        func optional(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : trimmed
        }
        worker.model = optional(model); worker.authMethod = optional(authMethod); worker.keyVariable = optional(keyVariable)
        if worker.arguments.contains(where: SecretText.containsCredentials) { arguments = "" }
        if worker.environment.contains(where: { SecretText.containsCredentials("\($0.key)=\($0.value)") || SecretText.containsCredentials($0.value) }) {
            environment = ""
        }
        if worker.model.map(SecretText.containsCredentials) == true { model = "" }
        if worker.authMethod.map(SecretText.containsCredentials) == true { authMethod = "" }
        if let key = worker.keyVariable, SecretText.containsCredentials(key) || !ACPWorker.validKeyVariable(key) { keyVariable = "" }
        do {
            if !keyValue.isEmpty && worker.keyVariable == nil { message = "키 변수 이름 필요"; return }
            try ACPWorkers.save(worker, to: defaults)
            if !keyValue.isEmpty, !ACPWorkerKeys.save(keyValue, for: worker.id) {
                keyValue = ""
                message = "키 저장 실패 · 일꾼은 저장됨"
                return
            }
            if worker.keyVariable == nil, editing?.keyVariable != nil { ACPWorkerKeys.delete(worker.id) }
            resetForm()
            reload()
        } catch {
            message = error.localizedDescription
        }
    }

    private func fetchFromCourier() {
        guard let courier, let sink = Bundle.main.executableURL, let ticket = currentTicket,
              let label = CourierKeys.label(forVariable: keyVariable) else { return }
        courierBusy = true
        message = nil
        Task { @MainActor in
            defer { courierBusy = false }
            let result = await CourierKeys.fetch(label: label, for: .worker, courier: courier, sink: sink)
            guard ticket.accepts(currentTicket) else { return }
            switch result {
            case .success(let key): keyValue = key.reveal(); message = "코리어 키 받음 · 저장하면 Keychain에"
            case .failure(let failure): message = failure.message(label: label)
            }
        }
    }

    private var currentTicket: CourierKeys.Ticket? {
        editing.map { CourierKeys.Ticket(form: formGeneration, worker: $0.id, variable: keyVariable.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func resetForm() {
        formGeneration += 1
        editing = nil; name = ""; executable = ""; arguments = ""; environment = ""; message = nil
        model = ""; authMethod = ""; keyVariable = ""; keyValue = ""
    }

    private func reload() { workers = ACPWorkers.all(defaults) }
}
