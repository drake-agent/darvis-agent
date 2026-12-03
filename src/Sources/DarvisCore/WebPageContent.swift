import Foundation

public struct WebPageContent: Codable, Sendable, Equatable {
    public var title: String
    public var sourceURL: URL
    public var text: String
    public var fetchedAt: Date
    public var isTruncated: Bool
    public var product: ProductSnapshot?

    public init(title: String, sourceURL: URL, text: String, fetchedAt: Date = Date(), isTruncated: Bool = false, product: ProductSnapshot? = nil) {
        self.title = title; self.sourceURL = sourceURL; self.text = text
        self.fetchedAt = fetchedAt; self.isTruncated = isTruncated
        self.product = product
    }
}

public struct ProductSnapshot: Codable, Sendable, Equatable {
    public struct Option: Codable, Sendable, Equatable {
        public var name: String
        public var value: String?
        public init(name: String, value: String?) { self.name = name; self.value = value }
    }
    public var title: String
    public var displayedPrice: String?
    public var availabilityText: String?
    public var options: [Option]

    public init(title: String, displayedPrice: String?, availabilityText: String?, options: [Option]) {
        self.title = title; self.displayedPrice = displayedPrice
        self.availabilityText = availabilityText; self.options = options
    }

    public func validate(source: URL) throws {
        func valid(_ text: String, limit: Int) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf16.count <= limit
                && text.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard source.scheme == "https", ["keychron.com", "www.keychron.com"].contains(source.host?.lowercased() ?? ""),
              source.path.range(of: #"^/products/[^/]+/?$"#, options: .regularExpression) != nil,
              valid(title, limit: 240), displayedPrice.map({ valid($0, limit: 120) }) ?? true,
              availabilityText.map({ valid($0, limit: 120) }) ?? true, options.count <= 8,
              Set(options.map(\.name)).count == options.count,
              options.allSatisfy({ valid($0.name, limit: 80) && ($0.value.map { valid($0, limit: 240) } ?? true) })
        else { throw DarvisError.invalidRequest }
    }
}

public enum WebReadCommand {
    public static func parse(_ prompt: String) throws -> URL? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [#"^(https?://\S+)\s+읽어(?:\s*(?:줘|주세요))?[.!?]?$"#, #"^read\s+(https?://\S+)$"#]
        for pattern in patterns {
            let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            guard text.rangeOfCharacter(from: .controlCharacters) == nil else { throw DarvisError.invalidRequest }
            return try validatedURL(String(text[range]))
        }
        return nil
    }

    public static func validatedURL(_ value: String) throws -> URL {
        try BrowserAction(browser: .chrome, operation: .openPage, value: value).destinationURL()
    }
}
