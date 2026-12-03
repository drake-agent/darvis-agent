import AppKit
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
enum HaloPluginsSetup {
    static func start(directory: URL, claude: URL?, model: DarvisViewModel, panel: NotchPanelController, guest: Bool) -> HaloPlugins? {
        guard !guest, let claude else { return nil }
        let plugins = make(support: directory, claude: claude, log: ProcessLog(directory: directory, name: "halo-plugins")) { line in
            model.showPointingNotice(line)
            panel.reveal()
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: line, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        panel.plugins = plugins
        model.pluginRequest = { plugins.handle($0) }
        plugins.loadNow()
        return plugins
    }

    static func make(support: URL, claude: URL, log: ProcessLog, say: @escaping @MainActor (String) -> Void) -> HaloPlugins {
        let store = HaloPluginStore(directory: support.appendingPathComponent("plugins", isDirectory: true))
        let writer = HaloPluginBuilder.claudeChild(executable: claude, support: support, log: log,
                                                   environment: SealedEnvironment.build(for: .claude))
        return HaloPlugins(store: store, writer: writer, say: say)
    }

    static func live(to directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let wrapper = ProcessInfo.processInfo.environment["DARVIS_HALO_LIVE_CLAUDE"].map { URL(fileURLWithPath: $0) }
        guard let claude = wrapper ?? AgentExecutables.installed("claude") else { throw PanelCheckError.failed("claude CLI not found") }
        let support = directory.appendingPathComponent("support", isDirectory: true)
        let model = DarvisViewModel()
        let panel = NotchPanelController()
        panel.configure(model: model)
        var said: [String] = []
        let plugins = make(support: support, claude: claude, log: ProcessLog(directory: directory, name: "halo-plugins")) { line in
            said.append(line); print("SAID: \(line)"); model.showPointingNotice(line)
        }
        panel.plugins = plugins
        model.pluginRequest = { plugins.handle($0) }
        plugins.loadNow()
        panel.show(expanded: true, activate: false)
        defer { panel.hide() }
        func step(_ words: String, _ name: String, expect version: Int) async throws {
            print("TYPED: \(words)")
            model.draft = words
            model.send()
            guard model.draft.isEmpty else { throw PanelCheckError.failed("the composer did not hand \"\(words)\" to plugins") }
            await plugins.settle()
            guard let shown = plugins.shown, shown.version == version else {
                throw PanelCheckError.failed("\(name): shown \(String(describing: plugins.shown.map { "\($0.id) v\($0.version)" })), expected v\(version)")
            }
            try await Task.sleep(for: .seconds(2))
            try await panel.capture(to: directory.appendingPathComponent("notch-\(name).png"), dark: true)
            print("SHOWN \(name): \(shown.id) v\(shown.version) \(shown.name)")
        }
        try await step("퇴근 카운트다운 플러그인 만들어줘", "v1", expect: 1)
        let id = plugins.shown?.id ?? ""
        try await step("\(plugins.shown?.name ?? "") 고쳐줘: 남은 시간을 시:분:초로 보여 주고 글자를 조금 더 크게", "v2", expect: 2)
        try await step("되돌려줘", "reverted", expect: 1)
        try said.joined(separator: "\n").write(to: directory.appendingPathComponent("said.txt"), atomically: true, encoding: .utf8)
        let folders = try FileManager.default.contentsOfDirectory(atPath: support.appendingPathComponent("plugins/\(id)").path).sorted()
        guard folders == ["1", "2"] else { throw PanelCheckError.failed("version folders \(folders)") }
        print("DARVIS_HALO_PLUGINS_LIVE_OK id=\(id) folders=\(folders.joined(separator: ","))")
    }
}

struct HaloPluginNotchRow: View {
    static let height: CGFloat = HaloBoardHost.maxHeight
    static let rowHeight: CGFloat = height + 8
    let plugins: HaloPlugins

    var body: some View {
        if let shown = plugins.shown {
            HaloBoardView(shown: shown, plugins: plugins)
                .id("\(shown.id)/\(shown.version)")
                .frame(height: Self.height)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
                .darvisPadding(.horizontal, .regular).darvisPadding(.bottom, .compact)
                .accessibilityLabel("\(shown.name) 플러그인")
        }
    }
}

struct HaloBoardView: NSViewRepresentable {
    let shown: HaloPlugins.Shown
    let plugins: HaloPlugins

    final class Coordinator { var host: HaloBoardHost? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebViewBox {
        let id = shown.id, name = shown.name, plugins = plugins
        let host = HaloBoardHost(bundle: shown.bundle, state: shown.state, onState: { patch in
            nonisolated(unsafe) let patch = patch
            return await plugins.setState(id: id, patch: patch)
        })
        host.onError = { text in plugins.boardFailed(name: name, text) }
        context.coordinator.host = host
        return WKWebViewBox(host.webView)
    }

    func updateNSView(_ view: WKWebViewBox, context: Context) {
        context.coordinator.host?.update(state: shown.state)
    }

    static func dismantleNSView(_ view: WKWebViewBox, coordinator: Coordinator) { coordinator.host?.stop() }
}

final class WKWebViewBox: NSView {
    init(_ web: NSView) {
        super.init(frame: .zero)
        web.translatesAutoresizingMaskIntoConstraints = false
        addSubview(web)
        NSLayoutConstraint.activate([web.leadingAnchor.constraint(equalTo: leadingAnchor), web.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     web.topAnchor.constraint(equalTo: topAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
    required init?(coder: NSCoder) { nil }
}
