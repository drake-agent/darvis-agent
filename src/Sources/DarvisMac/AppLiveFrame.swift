import AppKit
import SwiftUI
import WebKit
import DarvisCore
import DarvisUI

@MainActor
final class AppLiveFrame: NSObject {
    static let pageZoom: CGFloat = CallCanvasNodeMetrics.appSize.width / AppPreviewSnapshots.size.width
    static let messageName = "darvisPick"

    private(set) var id: UUID?
    private(set) var url: URL?
    private var folder: URL?
    private(set) var web: WKWebView?
    private weak var state: CallWindowState?
    private var generation = 0
    var sendingElement = false
    var elementSendText: String?
    private var keptCards: [UUID: (edit: CanvasElementEdit, image: CGImage?)] = [:]

    func open(_ task: TaskRecord, seen: URL?, state: CallWindowState) {
        guard let url = task.previewURL ?? seen else { return }
        if id == task.id, self.url == url, web != nil { return }
        close()
        var folder: URL?
        if url.isFileURL {
            guard let readable = AppPreview.readableFolder(for: url, folder: AppPreview.folder(of: task)) else { return }
            folder = readable
        }
        generation += 1
        let mine = generation
        self.state = state
        id = task.id
        self.url = url
        self.folder = folder
        state.liveApp = task.id
        state.liveAppPicking = false
        if let kept = keptCards.removeValue(forKey: task.id) {
            state.canvasElement = kept.edit
            state.canvasElementImage = kept.image
        }
        Task { [weak self] in
            guard let config = await AppPreviewWeb.configuration(for: url, folder: folder) else {
                if let self, self.generation == mine { self.close(); state.appShots[task.id] = CallCanvasAppShot(image: state.appShots[task.id]?.image, failed: true) }
                return
            }
            guard let self, self.generation == mine else { return }
            config.userContentController.addUserScript(WKUserScript(source: AppLivePick.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            config.userContentController.add(WeakMessageHandler(self), name: Self.messageName)
            let web = WKWebView(frame: NSRect(origin: .zero, size: CallCanvasNodeMetrics.appSize), configuration: config)
            web.pageZoom = Self.pageZoom
            web.navigationDelegate = self
            web.uiDelegate = AppPreviewWeb.uiDelegate
            web.setAccessibilityLabel("라이브 앱 · " + CallCanvasAppFrame.address(url))
            self.web = web
            if let folder { web.loadFileURL(url, allowingReadAccessTo: folder) } else { web.load(URLRequest(url: url)) }
            state.liveAppReady = true
        }
    }

    func dropCard(of app: UUID) { keptCards[app] = nil }

    func close() {
        generation += 1
        web?.stopLoading()
        web?.navigationDelegate = nil
        web?.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageName)
        web?.removeFromSuperview()
        web = nil
        if let state {
            if let edit = state.canvasElement, !edit.isEmpty { keptCards[edit.app] = (edit, state.canvasElementImage) }
            state.liveApp = nil
            state.liveAppReady = false
            state.liveAppPicking = false
            state.canvasElement = nil
            state.canvasElementImage = nil
            state.canvasElementRefused = nil
        }
        id = nil
        url = nil
        folder = nil
    }

    func view(for frame: UUID) -> AnyView? {
        guard frame == id, let web else { return nil }
        return AnyView(AppLiveWebView(web: web))
    }

    func ownsKeys(in window: NSWindow?) -> Bool {
        guard let web, let responder = window?.firstResponder as? NSView else { return false }
        return responder === web || responder.isDescendant(of: web)
    }

    func setPicking(_ on: Bool) {
        guard let web else { return }
        state?.liveAppPicking = on
        web.callAsyncJavaScript("window.__darvis && window.__darvis.pick(on)", arguments: ["on": on], in: nil, in: .page) { _ in }
        if on { web.window?.makeFirstResponder(web) }
    }

    func apply(_ edit: CanvasElementEdit) {
        guard onPickedPage(edit) else { return }
        web?.callAsyncJavaScript("return window.__darvis ? window.__darvis.apply(sel, edits) : false",
                                 arguments: ["sel": edit.selector, "edits": edit.edits], in: nil, in: .page) { _ in }
    }

    func onPickedPage(_ edit: CanvasElementEdit) -> Bool {
        guard let page = edit.page else { return true }
        return web?.url?.absoluteString == page
    }

    private func picture(of edit: CanvasElementEdit) async -> CGImage? {
        guard let web, edit.rect.width > 0, edit.rect.height > 0 else { return nil }
        let zoom = web.pageZoom
        let rect = CGRect(x: edit.rect.minX * zoom, y: edit.rect.minY * zoom, width: edit.rect.width * zoom, height: edit.rect.height * zoom)
            .intersection(CGRect(origin: .zero, size: web.bounds.size))
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return nil }
        let config = WKSnapshotConfiguration()
        config.rect = rect
        config.snapshotWidth = NSNumber(value: Double(min(rect.width * 2, CallCanvasNodeMetrics.elementCardWidth * 2)))
        return await withCheckedContinuation { done in
            web.takeSnapshot(with: config) { image, _ in done.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }
        }
    }

