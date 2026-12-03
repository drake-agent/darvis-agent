import AppKit
import WebKit
import DarvisCore
import DarvisUI

@MainActor
final class AppPreviewSnapshots: NSObject {
    static let size = CGSize(width: 1280, height: 800)
    static let interval: TimeInterval = 2
    static let loadLimit: TimeInterval = 15

    private final class Loader {
        let url: URL
        let folder: URL?
        var web: WKWebView?
        var navigation: WKNavigation?
        var startedAt: Date?
        var triedAt = Date.distantPast
        var finalLoad = false
        var finalShot = false
        init(url: URL, folder: URL?) { self.url = url; self.folder = folder }
    }

    private var loaders: [UUID: Loader] = [:]
    private var host: NSWindow?
    private weak var state: CallWindowState?

    func sync(_ tasks: [TaskRecord]?, state: CallWindowState) {
        self.state = state
        guard let tasks else { stop(); return }
        let seen = CallCanvasAppFrame.seenPreviews(state.appPreviewsSeen, tasks: tasks, since: state.since)
        if seen != state.appPreviewsSeen { state.appPreviewsSeen = seen }
        let frames = CallCanvasAppFrame.frames(in: tasks, since: state.since, seen: seen)
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shown = Set(frames.map(\.id))
        for id in loaders.keys where !shown.contains(id) { drop(id) }
        let now = Date()
        for frame in frames {
            guard let task = byID[frame.id] else { continue }
            if let loader = loaders[frame.id], loader.url != frame.url { drop(frame.id) }
            let folder: URL?
            if frame.url.isFileURL {
                guard let readable = AppPreview.readableFolder(for: frame.url, folder: AppPreview.folder(of: task)) else {
                    drop(frame.id); state.appShots[frame.id] = CallCanvasAppShot(image: state.appShots[frame.id]?.image, failed: true)
                    continue
                }
                folder = readable
            } else { folder = nil }
            let loader = loaders[frame.id] ?? { let made = Loader(url: frame.url, folder: folder); loaders[frame.id] = made; return made }()
            if let started = loader.startedAt {
                if now.timeIntervalSince(started) > Self.loadLimit { loader.web?.stopLoading(); finished(frame.id, failed: true) }
                continue
            }
            let terminal = frame.status.isTerminal
            guard !terminal || !loader.finalShot, now.timeIntervalSince(loader.triedAt) >= Self.interval else { continue }
            load(frame.id, loader, final: terminal)
        }
    }

    func stop() {
        for id in Array(loaders.keys) { drop(id) }
        host?.orderOut(nil)
    }

    private func drop(_ id: UUID) {
        guard let loader = loaders.removeValue(forKey: id) else { return }
        loader.web?.stopLoading()
        loader.web?.navigationDelegate = nil
        loader.web?.removeFromSuperview()
    }

    private func load(_ id: UUID, _ loader: Loader, final: Bool) {
        loader.triedAt = Date()
        loader.startedAt = Date()
        loader.finalLoad = final
        if let web = loader.web {
            start(web, loader)
            return
        }
        Task { [weak self] in
            guard let self, let config = await AppPreviewWeb.configuration(for: loader.url, folder: loader.folder) else {
                self?.finished(id, failed: true); return
            }
            guard loaders[id] === loader else { return }
            let web = WKWebView(frame: NSRect(origin: .zero, size: Self.size), configuration: config)
            web.navigationDelegate = self
            web.uiDelegate = AppPreviewWeb.uiDelegate
            hostWindow().contentView?.addSubview(web)
            loader.web = web
            start(web, loader)
        }
    }

    private func start(_ web: WKWebView, _ loader: Loader) {
        if let folder = loader.folder {
            loader.navigation = web.loadFileURL(loader.url, allowingReadAccessTo: folder)
        } else {
            loader.navigation = web.load(URLRequest(url: loader.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.loadLimit))
        }
    }

    private func hostWindow() -> NSWindow {
        if let host { if !host.isVisible { host.orderBack(nil) }; return host }
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: Self.size.width, height: Self.size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .canJoinAllSpaces]
        window.contentView = NSView(frame: NSRect(origin: .zero, size: Self.size))
        window.orderBack(nil)
        host = window
        return window
    }

    private func id(of web: WKWebView) -> UUID? { loaders.first { $0.value.web === web }?.key }

    private func finished(_ id: UUID, failed: Bool, image: CGImage? = nil) {
        if let loader = loaders[id] {
            loader.startedAt = nil
            if !failed, loader.finalLoad { loader.finalShot = true }
        }
        guard let state else { return }
        state.appShots[id] = CallCanvasAppShot(image: image ?? state.appShots[id]?.image, failed: failed)
    }

    private func snapshot(_ id: UUID, _ web: WKWebView) {
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(origin: .zero, size: Self.size)
        web.takeSnapshot(with: config) { [weak self] image, _ in
            Task { @MainActor in
                guard let self else { return }
                let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                self.finished(id, failed: cg == nil, image: cg)
            }
        }
    }
}

