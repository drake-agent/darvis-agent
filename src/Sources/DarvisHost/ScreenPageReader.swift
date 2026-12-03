import AppKit
import WebKit
import Vision
import DarvisCore

@MainActor public final class ScreenPageReader: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private var web: WKWebView!
    private var window: NSWindow!
    private var closed = false
    private var navigationError: Error?
    private var loaded = false
    private var expectedHost: String?
    private var fixture = false
    private var deadline = Deadline(after: .zero)
    private var allowedNavigations = 0

    public static func read(_ url: URL, step: Int, directory: URL?) async throws -> ScreenEvidence {
        try await PublicSourceNetwork.validate(url)
        let reader = ScreenPageReader()
        try await reader.prepare(url: url)
        defer { reader.finish() }
        reader.web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25))
        return try await reader.collect(url: url, step: step, directory: directory)
    }

    public static func checkHTML(_ html: String, directory: URL) async throws -> ScreenEvidence {
        let reader = ScreenPageReader(); reader.fixture = true
        let url = URL(string: "https://fixture.example/")!
        try await reader.prepare(url: url)
        defer { reader.finish() }
        reader.web.loadHTMLString(html, baseURL: url)
        return try await reader.collect(url: url, step: 1, directory: directory)
    }

    private func prepare(url: URL) async throws {
        expectedHost = url.host; deadline = Deadline(seconds: 150)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let escaped = NSRegularExpression.escapedPattern(for: url.host ?? "")
        let rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "^https://" + escaped + "/", "resource-type": ["document", "image", "style-sheet", "font"]], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^https://" + escaped + ":443/", "resource-type": ["document", "image", "style-sheet", "font"]], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^data:image/", "resource-type": ["image"]], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": ".*", "resource-type": ["script", "raw", "media", "popup"]], "action": ["type": "block"]]
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
        let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "darvis-screen-" + (url.host ?? "page"), encodedContentRuleList: json)
        if let list { config.userContentController.add(list) }
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1040, height: 720), configuration: config)
        web.navigationDelegate = self
        window = NSWindow(contentRect: web.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.delegate = self
        window.title = "Darvis 화면 읽기 · 닫으면 중단"
        window.contentView = web; window.center(); window.orderFront(nil)
    }

    private func check() throws {
        try Task.checkCancellation()
        if closed { throw CancellationError() }
        if let navigationError { throw navigationError }
        guard !deadline.expired else { throw DarvisError.unsupported("화면 읽기 시간 지남 · 완료 처리 안 함") }
    }

    private func finish() { web?.stopLoading(); window?.delegate = nil; window?.close() }
    public func windowWillClose(_ notification: Notification) { closed = true; web?.stopLoading() }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { navigationError = error }
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { navigationError = error }
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { navigationError = DarvisError.transport("읽기 화면 실패") }
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              (fixture && url.scheme == "about") || (url.scheme == "https" && url.host == expectedHost && navigationAction.request.httpMethod == "GET"),
              navigationAction.targetFrame?.isMainFrame == true else {
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame == true { navigationError = DarvisError.unsupported("다른 주소로 이동 · 읽기 실패") }
            return
        }
        guard navigationAction.navigationType == .other, allowedNavigations == 0 else {
            navigationError = DarvisError.unsupported("읽기 창 링크·폼 이동 취소됨")
            decisionHandler(.cancel); return
        }
        allowedNavigations += 1
        decisionHandler(.allow)
    }
    public func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let response = navigationResponse.response as? HTTPURLResponse,
           !(200...299).contains(response.statusCode) {
            navigationError = DarvisError.transport("페이지 읽기 실패 · HTTP \(response.statusCode)")
            decisionHandler(.cancel); return
        }
        guard ["text/html", "application/xhtml+xml", "text/plain"].contains(navigationResponse.response.mimeType ?? "") else {
            navigationError = DarvisError.unsupported("웹 문서만 읽기 가능 · PDF·다운로드 실행 안 함")
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    private struct Box: Decodable, Equatable {
        var key: String; var text: String?; var x: Double; var y: Double; var width: Double; var height: Double
    }
    private struct Viewport: Decodable {
        var url: String; var title: String; var y: Double; var height: Double; var width: Double; var total: Double
        var regions: [Box]; var images: [Box]; var occluded: [Box]; var issues: [String]
    }
    private func inspect() async throws -> Viewport {
        try check()
        guard let value = try await evaluate(ScreenPageScript.inspect) as? String,
              value.utf8.count <= 256_000 else { throw DarvisError.invalidRequest }
        return try JSONDecoder().decode(Viewport.self, from: Data(value.utf8))
    }

    private func evaluate(_ script: String) async throws -> Any {
        try await withCheckedThrowingContinuation { continuation in
            web.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in continuation.resume(with: result) }
        }
    }

    private func collect(url: URL, step: Int, directory: URL?) async throws -> ScreenEvidence {
        let loadEnd = Deadline(seconds: 30)
        while !loaded { try check(); guard !loadEnd.expired else { throw DarvisError.transport("페이지 열기 시간 지남") }; try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(350))
        var evidence = ScreenEvidence(url: url.absoluteString, title: "", regions: [], viewports: 0, complete: false)
        var seen = [String: String](), oldY = -1.0, total = -1.0, bytes = 0, imageBytes = 0
        var encounteredImages = Set<String>(), recognizedImages = Set<String>()
        for page in 1...64 {
            try check()
            let view = try await inspect()
            guard fixture || view.url == url.absoluteString || view.url == url.absoluteString + "/" else { throw DarvisError.unsupported("페이지 주소 바뀜 · 읽기 실패") }
            evidence.title = view.title; evidence.viewports = page
            if total >= 0 && abs(total - view.total) > 4 { evidence.issue = "읽는 동안 페이지 길이가 바뀌어 누락 여부를 확인하지 못했어요."; break }
            total = view.total
            if page > 1 && view.y <= oldY + 1 { evidence.issue = "스크롤이 움직이지 않아 다음 화면을 읽지 못했어요."; break }
            oldY = view.y
            window.title = "Darvis 화면 읽기 · \(page)번째 화면 · 닫으면 중단"
            let snapshot = WKSnapshotConfiguration(); snapshot.rect = web.bounds; snapshot.snapshotWidth = NSNumber(value: view.width * 2)
            let image = try await web.takeSnapshot(configuration: snapshot)
            try check()
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { throw DarvisError.transport("화면 이미지 확인 실패") }
            let afterCapture = try await inspect()
            guard afterCapture.y == view.y, afterCapture.total == view.total, afterCapture.regions == view.regions, afterCapture.images == view.images else {
                evidence.issue = "화면을 저장하는 동안 내용이나 위치가 바뀌어 근거를 확정하지 않았어요."; break
            }
            if let directory {
                imageBytes += png.count
                guard imageBytes <= 80_000_000 else { evidence.issue = "화면 이미지 보존 한도를 넘어 중단했어요."; break }
                let artifact = try Self.saveFrame(png, directory: directory, step: step, page: page)
                evidence.frames.append(artifact); evidence.scrollOffsets.append(view.y)
            }
            if !view.issues.isEmpty { evidence.issue = view.issues.joined(separator: "; "); break }
            let unreadOcclusion = view.occluded.contains { box in
                !evidence.regions.contains { prior in
                    prior.method == "화면 텍스트" && abs(prior.y-box.y) < 3 && prior.x <= box.x+1 && prior.x+prior.width >= box.x+box.width-1 && prior.text.contains(box.text ?? "")
                }
            }
            if unreadOcclusion { evidence.issue = "아직 읽지 않은 본문이 화면 요소에 가려져 있어요."; break }
            var candidates = view.regions.map { ($0.key, $0.text ?? "", "화면 텍스트", $0, 1.0) }
            for box in view.images {
                encounteredImages.insert(box.key)
                let scale = Double(cg.width) / view.width
                let rect = CGRect(x: box.x * scale, y: (box.y-view.y) * scale, width: box.width * scale, height: box.height * scale).integral
                guard let crop = cg.cropping(to: rect) else { evidence.issue = "이미지 영역을 잘라 읽지 못했어요."; break }
                let lines = try await Self.recognize(crop)
                if !lines.isEmpty { recognizedImages.insert(box.key) }
                for line in lines {
                    let bounds = line.1
                    let b = Box(key: box.key, x: box.x + bounds.minX * box.width, y: box.y + (1-bounds.maxY) * box.height,
                                width: bounds.width * box.width, height: bounds.height * box.height)
                    candidates.append((box.key + ":" + String(Int(b.y.rounded())) + ":" + line.0, line.0, "OCR", b, line.2))
                    if line.2 < 0.65 { evidence.issue = "이미지 글자 인식이 불확실해요. 원본 화면을 확인해 주세요." }
                }
            }
            for (key, text, method, box, confidence) in candidates {
                guard !text.isEmpty else { continue }
                if method == "OCR", evidence.regions.contains(where: { $0.method == "OCR" && $0.text == text && abs($0.x-box.x) < 4 && abs($0.y-box.y) < 4 }) { continue }
                if let prior = seen[key] {
                    if prior != text { evidence.issue = "같은 영역의 글이 읽는 동안 바뀌었어요." }
                    continue
                }
                seen[key] = text; bytes += text.utf8.count
                if bytes > 60_000 || evidence.regions.count >= 1200 { evidence.issue = "한 번에 읽을 수 있는 범위를 넘었어요. 범위를 나눠 다시 요청해 주세요."; break }
                evidence.regions.append(.init(id: "S\(step)R\(evidence.regions.count+1)", text: text, method: method, viewport: page,
                                             x: box.x, y: box.y, width: box.width, height: box.height, confidence: confidence))
            }
            if evidence.issue != nil { break }
            if view.y + view.height >= view.total - 2 {
                let again = try await inspect()
                guard abs(again.total-view.total) < 4 else { evidence.issue = "페이지 끝에서 내용이 추가되어 읽기를 완료하지 않았어요."; break }
                guard encounteredImages.isSubset(of: recognizedImages) else { evidence.issue = "이미지 영역의 내용을 글자로 확인하지 못했어요. 원본 화면을 확인해 주세요."; break }
                evidence.complete = !evidence.regions.isEmpty
                if !evidence.complete { evidence.issue = "화면에서 읽을 글을 찾지 못했어요." }
                break
            }
            _ = try await evaluate("window.scrollBy(0, Math.floor(innerHeight * 0.65)); true")
            try await Task.sleep(for: .milliseconds(120))
        }
        if !evidence.complete && evidence.issue == nil { evidence.issue = "64개 화면을 읽었지만 페이지 끝을 확인하지 못했어요." }
        guard !SecretText.containsCredentials(evidence.modelText) else { throw DarvisError.unsupported("인증정보로 보이는 글 · 모델에 안 보냄") }
        return evidence
    }

    public static func recognize(_ image: CGImage, languageCorrection: Bool = true, languages: [String] = ["ko-KR", "en-US"]) async throws -> [(String, CGRect, Double)] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.recognitionLanguages = languages
            request.usesLanguageCorrection = languageCorrection
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map { ($0.string, observation.boundingBox, Double($0.confidence)) }
            }
        }.value
    }

    private static func saveFrame(_ data: Data, directory: URL, step: Int, page: Int) throws -> WorkArtifact {
        guard directory.path == directory.resolvingSymlinksInPath().path, data.count < 12_000_000 else { throw DarvisError.invalidRequest }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard directory.path == directory.resolvingSymlinksInPath().path else { throw DarvisError.invalidRequest }
        let path = directory.appendingPathComponent("screen-\(step)-\(page)-\(UUID().uuidString).png")
        try data.write(to: path, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        return .init(path: path.path, sha256: data.sha256Hex)
    }
}
