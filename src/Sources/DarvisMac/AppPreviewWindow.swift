import AppKit
import WebKit
import DarvisCore

@MainActor
final class AppPreviewWindow: NSObject, NSWindowDelegate, WKNavigationDelegate {
    private static var open: [UUID: AppPreviewWindow] = [:]

    private let id: UUID
    private let url: URL
    private let folder: URL?
    private var window: NSWindow?

    private init(id: UUID, url: URL, folder: URL?) { self.id = id; self.url = url; self.folder = folder }

    static func show(_ task: TaskRecord, seen: URL? = nil) {
        guard let url = task.previewURL ?? seen else { return }
        if let shown = open[task.id], shown.url == url, let window = shown.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        open[task.id]?.window?.close()
        var folder: URL?
        if url.isFileURL {
            guard let readable = AppPreview.readableFolder(for: url, folder: AppPreview.folder(of: task)) else { return }
            folder = readable
        }
        let shown = AppPreviewWindow(id: task.id, url: url, folder: folder)
        open[task.id] = shown
        Task { await shown.load() }
    }

    private func load() async {
        guard Self.open[id] === self else { return }
        guard let config = await AppPreviewWeb.configuration(for: url, folder: folder), Self.open[id] === self else {
            if Self.open[id] === self { Self.open[id] = nil }
            return
        }
        let size = AppPreviewSnapshots.size
        let web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = AppPreviewWeb.uiDelegate
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "앱 · " + (url.isFileURL ? url.lastPathComponent : url.absoluteString)
        window.contentView = web
        window.delegate = self
        window.center()
        self.window = window
        if let folder { web.loadFileURL(url, allowingReadAccessTo: folder) } else { web.load(URLRequest(url: url)) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        (window?.contentView as? WKWebView)?.stopLoading()
        if Self.open[id] === self { Self.open[id] = nil }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        decisionHandler(AppPreviewWeb.allows(navigationAction.request.url, preview: url, folder: folder) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(AppPreviewWeb.allows(navigationResponse) ? .allow : .cancel)
    }
}