extension AppPreviewSnapshots: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let id = id(of: webView), let loader = loaders[id] else { decisionHandler(.cancel); return }
        decisionHandler(AppPreviewWeb.allows(navigationAction.request.url, preview: loader.url, folder: loader.folder) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(AppPreviewWeb.allows(navigationResponse) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let id = id(of: webView), loaders[id]?.navigation === navigation else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.loaders[id]?.web === webView else { return }
            self.snapshot(id, webView)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let id = id(of: webView), loaders[id]?.navigation === navigation { finished(id, failed: true) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let id = id(of: webView), loaders[id]?.navigation === navigation { finished(id, failed: true) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let id = id(of: webView) else { return }
        drop(id)
        finished(id, failed: true)
    }
}

@MainActor
enum AppPreviewWeb {
    static func configuration(for url: URL, folder: URL?) async -> WKWebViewConfiguration? {
        guard let allowed = allowedPrefix(for: url, folder: folder) else { return nil }
        let rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "^" + NSRegularExpression.escapedPattern(for: allowed)], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^data:"], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^blob:"], "action": ["type": "ignore-previous-rules"]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return nil }
        let identifier = "darvis-app-preview-" + String(allowed.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
        guard let list = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: String(identifier.suffix(200)), encodedContentRuleList: String(decoding: data, as: UTF8.self)) else { return nil }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(list)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        return config
    }

    static func allowedPrefix(for url: URL, folder: URL?) -> String? {
        if url.isFileURL {
            guard let folder else { return nil }
            let text = folder.standardizedFileURL.absoluteString
            return text.hasSuffix("/") ? text : text + "/"
        }
        guard let checked = AppPreview.resolve(url.absoluteString, folder: nil), let host = checked.host, let port = checked.port else { return nil }
        return "http://" + (host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host) + ":\(port)/"
    }

    static func allows(_ target: URL?, preview: URL, folder: URL?) -> Bool {
        guard let target else { return false }
        if target.scheme == "about" { return target.absoluteString == "about:blank" }
        if preview.isFileURL {
            guard target.isFileURL, let folder else { return false }
            let resolved = target.standardizedFileURL.resolvingSymlinksInPath()
            return AppPreview.inside(resolved, folder.standardizedFileURL.resolvingSymlinksInPath())
        }
        return target.scheme?.lowercased() == "http" && target.host?.lowercased() == preview.host?.lowercased() && target.port == preview.port
    }

    static func allows(_ response: WKNavigationResponse) -> Bool {
        response.canShowMIMEType
    }

    static let uiDelegate = NoNewWindows()

    final class NoNewWindows: NSObject, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    }
}

@MainActor
func appPreviewLiveCheck(to directory: URL) async throws {
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let folder = fm.temporaryDirectory.appendingPathComponent("darvis-app-preview-live-\(UUID())", isDirectory: true)
    defer { try? fm.removeItem(at: folder) }
    try fm.createDirectory(at: folder.appendingPathComponent("site"), withIntermediateDirectories: true)
    let page = """
    <!doctype html><meta charset="utf-8"><body style="font:28px -apple-system;padding:48px;background:#fff">
    <h1>가계부</h1><p id="sum">합계 · 412,300원</p><img src="https://example.com/x.png" alt="">
    <script>document.getElementById('sum').textContent += ' · JS ok'</script></body>
    """
    try Data(page.utf8).write(to: folder.appendingPathComponent("site/index.html"))
    let port = Int.random(in: 52_000...58_000)
    let server = Process() // pattern-ok:
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", folder.appendingPathComponent("site").path]
    server.standardOutput = FileHandle.nullDevice; server.standardError = FileHandle.nullDevice
    try server.run()
    defer { server.terminate() }
    try await Task.sleep(for: .seconds(1))

    let since = Date().addingTimeInterval(-60) // pattern-ok:
    var file = TaskRecord(kind: .codex, title: "가계부", prompt: "가계부", target: "Codex", status: .running, createdAt: since.addingTimeInterval(1))
    file.projectPath = folder.path
    file.narration = "DARVIS-PREVIEW: site/index.html"
    var http = TaskRecord(kind: .claude, title: "대시보드", prompt: "대시보드", target: "Claude Code", status: .running, createdAt: since.addingTimeInterval(2))
    http.narration = "DARVIS-PREVIEW: http://localhost:\(port)"
    let state = CallWindowState()
    state.since = since
    let snapshots = AppPreviewSnapshots()
    defer { snapshots.stop() }
    let end = Deadline(seconds: 20)
    while !end.expired, [file.id, http.id].contains(where: { state.appShots[$0]?.image == nil }) {
        snapshots.sync([file, http], state: state)
        try await Task.sleep(for: .milliseconds(250))
    }
    for (name, task) in [("file", file), ("http", http)] {
        guard let image = state.appShots[task.id]?.image else {
            throw DarvisError.unsupported("app preview \(name): no snapshot (failed: \(state.appShots[task.id]?.failed == true))")
        }
        let rep = NSBitmapImageRep(cgImage: image)
        try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("app-preview-\(name).png"))
        print("app preview \(name): \(image.width)×\(image.height)")
    }
    snapshots.sync(nil, state: state)
    print("DARVIS_APP_PREVIEW_LIVE_OK")
}
