import Foundation
import DarvisCore

public struct SearchHit: Sendable, Equatable {
    public let title: String
    public let url: URL
    public let context: String
    public init(title: String, url: URL, context: String = "") { self.title = title; self.url = url; self.context = context }
}

public enum PublicWebSearch {
    public static func search(_ query: String) async throws -> [SearchHit] {
        guard validQuery(query) else { throw DarvisError.invalidRequest }
        var parts = URLComponents(string: "https://www.bing.com/search")!
        parts.queryItems = [.init(name: "q", value: query), .init(name: "format", value: "rss")]
        let url = parts.url!
        try await PublicSourceNetwork.validate(url)
        var request = URLRequest(url: url)
        request.setValue("Darvis/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/rss+xml, text/xml", forHTTPHeaderField: "Accept")
        let data = try await ResearchHTTP.data(request, limit: 256_000, timeout: 20)
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> [SearchHit] {
        guard data.count <= 256_000,
              let text = String(data: data, encoding: .utf8),
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"), !text.localizedCaseInsensitiveContains("<!ENTITY") else { throw unavailable }
        let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard doc.rootElement()?.name == "rss" else { throw unavailable }
        var hits: [SearchHit] = [], seen = Set<URL>()
        for node in try doc.nodes(forXPath: "/rss/channel/item").prefix(12) {
            guard let element = node as? XMLElement,
                  let value = element.elements(forName: "link").first?.stringValue,
                  let url = try? WebReadCommand.validatedURL(value), url.scheme == "https", seen.insert(url).inserted else { continue }
            hits.append(.init(title: String((element.elements(forName: "title").first?.stringValue ?? "공개 페이지").prefix(200)), url: url))
        }
        guard !hits.isEmpty else { throw unavailable }
        return Array(hits.prefix(8))
    }
    static func validQuery(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 300 &&
        value.rangeOfCharacter(from: .controlCharacters) == nil && !value.contains("://")
    }
    private static var unavailable: DarvisError { .unsupported("공개 검색 결과를 읽지 못했어요. 검색어를 구체적으로 적거나 잠시 후 다시 요청해 주세요.") }
}
