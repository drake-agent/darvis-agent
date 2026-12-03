import AppKit
import CryptoKit
import WebKit

@MainActor public final class HaloBoardHost: NSObject, WKNavigationDelegate, WKUIDelegate {
    public static let maxHeight: CGFloat = 64

    public enum Message {
        case ready
        case height(Double)
        case state(patch: Any)
        case error(String)
    }

    public let webView: WKWebView
    public let scriptHashes: [String]
    public let bundle: HaloBundle
    public private(set) var state: String
    public private(set) var height: CGFloat = 0
    public private(set) var cancelledNavigations = 0
    public private(set) var refusedWindows = 0
    public private(set) var ignoredMessages = 0
    public private(set) var errors: [String] = []
    public private(set) var stopped = false
    public var onError: ((String) -> Void)?
    private let onState: @MainActor (Any) async -> Bool
    private var navigations = 0

    public init(bundle: HaloBundle, state: String, width: CGFloat = 640,
                onState: @escaping @MainActor (Any) async -> Bool) {
        self.bundle = bundle; self.state = state; self.onState = onState
        let page = Self.page(bundle, state: state)
        scriptHashes = page.hashes
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.preferences.isTextInteractionEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        config.upgradeKnownHostsToHTTPS = true
        let egressOff = Self.turnOffPeerConnections(config.preferences) && Self.turnOffEgress(config).isEmpty
        let relay = HaloBoardRelay()
        config.userContentController.add(relay, contentWorld: .page, name: "eve")
        webView = HaloBoardWebView(frame: NSRect(x: 0, y: 0, width: width, height: Self.maxHeight), configuration: config)
        super.init()
        relay.host = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.allowsMagnification = false
        webView.setValue(false, forKey: "drawsBackground")
        Task { @MainActor [weak self] in
            guard egressOff, let list = await Self.blockList() else { self?.fail("바깥 통신 차단을 켜지 못해 열지 않음"); return }
            guard let self, !self.stopped else { return }
            self.webView.configuration.userContentController.add(list)
            self.webView.loadHTMLString(page.html, baseURL: nil)
        }
    }

