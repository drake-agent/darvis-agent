import AppKit
import Foundation
import SwiftUI
import WebKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
final class CanvasBrowserRuntime: NSObject {
    let workspace: CanvasBrowserWorkspace
    private let codexExecutable: () -> URL?
    private let logDirectory: URL

    var webViews: [UUID: WKWebView] = [:]
    private var tileByWebView: [ObjectIdentifier: UUID] = [:]
    private var loadWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var activeTileID: UUID?
    var currentNoteID: UUID?
    private var currentAgent: CanvasBrowserAgent?
    private var runTask: Task<Void, Never>?
    private var loginWaiter: CheckedContinuation<Void, Error>?
    private var loginTileID: UUID?
    var remoteSessionByDriverTile: [UUID: String] = [:]
    var canvasTileByDriverTile: [UUID: UUID] = [:]
    var activeRemoteHandoffSessionID: String?
    var activeRemoteHandoffTileID: UUID?
    var activeRemoteStartedAt: Date?

    static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

    init(workspace: CanvasBrowserWorkspace,
         codexExecutable: @escaping () -> URL? = { AgentExecutables.locate(.codex) },
         logDirectory: URL = FileManager.default.temporaryDirectory) {
        self.workspace = workspace
        self.codexExecutable = codexExecutable
        self.logDirectory = logDirectory
        super.init()
        bindWorkspace()
    }

    private func bindWorkspace() {
        workspace.webViewProvider = { [weak self] id in
            guard let self, let web = self.webViews[id] else { return nil }
            return AnyView(CanvasBrowserWebView(webView: web))
        }
        workspace.onExplore = { [weak self] input in
            self?.explore(input)
        }
        workspace.onDo = { [weak self] prompt in
            self?.startAgentTask(prompt)
        }
        workspace.onStop = { [weak self] in
            self?.stopAgent()
        }
        workspace.onResumeLogin = { [weak self] in
            self?.resumeLogin()
        }
        workspace.onTileNavigate = { [weak self] id, input in
            self?.navigate(tileID: id, input: input)
        }
        workspace.onTileBack = { [weak self] id in
            self?.webViews[id]?.goBack()
        }
        workspace.onTileForward = { [weak self] id in
            self?.webViews[id]?.goForward()
        }
        workspace.onTileReload = { [weak self] id in
            self?.webViews[id]?.reload()
        }
        workspace.onTileClose = { [weak self] id in
            self?.closeTile(id)
        }
        workspace.onTileOpenExternal = { [weak self] id in
            guard let self, let url = self.webViews[id]?.url ?? self.workspace.tile(id: id)?.url else { return }
            NSWorkspace.shared.open(url)
        }
        workspace.onClearAll = { [weak self] in
            self?.clearAll()
        }
    }

    func ownsKeys(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return webViews.values.contains { responder === $0 || responder.isDescendant(of: $0) }
    }

    @discardableResult
    func explore(_ rawInput: String, parentTileID: UUID? = nil) -> UUID? {
        guard let url = CanvasBrowserURL.resolve(rawInput, searchWhenPlainText: true) else { return nil }
        let tile = spawnTile(url: url, parentNoteID: nil, parentTileID: parentTileID, byAgent: false)
        return tile.id
    }

    func startAgentTask(_ rawPrompt: String) {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        stopAgent()

        let note = workspace.addNote(prompt: prompt)
        currentNoteID = note.id
        workspace.activity = []
        workspace.activityExpanded = true
        workspace.autoFollow = true
        let startedAt = Date()
        workspace.runState = .running(headline: "생각 중", startedAt: startedAt)

        guard let executable = codexExecutable() else {
            workspace.runState = .failed(message: "Codex 없음 · 로그인 확인", elapsed: 0)
            return
        }

        let driver: any CanvasBrowserDriver = EstateBrowserConfig.fromEnvironment()
            .map { makeEstateBrowserDriver(config: $0, startedAt: startedAt) }
            ?? CanvasBrowserDriverBridge(runtime: self)
        let agent = CanvasBrowserAgent(
            executable: executable,
            goal: prompt,
            driver: driver,
            logDirectory: logDirectory
        )
        currentAgent = agent
        runTask = Task { [weak self] in
            let outcome = await agent.run()
            await MainActor.run {
                guard let self, self.currentAgent === agent else { return }
                let elapsed = Date().timeIntervalSince(startedAt)
                self.currentAgent = nil
                self.runTask = nil
                self.workspace.setActiveAgentTile(nil)
                switch outcome {
                case .completed(let summary):
                    self.workspace.runState = .completed(headline: summary, elapsed: elapsed)
                case .cancelled:
                    self.workspace.runState = .cancelled(elapsed: elapsed)
                case .failed(let message):
                    self.workspace.runState = .failed(message: message, elapsed: elapsed)
                }
            }
        }
    }