    fileprivate func picked(_ body: Any, from web: WKWebView) {
        guard web === self.web, let id, let state, state.liveAppPicking,
              var edit = CanvasElementEdit.picked(body, app: id) else { return }
        state.liveAppPicking = false
        guard state.canvasElement?.isEmpty != false else { return }
        edit.page = web.url?.absoluteString
        state.canvasElement = edit
        state.canvasElementImage = nil
        state.canvasElementRefused = nil
        Task { [weak self] in
            guard let image = await self?.picture(of: edit), state.canvasElement?.pick == edit.pick else { return }
            state.canvasElementImage = image
        }
    }
}

extension AppLiveFrame: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard webView === web, let url else { decisionHandler(.cancel); return }
        decisionHandler(AppPreviewWeb.allows(navigationAction.request.url, preview: url, folder: folder) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(AppPreviewWeb.allows(navigationResponse) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web, let state else { return }
        if state.liveAppPicking { setPicking(true) }
        if let edit = state.canvasElement, !edit.edits.isEmpty { apply(edit) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === web { close() }
    }
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var frame: AppLiveFrame?
    init(_ frame: AppLiveFrame) { self.frame = frame }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        guard let web = message.webView else { return }
        MainActor.assumeIsolated { frame?.picked(body, from: web) }
    }
}

private struct AppLiveWebView: NSViewRepresentable {
    let web: WKWebView

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        attach(to: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) {
        if web.superview !== host { attach(to: host) }
    }

    private func attach(to host: NSView) {
        web.removeFromSuperview()
        web.frame = host.bounds
        web.autoresizingMask = [.width, .height]
        host.addSubview(web)
    }
}

enum AppLivePick {
    static var script: String {
        let props = CanvasElementEdit.properties.map { "'\($0)'" }.joined(separator: ",")
        return """
        (() => {
          if (window.__darvis) return;
          const props = [\(props)];
          let on = false, box = null;
          const saved = new Map();
          const path = (el) => {
            const parts = [];
            // Tag steps only: an id, a class or any other page string never leaves the page.
            while (el && el.nodeType === 1 && el !== document.body && el !== document.documentElement) {
              let i = 1, s = el;
              while ((s = s.previousElementSibling)) if (s.tagName === el.tagName) i++;
              parts.unshift(el.tagName.toLowerCase() + ':nth-of-type(' + i + ')');
              el = el.parentElement;
            }
            parts.unshift('body');
            return parts.join(' > ');
          };
          const show = (el) => {
            if (!box) {
              box = document.createElement('div');
              box.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;border:2px solid #ff8a3d;background:rgba(255,138,61,.12);border-radius:3px';
              document.documentElement.appendChild(box);
            }
            const r = el.getBoundingClientRect();
            Object.assign(box.style, { left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px', display: 'block' });
          };
          const hide = () => { if (box) box.style.display = 'none'; };
          const swallow = (e) => { if (on) { e.preventDefault(); e.stopPropagation(); } };
          addEventListener('mousemove', (e) => { if (on && e.target && e.target !== box) show(e.target); }, true);
          addEventListener('mousedown', swallow, true);
          addEventListener('mouseup', swallow, true);
          addEventListener('click', (e) => {
            if (!on) return;
            e.preventDefault(); e.stopPropagation();
            const el = e.target;
            if (!el || el === box || el.nodeType !== 1) return;
            on = false; hide();
            const cs = getComputedStyle(el), styles = {};
            props.forEach((p) => { styles[p] = cs.getPropertyValue(p); });
            const r = el.getBoundingClientRect();
            const leaf = el.children.length === 0;
            window.webkit.messageHandlers.\(AppLiveFrame.messageName).postMessage({
              selector: path(el), tag: el.tagName, text: leaf ? el.textContent : null, styles,
              rect: { x: r.left, y: r.top, width: r.width, height: r.height }
            });
          }, true);
          window.__darvis = {
            pick(v) { on = !!v; if (!on) hide(); },
            apply(sel, edits) {
              const el = document.querySelector(sel);
              if (!el) return false;
              if (!saved.has(sel)) saved.set(sel, { style: el.getAttribute('style'), text: el.children.length === 0 ? el.textContent : null });
              const s = saved.get(sel);
              if (s.style === null) el.removeAttribute('style'); else el.setAttribute('style', s.style);
              if (s.text !== null) el.textContent = s.text;
              for (const [k, v] of Object.entries(edits || {})) {
                if (k === 'text') { if (s.text !== null) el.textContent = v; }
                else if (props.includes(k)) el.style.setProperty(k, v);
              }
              return true;
            }
          };
        })();
        """
    }
}