    final class HaloBoardWebView: WKWebView {
        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
            menu.removeAllItems()
        }

        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                     returnType: NSPasteboard.PasteboardType?) -> Any? {
            nil
        }

        override func quickLook(with event: NSEvent) {}
    }

    static func turnOffPeerConnections(_ preferences: WKPreferences) -> Bool {
        guard preferences.responds(to: NSSelectorFromString("_setPeerConnectionEnabled:")) else { return false }
        preferences.setValue(false, forKey: "peerConnectionEnabled")
        return preferences.value(forKey: "peerConnectionEnabled") as? Bool == false
    }

    public static let offFeatures = [
        "PeerConnectionEnabled", "EnumeratingAllNetworkInterfacesEnabled", "EnumeratingVisibleNetworkInterfacesEnabled",
        "LinkDNSPrefetchEnabled", "LinkPreconnect", "LinkPreconnectEarlyHintsEnabled", "LinkPrefetchEnabled", "LinkPreloadEnabled",
        "SpeculationRulesPrefetchEnabled", "BeaconAPIEnabled", "WebSocketEnabled", "WebTransportEnabled",
        "ServiceWorkersEnabled", "SharedWorkerEnabled", "BackgroundFetchAPIEnabled", "PushAPIEnabled", "DeclarativeWebPush",
        "NotificationsEnabled", "BuiltInNotificationsEnabled", "NotificationEventEnabled",
        "PrivateClickMeasurementEnabled", "PrivateTokenUsageByThirdPartyEnabled", "SKAttributionEnabled",
        "MediaSourceEnabled", "ManagedMediaSourceEnabled", "RemotePlaybackEnabled", "MediaSessionCoordinatorEnabled",
        "GeolocationAPIEnabled", "WebShareEnabled", "WebShareFileAPIEnabled", "ApplePayEnabled",
        "WebAuthenticationEnabled", "WebAuthenticationASEnabled", "DigitalCredentialsEnabled", "LoginStatusAPIEnabled",
        "ContactPickerAPIEnabled", "SpeechRecognitionEnabled", "ModelElementEnabled", "DeprecationReportingEnabled",
        "SafeBrowsingEnabled"
    ]

    public static let coveredWhenMissing = ["LinkDNSPrefetchEnabled": "dnsPrefetchingEnabled"]

    public static func turnOffEgress(_ config: WKWebViewConfiguration, features offFeatures: [String] = offFeatures) -> [String] {
        var failed: [String] = []
        let preferences = config.preferences
        let all = WKPreferences.responds(to: NSSelectorFromString("_features"))
            ? (WKPreferences.perform(NSSelectorFromString("_features"))?.takeUnretainedValue() as? [NSObject] ?? []) : []
        let setter = NSSelectorFromString("_setEnabled:forFeature:"), getter = NSSelectorFromString("_isEnabledForFeature:")
        if preferences.responds(to: setter), preferences.responds(to: getter) {
            typealias Set = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
            typealias Get = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
            let set = unsafeBitCast(preferences.method(for: setter), to: Set.self)
            let get = unsafeBitCast(preferences.method(for: getter), to: Get.self)
            let byKey = Dictionary(all.compactMap { feature in (feature.value(forKey: "key") as? String).map { ($0, feature) } },
                                   uniquingKeysWith: { first, _ in first })
            for key in offFeatures {
                guard let feature = byKey[key] else {
                    if coveredWhenMissing[key] == nil { failed.append(key) }
                    continue
                }
                set(preferences, setter, false, feature)
                if get(preferences, getter, feature) { failed.append(key) }
            }
        } else {
            failed += offFeatures
        }
        if !setBool(config, "_setLoadsFromNetwork:", "_loadsFromNetwork", false) { failed.append("loadsFromNetwork") }
        if config.responds(to: NSSelectorFromString("_setAllowedNetworkHosts:")) {
            config.perform(NSSelectorFromString("_setAllowedNetworkHosts:"), with: NSSet())
            let hosts = config.perform(NSSelectorFromString("_allowedNetworkHosts"))?.takeUnretainedValue() as? NSSet
            if hosts?.count != 0 { failed.append("allowedNetworkHosts") }
        } else {
            failed.append("allowedNetworkHosts")
        }
        if !setBool(preferences, "_setDNSPrefetchingEnabled:", "_dnsPrefetchingEnabled", false) { failed.append("dnsPrefetchingEnabled") }
        preferences.isFraudulentWebsiteWarningEnabled = false
        if preferences.isFraudulentWebsiteWarningEnabled { failed.append("fraudulentWebsiteWarningEnabled") }
        return failed
    }

    private static func setBool(_ object: NSObject, _ setterName: String, _ getterName: String, _ value: Bool) -> Bool {
        let setter = NSSelectorFromString(setterName), getter = NSSelectorFromString(getterName)
        guard object.responds(to: setter), object.responds(to: getter) else { return false }
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        typealias Get = @convention(c) (AnyObject, Selector) -> Bool
        unsafeBitCast(object.method(for: setter), to: Set.self)(object, setter, value)
        return unsafeBitCast(object.method(for: getter), to: Get.self)(object, getter) == value
    }

    private static var compiled: WKContentRuleList?
    static let blockRules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},"#
        + #"{"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},"#
        + #"{"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}}]"#

    static func blockList() async -> WKContentRuleList? {
        if let compiled { return compiled }
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "darvis-halo-board-block-all",
                                                                                         encodedContentRuleList: blockRules)
        compiled = list
        return list
    }

    public static func csp(hashes: [String]) -> String {
        "default-src 'none'; script-src \(hashes.map { "'\($0)'" }.joined(separator: " ")); style-src 'unsafe-inline'; img-src data:; media-src data:; font-src 'none'; "
            + "connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; manifest-src 'none'; object-src 'none'; "
            + "base-uri 'none'; form-action 'none'"
    }

    public static func page(_ bundle: HaloBundle, state: String) -> (html: String, hashes: [String]) {
        let css = bundle.css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        let js = bundle.javascript.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        let initial = HaloState.object(state).isEmpty ? "{}" : state.replacingOccurrences(of: "</", with: "<\\/")
        let sdk = sdk(initial)
        let hashes = [sdk, js].map { "sha256-" + Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString() }
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(csp(hashes: hashes))">
        <style>html,body{margin:0;background:transparent;color:#f5f5f7;overflow:hidden}</style>
        <script>\(sdk)</script>
        <style>\(css)</style></head><body>\(bundle.html)
        <script>\(js)</script></body></html>
        """
        return (html, hashes)
    }

    private static func sdk(_ initial: String) -> String {
        """
        (() => {
          let snapshot = {state: \(initial), data: {}, saved: true};
          const listeners = new Set();
          const post = body => { try { window.webkit.messageHandlers.eve.postMessage(body); } catch (e) {} };
          const clone = value => JSON.parse(JSON.stringify(value));
          const tell = fn => { try { fn(clone(snapshot)); } catch (e) { post({type: 'error', message: String(e && e.message || e)}); } };
          const api = {
            get state() { return clone(snapshot.state); }, get data() { return clone(snapshot.data); }, get saved() { return snapshot.saved; },
            setState(patch) { post({type: 'state', patch}); },
            subscribe(fn) { listeners.add(fn); tell(fn); return () => listeners.delete(fn); }
          };
          Object.defineProperty(window, 'eve', {value: Object.freeze(api), writable: false, configurable: false});
          Object.defineProperty(window, '__eveSnapshot', {value: next => { snapshot = next; for (const fn of listeners) tell(fn); },
                                                          writable: false, configurable: false});
          addEventListener('error', event => post({type: 'error', message: String(event.message || 'error')}));
          addEventListener('unhandledrejection', () => post({type: 'error', message: 'unhandled rejection'}));
          addEventListener('DOMContentLoaded', () => {
            new ResizeObserver(() => post({type: 'height', height: document.body.scrollHeight})).observe(document.body);
            post({type: 'ready'});
          });
        })();
        """
    }

    public static func message(_ body: Any, mainFrame: Bool) -> Message? {
        guard mainFrame, let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
        switch type {
        case "ready": return .ready
        case "height":
            guard let value = (body["height"] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
            return .height(value)
        case "state":
            guard let patch = body["patch"] else { return nil }
            return .state(patch: patch)
        case "error": return .error(String(String(describing: body["message"] ?? "error").prefix(200)))
        default: return nil
        }
    }

    func receive(_ body: Any, mainFrame: Bool) {
        guard !stopped, let message = Self.message(body, mainFrame: mainFrame) else { ignoredMessages += 1; return }
        switch message {
        case .ready:
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !self.stopped, self.height <= 0 else { return }
                self.fail("아무것도 그리지 않음")
            }
        case .height(let value):
            height = min(Self.maxHeight, max(0, CGFloat(value)))
        case .state(let patch):
            nonisolated(unsafe) let patch = patch
            Task { @MainActor [weak self] in
                guard let self else { return }
                let saved = await self.onState(patch)
                if saved, let merged = HaloState.merged(self.state, patch: patch) { self.state = merged }
                self.push(saved: saved)
            }
        case .error(let text):
            errors.append(text)
            fail(text)
        }
    }

    public func update(state: String) {
        guard state != self.state else { return }
        self.state = state
        push(saved: true)
    }

    private func push(saved: Bool) {
        guard !stopped else { return }
        let state = HaloState.object(self.state)
        guard let data = try? JSONSerialization.data(withJSONObject: ["state": state, "data": [String: Any](), "saved": saved]) else { return }
        webView.evaluateJavaScript("window.__eveSnapshot(\(String(decoding: data, as: UTF8.self)))", completionHandler: nil)
    }

    private func fail(_ text: String) {
        guard !stopped else { return }
        stop()
        onError?(text)
    }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.evaluateJavaScript("document.documentElement.replaceChildren()", completionHandler: nil)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        navigations += 1
        if navigations == 1, action.targetFrame?.isMainFrame == true, !action.shouldPerformDownload, !stopped {
            decisionHandler(.allow)
        } else {
            cancelledNavigations += 1
            decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && response.canShowMIMEType && navigations == 1 ? .allow : .cancel)
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        refusedWindows += 1
        return nil
    }

    public func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                        type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                        completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        completionHandler(nil)
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                        completionHandler: @escaping @MainActor () -> Void) {
        completionHandler()
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                        completionHandler: @escaping @MainActor (Bool) -> Void) {
        completionHandler(false)
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        completionHandler(nil)
    }
}

private final class HaloBoardRelay: NSObject, WKScriptMessageHandler {
    @MainActor weak var host: HaloBoardHost?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body, main = message.frameInfo.isMainFrame
        nonisolated(unsafe) let sendable = body
        MainActor.assumeIsolated { host?.receive(sendable, mainFrame: main) }
    }
}