    func stopAgent() {
        if let waiter = loginWaiter {
            loginWaiter = nil
            if let tileID = loginTileID {
                workspace.updateTile(tileID) { $0.needsLogin = false }
            }
            loginTileID = nil
            waiter.resume(throwing: CanvasBrowserDriverError.loginCancelled)
        }
        let agent = currentAgent
        currentAgent = nil
        runTask?.cancel()
        runTask = nil
        if let agent {
            Task { await agent.cancel() }
        }
        workspace.setActiveAgentTile(nil)
        if case .running(_, let startedAt) = workspace.runState {
            workspace.runState = .cancelled(elapsed: Date().timeIntervalSince(startedAt))
        } else if case .waitingForLogin(_, _, let startedAt) = workspace.runState {
            workspace.runState = .cancelled(elapsed: Date().timeIntervalSince(startedAt))
        }
    }

    func resumeLogin() {
        if resumeRemoteHandoffIfNeeded() { return }
        guard let waiter = loginWaiter else { return }
        loginWaiter = nil
        if let tileID = loginTileID {
            workspace.updateTile(tileID) { $0.needsLogin = false }
        }
        loginTileID = nil
        waiter.resume()
    }

    func navigate(tileID: UUID, input: String) {
        guard let url = CanvasBrowserURL.resolve(input, searchWhenPlainText: true),
              let web = webViews[tileID] else { return }
        workspace.updateTile(tileID) {
            $0.url = url
            $0.host = CanvasBrowserURL.displayHost(of: url)
            $0.isLoading = true
        }
        web.load(URLRequest(url: url))
    }

    func closeTile(_ id: UUID) {
        if let web = webViews.removeValue(forKey: id) {
            tileByWebView.removeValue(forKey: ObjectIdentifier(web))
            web.stopLoading()
            web.navigationDelegate = nil
            web.uiDelegate = nil
            web.removeFromSuperview()
        }
        finishLoadWaiters(for: id)
        if activeTileID == id {
            activeTileID = workspace.tiles.last(where: { $0.id != id })?.id
        }
        if loginTileID == id, let waiter = loginWaiter {
            loginWaiter = nil
            loginTileID = nil
            waiter.resume(throwing: CanvasBrowserDriverError.loginCancelled)
        }
        workspace.removeTile(id)
    }

    func clearAll() {
        stopAgent()
        for id in Array(webViews.keys) {
            closeTile(id)
        }
        currentNoteID = nil
        activeTileID = nil
        workspace.resetAll()
    }

    @discardableResult
    func spawnTile(url: URL, parentNoteID: UUID?, parentTileID: UUID?, byAgent: Bool) -> CanvasBrowserTile {
        let tile = workspace.addTile(
            url: url,
            title: CanvasBrowserURL.displayHost(of: url),
            parentNoteID: parentNoteID,
            parentTileID: parentTileID,
            isActiveByAgent: byAgent
        )
        let web = makeWebView(size: tile.size)
        webViews[tile.id] = web
        tileByWebView[ObjectIdentifier(web)] = tile.id
        activeTileID = tile.id
        web.load(URLRequest(url: url))
        return tile
    }

    private func makeWebView(size: CGSize) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let script = WKUserScript(source: CanvasBrowserBridgeJS.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        let web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        web.customUserAgent = Self.desktopUserAgent
        web.allowsBackForwardNavigationGestures = true
        web.navigationDelegate = self
        web.uiDelegate = self
        return web
    }