@MainActor
func appLivePickCheck(to directory: URL) async throws {
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let folder = fm.temporaryDirectory.appendingPathComponent("darvis-app-live-pick-\(UUID())", isDirectory: true)
    defer { try? fm.removeItem(at: folder) }
    try fm.createDirectory(at: folder.appendingPathComponent("site"), withIntermediateDirectories: true)
    let page = """
    <!doctype html><meta charset="utf-8"><body style="font:28px -apple-system;padding:48px;background:#fff">
    <h1>커피</h1><button id="buy" style="padding:8px">사기</button><p>원두 · 200g</p><p class="note">메모</p><form id="up" action="/u?_csrf=TOKEN1" data-k="TOKEN2"><input type="hidden" name="_csrf" value="TOKEN3"><input name="q" value="TOKEN4"></form></body>
    """ // copy:fixture
    try Data(page.utf8).write(to: folder.appendingPathComponent("site/index.html"))
    var task = TaskRecord(kind: .codex, title: "커피", prompt: "커피", target: "Codex", status: .running) // copy:fixture
    task.projectPath = folder.path
    task.narration = "DARVIS-PREVIEW: site/index.html"
    let state = CallWindowState()
    let frame = AppLiveFrame()
    defer { frame.close() }
    func fail(_ what: String) -> Error { DarvisError.unsupported("app live pick: \(what)") }
    func wait(_ what: String, seconds: Double = 10, _ done: () async -> Bool) async throws {
        let end = Deadline(seconds: seconds)
        while !end.expired { if await done() { return }; try await Task.sleep(for: .milliseconds(100)) }
        throw fail(what)
    }
    func js(_ source: String) async -> Any? {
        guard let web = frame.web else { return nil }
        return try? await web.callAsyncJavaScript(source, arguments: [:], in: nil, contentWorld: .page)
    }

    frame.open(task, seen: nil, state: state)
    guard state.liveApp == task.id else { throw fail("not live") }
    try await wait("no web view") { frame.web != nil }
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: CallCanvasNodeMetrics.appSize.width, height: CallCanvasNodeMetrics.appSize.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.orderOut(nil) }
    window.contentView?.addSubview(frame.web!)
    window.orderBack(nil)
    try await wait("page not loaded") { (await js("return document.readyState === 'complete' && typeof window.__darvis === 'object'") as? Bool) == true }

    _ = await js("window.webkit.messageHandlers.\(AppLiveFrame.messageName).postMessage({selector:'#buy',tag:'BUTTON',text:'x',html:'<b>',styles:{},rect:{}}); return true")
    try await Task.sleep(for: .milliseconds(300))
    guard state.canvasElement == nil else { throw fail("an unasked message made a card") }

    let buy = "body > button:nth-of-type(1)"
    frame.setPicking(true)
    for selector in ["#buy", "button.x", "button[data-k]", "body > #buy"] {
        _ = await js("window.webkit.messageHandlers.\(AppLiveFrame.messageName).postMessage({selector:'\(selector)',tag:'BUTTON',text:'x',styles:{},rect:{}}); return true")
    }
    try await Task.sleep(for: .milliseconds(300))
    guard state.canvasElement == nil, state.liveAppPicking else { throw fail("a page-supplied selector made a card") }
    _ = await js("document.getElementById('buy').click(); return true")
    try await wait("button not picked") { state.canvasElement != nil }
    guard var edit = state.canvasElement, edit.selector == buy, edit.tag == "button", edit.text == "사기", !state.liveAppPicking,
          edit.original["padding"] == "8px" else { throw fail("wrong pick \(String(describing: state.canvasElement))") }
    try await wait("no element picture") { state.canvasElementImage != nil }
    if let image = state.canvasElementImage {
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("app-live-pick-element.png"))
    }

    guard !edit.set("color", "red; position:fixed"), !edit.set("background-color", "url(https://example.com/x.png)") else { throw fail("a bad value passed") }
    guard edit.set("background-color", "rgb(255, 0, 0)"), edit.set("text", "지금 사기") else { throw fail("a good value was refused") }
    frame.apply(edit)
    try await wait("change not tried on the page") {
        (await js("const b = document.getElementById('buy'); return getComputedStyle(b).backgroundColor === 'rgb(255, 0, 0)' && b.textContent === '지금 사기'") as? Bool) == true
    }
    guard let page = edit.page.flatMap(URL.init(string:)), let prompt = edit.prompt(page: page), prompt.contains(buy),
          prompt.contains("background-color"), prompt.contains("지금 사기"), prompt.contains("캔버스에서 \(CanvasElementEdit.fileAddress) 화면"),
          !prompt.contains(page.standardizedFileURL.path), !prompt.contains("index.html"), !prompt.contains("#buy"), !prompt.contains("8px") else { throw fail("prompt misses the change: \(edit.page.flatMap(URL.init(string:)).flatMap { edit.prompt(page: $0) } ?? "nil")") }
    edit.edits = [:]
    frame.apply(edit)
    try await wait("change not put back") {
        (await js("const b = document.getElementById('buy'); return b.getAttribute('style') === 'padding:8px' && b.textContent === '사기'") as? Bool) == true
    }

    frame.setPicking(true)
    _ = await js("document.querySelectorAll('p')[1].click(); return true")
    try await wait("paragraph not picked") { state.canvasElement?.selector != buy }
    guard let second = state.canvasElement, second.selector == "body > p:nth-of-type(2)",
          (await js("return document.querySelector(\"\(second.selector)\").textContent === '메모'") as? Bool) == true else {
        throw fail("wrong path \(state.canvasElement?.selector ?? "nil")")
    }

    try Data(#"<!doctype html><meta charset="utf-8"><body><button id="buy">다른 페이지</button></body>"#.utf8) // copy:fixture
        .write(to: folder.appendingPathComponent("site/b.html"))
    frame.setPicking(true)
    _ = await js("document.getElementById('buy').click(); return true")
    try await wait("button not picked again") { state.canvasElement?.selector == buy }
    guard var onFirst = state.canvasElement, onFirst.page?.hasSuffix("site/index.html") == true else { throw fail("no picked page") }
    _ = onFirst.set("text", "첫 페이지만") // copy:fixture
    state.canvasElement = onFirst
    frame.apply(onFirst)
    try await wait("first page not changed") { (await js("return document.getElementById('buy').textContent === '첫 페이지만'") as? Bool) == true }
    _ = await js("location.href = 'b.html'; return true")
    try await wait("second page not loaded") { (await js("return location.pathname.endsWith('b.html') && document.readyState === 'complete'") as? Bool) == true }
    try await Task.sleep(for: .milliseconds(400))
    frame.apply(onFirst)
    try await Task.sleep(for: .milliseconds(300))
    guard (await js("return document.getElementById('buy').textContent === '다른 페이지'") as? Bool) == true, !frame.onPickedPage(onFirst) else {
        throw fail("the card's change reached another page")
    }

    _ = await js("location.href = 'index.html'; return true")
    try await wait("first page not back") { (await js("return location.pathname.endsWith('index.html') && document.readyState === 'complete' && typeof window.__darvis === 'object'") as? Bool) == true }
    frame.setPicking(true)
    _ = await js("document.getElementById('up').click(); return true")
    try await wait("pick not ended") { !state.liveAppPicking }
    guard state.canvasElement == onFirst else { throw fail("a new pick replaced a card with changes") }

    state.canvasElement = nil
    frame.setPicking(true)
    _ = await js("document.getElementById('up').click(); return true")
    try await wait("form not picked") { state.canvasElement?.tag == "form" }
    guard var form = state.canvasElement, form.selector == "body > form:nth-of-type(1)" else {
        throw fail("form path \(state.canvasElement?.selector ?? "nil")")
    }
    form.note = "테두리 둥글게" // copy:fixture
    _ = form.set("border-radius", "12px")
    guard let formPrompt = form.prompt(page: URL(string: form.page ?? "")!), !(1...4).contains(where: { formPrompt.contains("TOKEN\($0)") }),
          !formPrompt.contains("#up"), !formPrompt.contains("_csrf"), formPrompt.contains("border-radius → 12px") else { throw fail("form prompt: \(form.prompt(page: URL(string: form.page ?? "")!) ?? "nil")") }

    frame.close()
    guard state.liveApp == nil, state.canvasElement == nil, frame.web == nil else { throw fail("close left state") }
    print("app live pick: \(edit.selector) · \(second.selector) · \(form.selector)")
    print("DARVIS_APP_LIVE_PICK_OK")
}
