import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

struct MachineSettings: View {
    private let defaults: UserDefaults
    @State private var machines: [Machine]
    @State private var draft: Machine?
    @State private var draftIsNew = false
    @State private var draftError: String?
    @State private var toRemove: Machine?
    @State private var reach: [String: (host: String, result: MachineReach.Result)]
    @State private var checking: Set<String> = []
    private let preview: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(defaults: UserDefaults = .standard, previewReach: [String: MachineReach.Result]? = nil) {
        self.defaults = defaults
        _machines = State(initialValue: MachineRegistry.load(defaults))
        _reach = State(initialValue: (previewReach ?? [:]).reduce(into: [:]) { all, entry in
            if let machine = MachineRegistry.load(defaults).first(where: { $0.id == entry.key }) { all[entry.key] = (machine.sshHost, entry.value) }
        })
        preview = previewReach != nil
    }

    var body: some View {
        Section {
            if machines.isEmpty && draft == nil {
                Text("컴퓨터 없음 · 이 Mac만 씀").foregroundStyle(.secondary)
            }
            ForEach(machines) { machine in
                if draft?.id == machine.id && !draftIsNew { form } else { row(machine) }
            }
            if draft != nil && draftIsNew { form }
            if draft == nil {
                Button { edit(Machine(name: "", sshHost: "", roles: []), new: true) } label: {
                    Label("컴퓨터 추가", systemImage: "plus")
                }
            }
        } header: {
            Text(SettingsRowTitle.machines)
        } footer: {
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text("ssh 주소: ~/.ssh/config 이름 · user@host · 기억 연결은 다시 열 때 적용")
                Text("저장하면 바로 연결 확인 · 안 되면 고칠 방법 표시")
            }
            .font(.caption).foregroundStyle(.darvisSecondary)
        }
        .confirmationDialog("이 컴퓨터를 지울까요?", isPresented: Binding(
            get: { toRemove != nil }, set: { if !$0 { toRemove = nil } }), presenting: toRemove) { machine in
            Button("지우기", role: .destructive) {
                MachineRegistry.remove(machine.id, from: defaults)
                reload()
            }
            Button("취소", role: .cancel) {}
        } message: { machine in
            Text(verbatim: machine.name)
        }
    }

    @ViewBuilder private func row(_ machine: Machine) -> some View {
        LabeledContent {
            HStack(spacing: DarvisSpace.compact.value) {
                Button(isChecking(machine) ? "확인하는 중…" : "연결 확인") { check(machine) }
                    .disabled(isChecking(machine))
                Button("편집") { edit(machine, new: false) }.disabled(draft != nil)
                Button("지우기", role: .destructive) { toRemove = machine }.disabled(draft != nil)
            }
        } label: {
            Text(machine.name)
            Text(Self.summary(machine)).textSelection(.enabled)
        }
        if let found = reach[machine.id], found.host == machine.sshHost, !isChecking(machine) {
            MachineReachResult(result: found.result, host: machine.sshHost, hasKey: preview ? false : MachineReach.hasOwnKey())
        }
    }

    private func isChecking(_ machine: Machine) -> Bool { checking.contains(machine.id + "|" + machine.sshHost) }

    private func check(_ machine: Machine) {
        let key = machine.id + "|" + machine.sshHost
        guard !preview, checking.insert(key).inserted else { return }
        let host = machine.sshHost
        Task {
            let result = await MachineReach.check(host: host)
            reach[machine.id] = (host, result)
            checking.remove(key)
        }
    }

    static func summary(_ machine: Machine) -> String {
        let roles = MachineRole.allCases.filter { machine.roles.contains($0) }.map(\.title)
        return roles.isEmpty ? machine.sshHost : machine.sshHost + " · " + roles.joined(separator: ", ")
    }

    @ViewBuilder private var form: some View {
        if let binding = Binding($draft) {
            TextField("이름", text: binding.name, prompt: Text("Mac mini"))
            TextField("ssh 주소", text: binding.sshHost, prompt: Text("user@host"))
            ForEach(MachineRole.allCases, id: \.self) { role in
                Toggle(role.title, isOn: Binding(
                    get: { binding.wrappedValue.roles.contains(role) },
                    set: { on in
                        if on { binding.wrappedValue.roles.insert(role) } else { binding.wrappedValue.roles.remove(role) }
                    }))
            }
            if binding.wrappedValue.roles.contains(.localModel) {
                TextField("Python 폴더", text: Self.folder(binding.pythonBin), prompt: Text("/Users/name/.venvs/mlx/bin"))
                TextField("홈 폴더", text: Self.folder(binding.home), prompt: Text("/Users/name"))
            }
            if let draftError {
                Text(draftError).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            HStack(spacing: DarvisSpace.compact.value) {
                Button("저장", action: save).keyboardShortcut(.defaultAction)
                Button("취소") { draft = nil; draftError = nil }
            }
        }
    }

    private static func folder(_ value: Binding<String?>) -> Binding<String> {
        Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func edit(_ machine: Machine, new: Bool) {
        draft = machine
        draftIsNew = new
        draftError = nil
    }

    private func save() {
        guard var machine = draft else { return }
        machine.name = machine.name.trimmingCharacters(in: .whitespacesAndNewlines)
        machine.sshHost = machine.sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !machine.name.isEmpty else { draftError = "이름 없음"; return }
        guard Machine.isValidHost(machine.sshHost) else { draftError = "ssh 주소 읽기 실패 · 예: user@host"; return }
        machine.pythonBin = Self.trimmedFolder(machine.pythonBin)
        machine.home = Self.trimmedFolder(machine.home)
        for folder in [machine.pythonBin, machine.home].compactMap({ $0 }) where !Machine.isValidPath(folder) {
            draftError = "폴더 경로 읽기 실패 · 예: /Users/name"; return
        }
        guard MachineRegistry.upsert(machine, in: defaults) else { draftError = "저장 실패"; return }
        draft = nil
        draftError = nil
        reload()
        check(machine)
    }

    private func reload() { machines = MachineRegistry.load(defaults) }

    private static func trimmedFolder(_ value: String?) -> String? {
        guard var folder = value?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty else { return nil }
        while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
        return folder
    }
}

struct MachineReachResult: View {
    var result: MachineReach.Result
    var host: String
    var hasKey: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Label(title, systemImage: result == .ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(result == .ok ? DarvisTheme.success(for: colorScheme) : DarvisTheme.attention(for: colorScheme))
                .font(.callout.weight(.medium))
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            }
            let commands = MachineReach.fixCommands(result, host: host, hasKey: hasKey)
            if !commands.isEmpty {
                Text("터미널에 붙여 넣기").font(.caption).foregroundStyle(.darvisSecondary)
                ForEach(commands, id: \.self) { TerminalCommandRow(command: $0) }
                Text(after).font(.caption).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch result {
        case .ok: "연결됨 · ssh로 닿음"
        case .needsKey: "ssh 키 필요"
        case .unknownHostKey: "처음 연결 · 컴퓨터 지문 확인 필요"
        case .changedHostKey: "컴퓨터 지문 바뀜 · 연결 멈춤"
        case .unreachable: "연결 실패 · 컴퓨터에 닿지 않음"
        case .failed: "연결 실패"
        }
    }

    private var hint: String? {
        switch result {
        case .ok: nil
        case .needsKey: hasKey ? "이 Mac의 키를 그 컴퓨터에 한 번 복사" : "이 Mac에 키 만들기 → 그 컴퓨터에 복사"
        case .unknownHostKey: "한 번 접속해 지문 확인"
        case .changedHostKey: "같은 컴퓨터인지 직접 확인 · 확인 전에는 연결 안 함"
        case .unreachable: "켜짐·같은 네트워크 확인 · 그 Mac: 시스템 설정 → 일반 → 공유 → 원격 로그인 켜기"
        case .failed(let line): line.isEmpty ? nil : line
        }
    }

    private var after: String {
        switch result {
        case .unknownHostKey: "‘yes’ 입력 후 다시 연결 확인"
        default: "비밀번호 한 번 입력 후 다시 연결 확인"
        }
    }
}