    private func resolveTile(_ requestedID: UUID?) throws -> (UUID, WKWebView) {
        let targetID = requestedID ?? activeTileID ?? workspace.tiles.last?.id
        guard let targetID, let web = webViews[targetID] else {
            throw CanvasBrowserDriverError.tileNotFound
        }
        activeTileID = targetID
        workspace.setActiveAgentTile(targetID)
        return (targetID, web)
    }

    private func waitForLoad(_ tileID: UUID, timeout: TimeInterval = 12) async {
        guard let web = webViews[tileID], web.isLoading else {
            try? await Task.sleep(for: .milliseconds(350))
            return
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    self.loadWaiters[tileID, default: []].append(continuation)
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
            }
            _ = await group.next()
            group.cancelAll()
        }
        finishLoadWaiters(for: tileID)
        try? await Task.sleep(for: .milliseconds(550))
    }

    private func finishLoadWaiters(for tileID: UUID) {
        let waiters = loadWaiters.removeValue(forKey: tileID) ?? []
        for waiter in waiters { waiter.resume() }
    }

    func driverOpenPage(url: URL, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let tile = spawnTile(url: url, parentNoteID: currentNoteID, parentTileID: nil, byAgent: true)
        await waitForLoad(tile.id)
        return try await captureSnapshot(tileID: tile.id)
    }

    func driverReadPage(tileID: UUID?) async throws -> CanvasBrowserPageSnapshot {
        let (id, _) = try resolveTile(tileID)
        return try await captureSnapshot(tileID: id)
    }

    func driverClick(tileID: UUID?, ref: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let (id, web) = try resolveTile(tileID)
        try await ensureBridgeInjected(web)
        let label = reason.isEmpty ? "클릭" : String(reason.prefix(32))
        let result = try await evalJSON(web, function: "click", arguments: ["ref": ref, "label": label])
        guard result["ok"] as? Bool == true else {
            throw CanvasBrowserDriverError.elementNotFound(ref)
        }
        updateCursorFromJSResult(tileID: id, result: result, kind: .clicking, label: label)
        try? await Task.sleep(for: .milliseconds(500))
        if web.isLoading {
            await waitForLoad(id)
        } else {
            try? await Task.sleep(for: .milliseconds(350))
        }
        return try await captureSnapshot(tileID: id)
    }

    func driverTypeText(tileID: UUID?, ref: String, text: String, submit: Bool, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let (id, web) = try resolveTile(tileID)
        try await ensureBridgeInjected(web)
        let label = reason.isEmpty ? "입력 중" : String(reason.prefix(32))
        let result = try await evalJSON(web, function: "type", arguments: [
            "ref": ref, "text": text, "submit": submit, "label": label
        ])
        guard result["ok"] as? Bool == true else {
            throw CanvasBrowserDriverError.elementNotFound(ref)
        }
        updateCursorFromJSResult(tileID: id, result: result, kind: .typing, label: label)
        try? await Task.sleep(for: .milliseconds(450))
        if submit && web.isLoading {
            await waitForLoad(id)
        } else {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return try await captureSnapshot(tileID: id)
    }

    func driverPressKey(tileID: UUID?, key: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let (id, web) = try resolveTile(tileID)
        try await ensureBridgeInjected(web)
        _ = try await evalJSON(web, function: "press", arguments: ["key": key])
        try? await Task.sleep(for: .milliseconds(350))
        if web.isLoading { await waitForLoad(id) }
        return try await captureSnapshot(tileID: id)
    }

    func driverScrollPage(tileID: UUID?, direction: String, amount: Int) async throws -> CanvasBrowserPageSnapshot {
        let (id, web) = try resolveTile(tileID)
        try await ensureBridgeInjected(web)
        _ = try await evalJSON(web, function: "scroll", arguments: ["direction": direction, "amount": amount])
        workspace.setCursor(on: id, cursor: CanvasBrowserCursorState(normalizedX: 0.5, normalizedY: 0.5, kind: .scrolling, label: nil))
        try? await Task.sleep(for: .milliseconds(420))
        return try await captureSnapshot(tileID: id)
    }

    func driverSwitchPage(tileID: UUID) async throws -> CanvasBrowserPageSnapshot {
        let (id, _) = try resolveTile(tileID)
        return try await captureSnapshot(tileID: id)
    }

    func driverClosePage(tileID: UUID) async throws {
        guard webViews[tileID] != nil else { throw CanvasBrowserDriverError.tileNotFound }
        closeTile(tileID)
    }

    func driverListPages() -> [(id: UUID, title: String, url: String)] {
        workspace.tiles.map { ($0.id, $0.title, $0.url.absoluteString) }
    }

    func driverWaitForLogin(tileID: UUID, host: String) async throws -> CanvasBrowserPageSnapshot {
        let startedAt = workspace.runState.startedAt ?? Date()
        workspace.updateTile(tileID) { $0.needsLogin = true }
        workspace.runState = .waitingForLogin(tileID: tileID, host: host, startedAt: startedAt)
        workspace.requestFollow(tileID: tileID)
        loginTileID = tileID
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.loginWaiter = continuation
        }
        workspace.runState = .running(headline: "이어서 진행 중", startedAt: startedAt)
        return try await captureSnapshot(tileID: tileID)
    }

    private func ensureBridgeInjected(_ web: WKWebView) async throws {
        let ready = try? await web.evaluateJavaScript("Boolean(window.__darvisBrowser)") as? Bool
        if ready != true {
            _ = try await web.evaluateJavaScript(CanvasBrowserBridgeJS.script)
        }
    }

    private func evalJSON(_ web: WKWebView, function: String, arguments: [String: Any]) async throws -> [String: Any] {
        let body = "return JSON.stringify(window.__darvisBrowser ? window.__darvisBrowser.\(function)(arg) : {ok:false});"
        let raw = try await web.callAsyncJavaScript(body, arguments: ["arg": arguments], in: nil, contentWorld: .page)
        guard let str = raw as? String,
              let data = str.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["ok": false]
        }
        return dict
    }

    private func updateCursorFromJSResult(tileID: UUID, result: [String: Any], kind: CanvasBrowserCursorState.Kind, label: String?) {
        let nx = (result["nx"] as? NSNumber)?.doubleValue ?? 0.5
        let ny = (result["ny"] as? NSNumber)?.doubleValue ?? 0.5
        workspace.setCursor(on: tileID, cursor: CanvasBrowserCursorState(normalizedX: nx, normalizedY: ny, kind: kind, label: label))
    }

    private func captureSnapshot(tileID: UUID) async throws -> CanvasBrowserPageSnapshot {
        guard let web = webViews[tileID] else { throw CanvasBrowserDriverError.tileNotFound }
        try await ensureBridgeInjected(web)
        let raw = try await evalJSON(web, function: "snapshot", arguments: [:])
        let urlString = (raw["url"] as? String) ?? web.url?.absoluteString ?? ""
        let title = (raw["title"] as? String) ?? web.title ?? ""
        let text = (raw["text"] as? String) ?? ""
        let linkCount = (raw["linkCount"] as? NSNumber)?.intValue ?? 0
        let actionCount = (raw["actionCount"] as? NSNumber)?.intValue ?? 0
        let hasSensitive = (raw["hasSensitive"] as? Bool) ?? false
        let atEnd = (raw["atEnd"] as? Bool) ?? false
        let scrollY = (raw["scrollY"] as? NSNumber)?.doubleValue ?? 0
        let vw = (raw["vw"] as? NSNumber)?.doubleValue ?? Double(web.bounds.width)
        let vh = (raw["vh"] as? NSNumber)?.doubleValue ?? Double(web.bounds.height)

        var elements: [CanvasBrowserElement] = []
        if let rawElements = raw["elements"] as? [[String: Any]] {
            elements.reserveCapacity(rawElements.count)
            for item in rawElements {
                guard let ref = item["ref"] as? String, let tag = item["tag"] as? String else { continue }
                elements.append(CanvasBrowserElement(
                    ref: ref,
                    tag: tag,
                    role: (item["role"] as? String) ?? "",
                    label: (item["label"] as? String) ?? "",
                    placeholder: item["placeholder"] as? String,
                    value: item["value"] as? String,
                    href: item["href"] as? String,
                    x: (item["x"] as? NSNumber)?.doubleValue ?? 0,
                    y: (item["y"] as? NSNumber)?.doubleValue ?? 0,
                    width: (item["w"] as? NSNumber)?.doubleValue ?? 0,
                    height: (item["h"] as? NSNumber)?.doubleValue ?? 0,
                    disabled: (item["disabled"] as? Bool) ?? false,
                    isEditable: (item["editable"] as? Bool) ?? false,
                    isSensitive: (item["sensitive"] as? Bool) ?? false
                ))
            }
        }

        let snapshot = CanvasBrowserPageSnapshot(
            tileID: tileID, url: urlString, title: title, text: text,
            elements: elements, linkCount: linkCount, actionCount: actionCount,
            hasSensitiveField: hasSensitive, atEnd: atEnd, scrollY: scrollY,
            viewportWidth: max(vw, 1), viewportHeight: max(vh, 1)
        )
        workspace.updateTile(tileID) { tile in
            if let resolved = URL(string: urlString) {
                tile.url = resolved
                tile.host = CanvasBrowserURL.displayHost(of: resolved)
            }
            if !title.isEmpty { tile.title = title }
            tile.isLoading = web.isLoading
            tile.canGoBack = web.canGoBack
            tile.canGoForward = web.canGoForward
            tile.lastSummary = snapshot.countsSummary
        }
        return snapshot
    }

    private func syncTileNavState(_ webView: WKWebView) {
        guard let id = tileByWebView[ObjectIdentifier(webView)] else { return }
        workspace.updateTile(id) { tile in
            if let url = webView.url {
                tile.url = url
                tile.host = CanvasBrowserURL.displayHost(of: url)
            }
            if let title = webView.title, !title.isEmpty {
                tile.title = title
            }
            tile.isLoading = webView.isLoading
            tile.canGoBack = webView.canGoBack
            tile.canGoForward = webView.canGoForward
        }
    }
}

