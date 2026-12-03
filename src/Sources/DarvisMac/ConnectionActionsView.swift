import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

enum ChromeSetupInfo {
    static let chromeBundleID = LaunchableApp.chrome.bundleID

    static var extensionFolder: URL? {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("ChromeExtension", isDirectory: true),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) else { return nil }
        return folder
    }

    static var bridgePath: String? {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return nil }
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/darvis-chrome-bridge").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    static var chromeAppURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeBundleID) }

    static var registeredIDs: [String] {
        (try? Data(contentsOf: ChromeRegistration.manifestURL)).map(ChromeRegistration.registeredIDs(in:)) ?? []
    }
}

struct ConnectionActions: View {
    var item: ConnectionItem
    var status: ConnectionStatus
    var recheck: () async -> Void

    var body: some View {
        switch item {
        case .codex where status.state == .missing, .claude where status.state == .missing: AgentInstallActions(item: item)
        case .chrome where status.state == .missing: ChromeConnectActions(recheck: recheck)
        case .aside where status.state == .missing: AsideConnectActions()
        default: EmptyView()
        }
    }
}

struct ChromeConnectActions: View {
    var recheck: () async -> Void
    var preview: ChromeRegistration.Detection?? = nil
    @State private var detected: ChromeRegistration.Detection?
    @State private var manualID = ""
    @State private var typingID = false
    @State private var result: String?
    @State private var failed = false
    @State private var working = false
    @Environment(\.colorScheme) private var colorScheme

    private var extensionID: String? {
        let typed = manualID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if typingID || detected == nil { return ChromeRegistration.isValidExtensionID(typed) ? typed : nil }
        return detected?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("1. Chrome에 확장 불러오기").font(.callout.weight(.medium))
            Text("개발자 모드 → ‘압축해제된 확장 프로그램 로드’ → 이 폴더")
                .font(.caption).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DarvisSpace.compact.value) {
                Button("확장 폴더 보기") { revealFolder() }
                    .disabled(ChromeSetupInfo.extensionFolder == nil)
                    .help(ChromeSetupInfo.extensionFolder == nil ? "확장 폴더 없음 · 설치된 Darvis에서만 가능" : "")
                Button("확장 화면 열기") { openExtensionsPage() }
            }
            .controlSize(.small)

            Text("2. 연결 프로그램 설치").font(.callout.weight(.medium)).darvisPadding(.top, .tight)
            if let detected, !typingID {
                Label("확장 찾음 · 설치 한 번 누르기", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(DarvisTheme.success(for: colorScheme))
                Text("찾은 확장: \(detected.id)").font(.caption.monospaced()).foregroundStyle(.darvisSecondary)
                    .textSelection(.enabled)
                Button("ID 직접 넣기") { typingID = true; manualID = "" }.buttonStyle(.link).font(.caption)
            } else {
                Text(detected == nil ? "확장 불러오면 ID 자동으로 찾음 · 못 찾으면 아래에 붙여 넣기" : "직접 넣은 ID만 연결")
                    .font(.caption).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
                TextField("확장 ID (영문 32자)", text: $manualID)
                    .textFieldStyle(.roundedBorder).font(.caption)
                if !manualID.isEmpty && extensionID == nil {
                    Text("ID 형식: a–p 소문자 32자").font(.caption).foregroundStyle(DarvisTheme.attention(for: colorScheme))
                }
                if detected != nil {
                    Button("찾은 확장 쓰기") { typingID = false }.buttonStyle(.link).font(.caption)
                }
            }
            HStack(spacing: DarvisSpace.compact.value) {
                Button(working ? "설치하는 중…" : "설치") { Task { await register() } }
                    .disabled(working || extensionID == nil || ChromeSetupInfo.bridgePath == nil)
                    .help(ChromeSetupInfo.bridgePath == nil ? "개발용 실행에서는 설치 불가 · 설치된 Darvis에서만" : "")
                Button("다시 찾기") { detect() }.buttonStyle(.borderless)
            }
            .controlSize(.small)
            if let result {
                Text(result).font(.caption)
                    .foregroundStyle(failed ? DarvisTheme.attention(for: colorScheme) : .secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .darvisPadding(.leading, .gutter)
        .onAppear(perform: detect)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in detect() }
    }

    private func detect() {
        if let preview { detected = preview; return }
        let folder = ChromeSetupInfo.extensionFolder
        let preferred = ChromeSetupInfo.registeredIDs
        Task.detached(priority: .userInitiated) {
            let found = ChromeRegistration.detectExtensionID(bundledFolder: folder, preferredIDs: preferred)
            await MainActor.run { detected = found }
        }
    }

    private func revealFolder() {
        guard let folder = ChromeSetupInfo.extensionFolder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    private func openExtensionsPage() {
        guard let chrome = ChromeSetupInfo.chromeAppURL, let page = URL(string: "chrome://extensions") else {
            failed = true
            result = "Google Chrome 없음 · Chrome을 설치한 뒤 다시 누르기"
            return
        }
        NSWorkspace.shared.open([page], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
    }

    private func register() async {
        guard let id = extensionID, let bridge = ChromeSetupInfo.bridgePath else { return }
        working = true
        defer { working = false }
        do {
            let outcome = try await Task.detached { try ChromeRegistration.register(extensionID: id, bridgePath: bridge) }.value
            failed = false
            switch outcome {
            case .alreadyRegistered:
                result = "이미 설치됨 · Chrome 확장 메뉴 → ‘Darvis · 이 탭 연결’"
            case .registered(let backup):
                result = "설치됨 · Chrome 확장 메뉴 → ‘Darvis · 이 탭 연결’"
                    + (backup == nil ? "" : " · 이전 연결 파일 보관됨")
            }
            await recheck()
        } catch ChromeRegistration.Failure.otherApp(let path) {
            failed = true
            result = "다른 Darvis가 Chrome에 연결됨 · 그대로 둠 · 파일 지운 뒤 다시 설치: \(ChromeRegistration.manifestURL.path) (지금: \(path))"
        } catch ChromeRegistration.Failure.symlink {
            failed = true
            result = "연결 파일이 다른 곳을 가리키는 링크 · 링크를 지운 뒤 다시 설치"
        } catch ChromeRegistration.Failure.verifyFailed {
            failed = true
            result = "연결 파일 확인 실패 · 다시 설치 누르기"
        } catch {
            failed = true
            result = "설치 실패 · 다시 설치 누르기 · \(error.localizedDescription)"
        }
    }
}

struct AsideConnectActions: View {
    @State private var setup = Self.current()

    static func current() -> AsideSetup {
        AsideSetup(app: NSWorkspace.shared.urlForApplication(withBundleIdentifier: AsideSetup.appBundleID) != nil,
                   cli: FileManager.default.isExecutableFile(atPath: AsideSetup.cliURL.path))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                if setup == .cliMissing || setup == .ready {
                    Button("Aside 열기") { openAside() }
                }
                Button("설치 안내 보기") { NSWorkspace.shared.open(AsideSetup.docsURL) }
            }
            .controlSize(.small)
        }
        .darvisPadding(.leading, .gutter)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in setup = Self.current() }
    }

    private func openAside() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AsideSetup.appBundleID) else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
