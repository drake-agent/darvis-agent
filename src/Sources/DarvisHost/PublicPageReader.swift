import Foundation
import CoreFoundation
import DarvisCore

public enum PublicPageReader {
    public static let maximumBytes = 1_000_000
    public static let maximumCharacters = 12_000

    public static func read(_ url: URL, publicNetworkOnly: Bool = false, network: PublicNetwork = .live) async throws -> WebPageContent {
        _ = try WebReadCommand.validatedURL(url.absoluteString)
        try Task.checkCancellation()
        if publicNetworkOnly { return try await readPinned(url, network: network) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("text/html, text/plain;q=0.9", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: PageRequestPolicy())
        guard let response = response as? HTTPURLResponse, let finalURL = response.url else {
            throw DarvisError.transport("페이지 응답을 확인하지 못했어요.") // copy:prompt
        }
        _ = try WebReadCommand.validatedURL(finalURL.absoluteString)
        guard (200...299).contains(response.statusCode) else { throw statusError(response.statusCode) }
        guard readableTypes.contains(response.mimeType?.lowercased() ?? "") else { throw notText }
        guard response.expectedContentLength <= maximumBytes else { throw tooLarge }
        var data = Data()
        for try await byte in bytes {
            if data.count >= maximumBytes { throw tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try extract(data, url: finalURL, mimeType: response.mimeType ?? "", encodingName: response.textEncodingName)
    }

    private static func readPinned(_ start: URL, network: PublicNetwork) async throws -> WebPageContent {
        var url = start
        var redirects = 0
        while true {
            let addresses = try await network.publicAddresses(url)
            try Task.checkCancellation()
            let response = try await network.fetch(PinnedPageRequest(url: url, addresses: addresses))
            try Task.checkCancellation()
            if [301, 302, 303, 307, 308].contains(response.status), redirects < 4, let location = response.headers["location"],
               let next = URL(string: location, relativeTo: url)?.absoluteURL,
               let checked = try? WebReadCommand.validatedURL(next.absoluteString) {
                redirects += 1
                url = checked
                continue
            }
            guard (200...299).contains(response.status) else { throw statusError(response.status) }
            guard ["", "identity"].contains(response.headers["content-encoding"]?.lowercased() ?? "") else { throw unreadable }
            guard readableTypes.contains(response.mimeType) else { throw notText }
            return try extract(response.body, url: url, mimeType: response.mimeType, encodingName: response.textEncodingName)
        }
    }

    public static func extract(_ data: Data, url: URL, mimeType: String, encodingName: String? = nil) throws -> WebPageContent {
        guard data.count <= maximumBytes else { throw tooLarge }
        var encoding = String.Encoding.utf8
        if let encodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            guard cf != kCFStringEncodingInvalidId else { throw unreadable }
            encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }
        guard let source = String(data: data, encoding: encoding) else { throw unreadable }
        let title: String
        let text: String
        if mimeType.lowercased() == "text/plain" {
            title = url.host ?? "웹 페이지"
            text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if ["text/html", "application/xhtml+xml"].contains(mimeType.lowercased()) {
            let document = try XMLDocument(xmlString: source, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
            let titleNode = try document.nodes(forXPath: "//*[local-name()='title']").first
            title = normalize(titleNode?.stringValue ?? url.host ?? "웹 페이지")
            let bodies = try document.nodes(forXPath: "//*[local-name()='body']")
            guard let body = bodies.first else { throw unreadable }
            let passwords = try body.nodes(forXPath: ".//*[local-name()='input' and translate(@type, 'PASSWORD', 'password')='password']")
            guard passwords.isEmpty else { throw DarvisError.unsupported("로그인이 포함된 페이지는 읽지 않았어요. 브라우저에서 원문을 확인해 주세요.") } // copy:prompt
            var parts: [String] = []
            collect(body, into: &parts)
            text = parts.joined().split(separator: "\n", omittingEmptySubsequences: true)
                .map { normalize(String($0)) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        } else { throw DarvisError.unsupported("지금은 HTML·텍스트 페이지를 읽을 수 있어요.") } // copy:prompt
        guard !text.isEmpty else { throw unreadable }
        return WebPageContent(title: String(title.prefix(200)), sourceURL: url,
                              text: String(text.prefix(maximumCharacters)), isTruncated: text.count > maximumCharacters)
    }

    private static let skipped: Set<String> = ["head", "script", "style", "noscript", "template", "nav", "aside", "form", "input", "textarea", "select", "button", "svg", "canvas", "iframe", "object", "embed"]
    private static let blocks: Set<String> = ["div", "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "tr", "pre", "blockquote", "section", "article", "br", "hr"]

    private static func collect(_ node: XMLNode, into parts: inout [String]) {
        if node.kind == .text { parts.append(node.stringValue ?? ""); return }
        guard node.kind == .element, let element = node as? XMLElement else { return }
        let name = (element.localName ?? element.name ?? "").lowercased()
        let style = (element.attribute(forName: "style")?.stringValue ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        guard !skipped.contains(name), element.attribute(forName: "hidden") == nil,
              element.attribute(forName: "aria-hidden")?.stringValue?.lowercased() != "true",
              !style.contains("display:none"), !style.contains("visibility:hidden") else { return }
        if blocks.contains(name) { parts.append("\n") }
        for child in node.children ?? [] { collect(child, into: &parts) }
        if blocks.contains(name) { parts.append("\n") }
    }

    private static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    private static let readableTypes: Set<String> = ["text/html", "text/plain", "application/xhtml+xml"]
    private static func statusError(_ status: Int) -> DarvisError {
        .transport("페이지를 읽지 못했어요. 사이트 응답은 HTTP \(status)입니다. 로그인이나 접근 확인이 필요하면 브라우저에서 원문을 열어 주세요.") // copy:prompt
    }
    private static var notText: DarvisError { .unsupported("지금은 HTML·텍스트 페이지를 읽을 수 있어요. PDF나 파일은 브라우저에서 열어 주세요.") } // copy:prompt
    private static var unreadable: DarvisError { .unsupported("가져올 수 있는 글을 찾지 못했어요. 로그인이나 화면 렌더링이 필요한 사이트는 브라우저에서 확인해 주세요.") }
    static var tooLarge: DarvisError { .unsupported("페이지가 읽기 한도인 1 MB를 넘었어요. 더 짧은 페이지를 지정해 주세요.") }
}

private final class PageRequestPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var redirects = 0
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 4, request.httpMethod == "GET", let url = request.url,
              (try? WebReadCommand.validatedURL(url.absoluteString)) != nil else { completionHandler(nil); return }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