extension CanvasBrowserRuntime: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        syncTileNavState(webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        syncTileNavState(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        syncTileNavState(webView)
        if let id = tileByWebView[ObjectIdentifier(webView)] {
            finishLoadWaiters(for: id)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        syncTileNavState(webView)
        if let id = tileByWebView[ObjectIdentifier(webView)] {
            finishLoadWaiters(for: id)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        syncTileNavState(webView)
        if let id = tileByWebView[ObjectIdentifier(webView)] {
            finishLoadWaiters(for: id)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        let parentID = tileByWebView[ObjectIdentifier(webView)]
        let tile = spawnTile(url: url, parentNoteID: nil, parentTileID: parentID, byAgent: false)
        return webViews[tile.id]
    }
}

private final class CanvasBrowserDriverBridge: @unchecked Sendable, CanvasBrowserDriver {
    private weak var runtime: CanvasBrowserRuntime?
    init(runtime: CanvasBrowserRuntime) { self.runtime = runtime }

    private func requireRuntime() async throws -> CanvasBrowserRuntime {
        guard let runtime else { throw CancellationError() }
        return runtime
    }

    func openPage(url: URL, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverOpenPage(url: url, reason: reason)
    }

    func readPage(tileID: UUID?) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverReadPage(tileID: tileID)
    }

    func click(tileID: UUID?, ref: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverClick(tileID: tileID, ref: ref, reason: reason)
    }

    func typeText(tileID: UUID?, ref: String, text: String, submit: Bool, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverTypeText(tileID: tileID, ref: ref, text: text, submit: submit, reason: reason)
    }

    func pressKey(tileID: UUID?, key: String, reason: String) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverPressKey(tileID: tileID, key: key, reason: reason)
    }

    func scrollPage(tileID: UUID?, direction: String, amount: Int) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverScrollPage(tileID: tileID, direction: direction, amount: amount)
    }

    func switchPage(tileID: UUID) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverSwitchPage(tileID: tileID)
    }

    func closePage(tileID: UUID) async throws {
        let rt = try await requireRuntime()
        try await MainActor.run { rt }.driverClosePage(tileID: tileID)
    }

    func listPages() async -> [(id: UUID, title: String, url: String)] {
        guard let runtime else { return [] }
        return await MainActor.run { runtime.driverListPages() }
    }

    func recordNarration(_ text: String) async {
        guard let runtime else { return }
        await MainActor.run { runtime.workspace.appendNarration(text) }
    }

    func setHeadline(_ text: String) async {
        guard let runtime else { return }
        await MainActor.run {
            let started = runtime.workspace.runState.startedAt ?? Date()
            runtime.workspace.runState = .running(headline: text, startedAt: started)
        }
    }

    func beginStep(icon: String, title: String, detail: String?, tileID: UUID?) async -> UUID {
        guard let runtime else { return UUID() }
        return await MainActor.run {
            runtime.workspace.beginStep(icon: icon, title: title, detail: detail, tileID: tileID)
        }
    }

    func finishStep(_ id: UUID, title: String?, detail: String?, failed: Bool) async {
        guard let runtime else { return }
        await MainActor.run {
            runtime.workspace.finishStep(id, title: title, detail: detail, failed: failed)
        }
    }

    func waitForLogin(tileID: UUID, host: String) async throws -> CanvasBrowserPageSnapshot {
        let rt = try await requireRuntime()
        return try await MainActor.run { rt }.driverWaitForLogin(tileID: tileID, host: host)
    }
}

