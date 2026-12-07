import AppKit
import AVFoundation
import CoreGraphics
import EventKit
import Speech
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

struct LiveHealthProbes: HealthProbes {
    static let watchedApps = FastIntentApp.chatGPT.bundleIDs + [LaunchableApp.claude, .chrome, .safari].map(\.bundleID)

    var thisMacIsModelMachine: Bool { MachineRegistry.machine(for: .localModel)?.isThisMac() == true }

    private static let guestPath = Task { AgentExecutables.mergeLoginShellPath(await AgentExecutables.loginShellPath()) }
    private let guestSetup: Task<Void, Never>?

    init() {
        guestSetup = DarvisProfile.isGuest ? Task {
            await Self.guestPath.value
            let codex = ConnectionChecks.executable("codex"), claude = ConnectionChecks.executable("claude")
            AgentAvailability.update { $0.codexInstalled = codex != nil; $0.claudeInstalled = claude != nil }
        } : nil
    }

    func settings() async -> HealthSettings {
        _ = await guestSetup?.value
        let preferences = ModelPreferences.current
        return HealthSettings(conversation: preferences.conversation, speechUsesRemote: preferences.speech != .mac)
    }

    func accessibility() async -> HealthPermission { NativeAppAccess.isTrusted ? .granted : .notDetermined }

    func screen() async -> HealthPermission { CGPreflightScreenCaptureAccess() ? .granted : .notDetermined }

    func microphone() async -> HealthPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        default: .denied
        }
    }

    func speech() async -> HealthPermission {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        default: .denied
        }
    }

    func calendar() async -> HealthCalendar {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .fullAccess
        case .writeOnly: .writeOnly
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        default: .denied
        }
    }

    func dialogs() async -> HealthDialog {
        if Self.securityAgentOnScreen() { return .securityAgent }
        guard NativeAppAccess.isTrusted else { return .untrusted }
        let running = Self.watchedApps.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .map { ($0.localizedName ?? $0.bundleIdentifier ?? "앱", $0.processIdentifier) }
        guard !running.isEmpty else { return .clear }
        let driver = SystemFastIntentDriver()
        for (name, pid) in running {
            if let found = await driver.blockingDialog(pid: pid) { return .app(name: name, dialog: found) }
        }
        return .clear
    }

    static func securityAgentOnScreen() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        return windows.contains { ($0[kCGWindowOwnerName as String] as? String) == "SecurityAgent" }
    }

    func logins() async -> HealthLogins {
        _ = await guestSetup?.value
        let remote = !DarvisProfile.isGuest && RemoteAgentConfig.isEnabled()
        return HealthLogins(codex: HealthLogin(installed: remote || ConnectionChecks.executable("codex") != nil),
                            claude: HealthLogin(installed: remote || ConnectionChecks.executable("claude") != nil),
                            antigravity: HealthLogin(installed: remote || ConnectionChecks.executable("agy") != nil))
    }

    func acpWorkers() async -> [HealthACPWorker] { HealthACPWorker.live() }

    func keys() async -> HealthKeys {
        HealthKeys(chatGPT: UserDefaults.standard.bool(forKey: ProviderKeys.savedKey(AgentProvider.chatGPT.keyAccount)),
                   grok: UserDefaults.standard.bool(forKey: ProviderKeys.savedKey(AgentProvider.grok.keyAccount)))
    }

    func studio() async -> Set<String> {
        guard let machine = MachineRegistry.machine(for: .localModel) else { return [] }
        let python = machine.python
        let result: (status: Int32, output: String)
        if thisMacIsModelMachine {
            let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", RemoteScripts.health, "darvis", python],
                                                       environment: ProcessInfo.processInfo.environment, input: Data())
            result = await ChildProcess.executeLocal(command, timeout: 20)
        } else {
            guard let command = SSHRemote.remote(machine).scriptCommand(RemoteScripts.health, [python]) else { return [] }
            result = await ChildProcess.executeOnMachine(command, timeout: 20)
        }
        if result.status == -1, result.output == "cancelled" { return [HealthCheck.studioTimedOut] }
        let lines = result.output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return Set(lines).intersection(HealthCheck.studioMarkers)
    }
}

@MainActor func runHealthCheckFlag(_ arguments: [String]) async -> Int32 {
    guard let index = arguments.firstIndex(of: "--health-check"), arguments.count > index + 1, !arguments[index + 1].hasPrefix("-") else {
        print("usage: darvis --health-check <out.json>")
        return 2
    }
    let url = URL(fileURLWithPath: arguments[index + 1])
    let report = await HealthCheck.run(probes: LiveHealthProbes())
    do { try report.encoded().write(to: url, options: .atomic) }
    catch {
        print("DARVIS_HEALTH_CHECK_FAILED: \(error.localizedDescription)")
        return 1
    }
    let counts = report.counts
    print("DARVIS_HEALTH_CHECK_OK items=\(report.items.count) ok=\(counts.ok) blocked=\(counts.blocked) unknown=\(counts.unknown) \(url.path)")
    return 0
}

struct HealthCheckSection: View {
    let injected: HealthReport?
    @State private var report: HealthReport?
    @State private var running = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Section {
            Button { Task { await run() } } label: {
                HStack(spacing: DarvisSpace.compact.value) {
                    if running { ProgressView().controlSize(.small) }
                    Label(running ? "점검하는 중…" : "전체 점검 실행", systemImage: "stethoscope")
                }
            }
            .disabled(running)
            if let shown = report ?? injected {
                ForEach(groups(shown), id: \.machine) { group in
                    Text(group.label).font(.callout.weight(.medium)).foregroundStyle(.darvisSecondary)
                    ForEach(group.items, id: \.id) { row($0) }
                }
                if let date = ISO8601DateFormatter().date(from: shown.asOf) {
                    Text("마지막 점검: \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.darvisSecondary)
                }
            }
        } header: {
            Text(SettingsRowTitle.healthCheck)
        }
    }

    private struct Group { let machine: String; let label: String; let items: [HealthItem] }

    private func groups(_ report: HealthReport) -> [Group] {
        [("local", "이 Mac"), (HealthCheck.remoteKey, MachineRegistry.machine(for: .localModel)?.name ?? HealthCheck.defaultMachineName)]
            .compactMap { machine, label in
            let items = report.items.filter { $0.machine == machine }
            return items.isEmpty ? nil : Group(machine: machine, label: label, items: items)
        }
    }

    private func row(_ item: HealthItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            Image(systemName: symbol(item.state)).foregroundStyle(color(item.state))
                .accessibilityLabel(stateName(item.state))
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text(item.title)
                Text(item.detail).font(.caption).foregroundStyle(.darvisSecondary)
                if item.state != .ok, let fix = item.fix { Text(fix).font(.caption) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(stateName(item.state)).font(.caption).foregroundStyle(color(item.state))
        }
    }

    private func symbol(_ state: HealthState) -> String {
        switch state { case .ok: "checkmark.circle"; case .blocked: "exclamationmark.triangle"; case .unknown: "questionmark.circle" }
    }

    private func color(_ state: HealthState) -> Color {
        switch state { case .ok: DarvisTheme.success(for: colorScheme); case .blocked: DarvisTheme.attention(for: colorScheme); case .unknown: .secondary }
    }

    private func stateName(_ state: HealthState) -> String {
        switch state { case .ok: "정상"; case .blocked: "막힘"; case .unknown: "확인 못 함" }
    }

    private func run() async {
        running = true
        if let injected { report = injected } else { report = await HealthCheck.run(probes: LiveHealthProbes()) }
        running = false
    }
}