private struct CanvasBrowserWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        attach(to: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) {
        if webView.superview !== host { attach(to: host) }
    }

    private func attach(to host: NSView) {
        webView.removeFromSuperview()
        webView.frame = host.bounds
        webView.autoresizingMask = [.width, .height]
        host.addSubview(webView)
    }
}

enum CanvasBrowserBridgeJS {
    static let script = #"""
    (() => {
      if (window.__darvisBrowser) return;

      let cursorEl = null;
      let labelEl = null;
      let ringEl = null;
      let highlightEl = null;
      let hideTimer = null;

      function ensureCursor() {
        if (cursorEl && document.documentElement.contains(cursorEl)) return;
        const style = document.createElement('style');
        style.textContent = `
          @keyframes __darvisRipple {
            0% { transform: translate(-50%, -50%) scale(0.3); opacity: 0.9; }
            100% { transform: translate(-50%, -50%) scale(2.6); opacity: 0; }
          }
        `;
        document.documentElement.appendChild(style);

        cursorEl = document.createElement('div');
        cursorEl.setAttribute('data-darvis-internal', '1');
        cursorEl.style.cssText = [
          'position:fixed', 'left:0', 'top:0', 'pointer-events:none', 'z-index:2147483647',
          'transition:transform 320ms cubic-bezier(0.22,1,0.36,1), opacity 220ms ease',
          'transform:translate(40px,40px)', 'opacity:0'
        ].join(';');
        cursorEl.innerHTML = `
          <svg width="24" height="24" viewBox="0 0 24 24" fill="none" style="filter:drop-shadow(0 2px 6px rgba(0,0,0,0.55))">
            <path d="M4 3L20 10.5L12.6 13.1L10 20.5L4 3Z" fill="#5CC8FF" stroke="#FFFFFF" stroke-width="1.6" stroke-linejoin="round"/>
          </svg>
        `;
        labelEl = document.createElement('div');
        labelEl.style.cssText = [
          'position:absolute', 'left:20px', 'top:16px', 'padding:3px 8px', 'border-radius:999px',
          'background:rgba(13,18,28,0.92)', 'color:#E8F6FF', 'border:1px solid rgba(92,200,255,0.55)',
          'font:600 11px -apple-system,BlinkMacSystemFont,sans-serif', 'white-space:nowrap',
          'box-shadow:0 4px 12px rgba(0,0,0,0.35)', 'display:none'
        ].join(';');
        cursorEl.appendChild(labelEl);
        document.documentElement.appendChild(cursorEl);

        highlightEl = document.createElement('div');
        highlightEl.setAttribute('data-darvis-internal', '1');
        highlightEl.style.cssText = [
          'position:fixed', 'pointer-events:none', 'z-index:2147483646',
          'border:2px solid #5CC8FF', 'background:rgba(92,200,255,0.14)', 'border-radius:8px',
          'transition:opacity 300ms ease', 'opacity:0'
        ].join(';');
        document.documentElement.appendChild(highlightEl);
      }

      function moveCursorTo(el, label, ripple) {
        ensureCursor();
        const r = el.getBoundingClientRect();
        const cx = Math.max(8, Math.min(window.innerWidth - 8, r.left + r.width / 2));
        const cy = Math.max(8, Math.min(window.innerHeight - 8, r.top + r.height / 2));
        cursorEl.style.opacity = '1';
        cursorEl.style.transform = `translate(${cx}px, ${cy}px)`;
        if (label) {
          labelEl.textContent = label;
          labelEl.style.display = 'block';
        } else {
          labelEl.style.display = 'none';
        }
        highlightEl.style.left = Math.max(0, r.left - 3) + 'px';
        highlightEl.style.top = Math.max(0, r.top - 3) + 'px';
        highlightEl.style.width = (r.width + 6) + 'px';
        highlightEl.style.height = (r.height + 6) + 'px';
        highlightEl.style.opacity = '1';

        if (ripple) {
          const rp = document.createElement('div');
          rp.setAttribute('data-darvis-internal', '1');
          rp.style.cssText = [
            'position:fixed', `left:${cx}px`, `top:${cy}px`, 'width:22px', 'height:22px',
            'border-radius:50%', 'border:2px solid #5CC8FF', 'background:rgba(92,200,255,0.22)',
            'pointer-events:none', 'z-index:2147483646', 'animation:__darvisRipple 520ms ease-out forwards'
          ].join(';');
          document.documentElement.appendChild(rp);
          setTimeout(() => rp.remove(), 560);
        }

        clearTimeout(hideTimer);
        hideTimer = setTimeout(() => {
          if (highlightEl) highlightEl.style.opacity = '0';
        }, 1200);
        return { nx: cx / Math.max(window.innerWidth, 1), ny: cy / Math.max(window.innerHeight, 1) };
      }

      function isVisible(el) {
        if (!el || el.closest('[data-darvis-internal="1"]')) return false;
        const style = window.getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) return false;
        const r = el.getBoundingClientRect();
        if (r.width < 4 || r.height < 4) return false;
        if (r.bottom < -120 || r.top > window.innerHeight + 160) return false;
        if (r.right < -40 || r.left > window.innerWidth + 40) return false;
        return true;
      }

      function isSensitiveInput(el) {
        if (!el || el.tagName !== 'INPUT') return false;
        const t = (el.type || '').toLowerCase();
        if (t === 'password') return true;
        const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
        if (ac.includes('password') || ac === 'one-time-code') return true;
        return false;
      }

      function elementLabel(el) {
        const aria = (el.getAttribute('aria-label') || '').trim();
        if (aria) return aria;
        const title = (el.getAttribute('title') || '').trim();
        if (title) return title;
        const alt = el.querySelector('img[alt]')?.getAttribute('alt')?.trim();
        const txt = (el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim();
        if (txt) return txt.slice(0, 100);
        if (alt) return alt.slice(0, 100);
        const placeholder = (el.getAttribute('placeholder') || '').trim();
        if (placeholder) return placeholder;
        return (el.getAttribute('name') || el.getAttribute('data-testid') || '').trim();
      }

      function snapshot() {
        const selector = [
          'a[href]', 'button', 'input:not([type="hidden"])', 'textarea', 'select',
          '[role="button"]', '[role="link"]', '[role="textbox"]', '[role="menuitem"]',
          '[role="tab"]', '[contenteditable="true"]'
        ].join(',');
        const nodes = Array.from(document.querySelectorAll(selector));
        const elements = [];
        let hasSensitive = false;
        let linkCount = 0;
        let actionCount = 0;
        let refIndex = 1;

        for (const el of nodes) {
          if (!isVisible(el)) continue;
          const sensitive = isSensitiveInput(el);
          if (sensitive) hasSensitive = true;
          const tag = el.tagName.toLowerCase();
          const role = (el.getAttribute('role') || '').toLowerCase();
          const editable = tag === 'input' || tag === 'textarea' || tag === 'select' || el.isContentEditable || role === 'textbox';
          if (tag === 'a' || role === 'link') linkCount++; else actionCount++;
          if (elements.length >= 90) continue;
          const label = elementLabel(el);
          if (!label && !editable) continue;
          const ref = 'e' + (refIndex++);
          el.setAttribute('data-darvis-ref', ref);
          const r = el.getBoundingClientRect();
          elements.push({
            ref,
            tag,
            role,
            label: label.slice(0, 110),
            placeholder: (el.getAttribute('placeholder') || '').slice(0, 80) || null,
            value: editable && !sensitive ? String(el.value ?? el.innerText ?? '').slice(0, 80) : null,
            href: tag === 'a' ? (el.href || '').slice(0, 140) : null,
            x: Math.round(r.left),
            y: Math.round(r.top),
            w: Math.round(r.width),
            h: Math.round(r.height),
            disabled: Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true'),
            editable,
            sensitive
          });
        }

        const bodyText = (document.body?.innerText || '').replace(/\n{3,}/g, '\n\n').trim().slice(0, 5000);
        const scrollY = window.scrollY || document.documentElement.scrollTop || 0;
        const atEnd = (scrollY + window.innerHeight) >= (document.documentElement.scrollHeight - 24);
        return {
          ok: true,
          url: window.location.href,
          title: document.title || '',
          text: bodyText,
          elements,
          linkCount,
          actionCount,
          hasSensitive,
          atEnd,
          scrollY,
          vw: window.innerWidth,
          vh: window.innerHeight
        };
      }

      function findRef(ref) {
        if (!ref) return null;
        return document.querySelector(`[data-darvis-ref="${CSS.escape(ref)}"]`);
      }

      function click(arg) {
        const el = findRef(arg?.ref);
        if (!el) return { ok: false };
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
        const pos = moveCursorTo(el, arg?.label || '', true);
        setTimeout(() => {
          try {
            el.focus({ preventScroll: true });
            const r = el.getBoundingClientRect();
            const opts = { bubbles: true, cancelable: true, view: window, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
            el.dispatchEvent(new PointerEvent('pointerdown', opts));
            el.dispatchEvent(new MouseEvent('mousedown', opts));
            el.dispatchEvent(new PointerEvent('pointerup', opts));
            el.dispatchEvent(new MouseEvent('mouseup', opts));
            el.click();
          } catch (_) {}
        }, 260);
        return { ok: true, nx: pos.nx, ny: pos.ny };
      }

      function setNativeValue(el, value) {
        const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        const desc = Object.getOwnPropertyDescriptor(proto, 'value');
        if (desc && desc.set) desc.set.call(el, value);
        else el.value = value;
      }

      function type(arg) {
        const el = findRef(arg?.ref);
        if (!el || isSensitiveInput(el)) return { ok: false };
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
        const pos = moveCursorTo(el, arg?.label || '', true);
        const text = String(arg?.text ?? '');
        const submit = Boolean(arg?.submit);
        setTimeout(() => {
          try {
            el.focus({ preventScroll: true });
            if (el.isContentEditable) {
              const sel = window.getSelection();
              const range = document.createRange();
              range.selectNodeContents(el);
              sel.removeAllRanges();
              sel.addRange(range);
              document.execCommand('insertText', false, text);
              el.dispatchEvent(new InputEvent('input', { bubbles: true, data: text, inputType: 'insertText' }));
            } else {
              setNativeValue(el, text);
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
            }
            if (submit) {
              const ev = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
              el.dispatchEvent(new KeyboardEvent('keydown', ev));
              el.dispatchEvent(new KeyboardEvent('keypress', ev));
              el.dispatchEvent(new KeyboardEvent('keyup', ev));
              if (el.form) el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
            }
          } catch (_) {}
        }, 240);
        return { ok: true, nx: pos.nx, ny: pos.ny };
      }

      function press(arg) {
        const key = String(arg?.key || 'Enter');
        const target = document.activeElement || document.body;
        const ev = { key, code: key, bubbles: true, cancelable: true };
        target.dispatchEvent(new KeyboardEvent('keydown', ev));
        target.dispatchEvent(new KeyboardEvent('keypress', ev));
        target.dispatchEvent(new KeyboardEvent('keyup', ev));
        return { ok: true };
      }

      function scroll(arg) {
        const dir = String(arg?.direction || 'down');
        const amount = Number(arg?.amount || 560);
        if (dir === 'top') window.scrollTo({ top: 0, behavior: 'smooth' });
        else if (dir === 'bottom') window.scrollTo({ top: document.documentElement.scrollHeight, behavior: 'smooth' });
        else if (dir === 'up') window.scrollBy({ top: -amount, behavior: 'smooth' });
        else window.scrollBy({ top: amount, behavior: 'smooth' });
        return { ok: true };
      }

      window.__darvisBrowser = { snapshot, click, type, press, scroll };
    })();
    """#
}
