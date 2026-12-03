import Foundation

public enum BrowserApp: String, Codable, Sendable {
    case chrome, safari
    public var title: String { self == .chrome ? "Chrome" : "Safari" }
    public var bundleID: String { (self == .chrome ? AppCatalog.chrome : .safari).bundleIDs[0] }
}

public enum BrowserOperation: String, Codable, Sendable { case openPage, search, interact }

public struct BrowserAction: Codable, Sendable, Equatable {
    public var browser: BrowserApp
    public var operation: BrowserOperation
    public var value: String

    public init(browser: BrowserApp, operation: BrowserOperation, value: String) {
        self.browser = browser; self.operation = operation; self.value = value
    }

    public func destinationURL() throws -> URL {
        guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw DarvisError.unsupported("줄바꿈이나 제어 문자가 없는 검색어·주소를 사용해 주세요.") // copy:prompt
        }
        switch operation {
        case .interact: throw DarvisError.unsupported("연결한 Chrome 탭 전용 동작")
        case .search:
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 1000 else {
                throw DarvisError.unsupported("검색어가 비어 있거나 너무 길어요. 짧은 검색어로 다시 요청해 주세요.") // copy:prompt
            }
            var components = URLComponents()
            components.scheme = "https"; components.host = "www.google.com"; components.path = "/search"
            components.queryItems = [URLQueryItem(name: "q", value: value)]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = components.url else { throw DarvisError.invalidRequest }
            return url
        case .openPage:
            let afterScheme = value.dropFirst(8)
            let rawHost = String(afterScheme.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" }).lowercased()
            guard value.utf8.count <= 4096, !value.contains("\\"),
                  value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  let components = URLComponents(string: value), components.scheme?.lowercased() == "https",
                  components.user == nil, components.password == nil, components.port == nil,
                  components.fragment == nil, let url = components.url,
                  let urlHost = url.host?.lowercased(), rawHost == urlHost, Self.isPublicDomain(urlHost) else {
                throw DarvisError.unsupported("공개 사이트의 https:// 주소를 사용해 주세요. 계정 정보·IP 주소·내부 주소·별도 포트는 열지 않아요.") // copy:prompt
            }
            return url
        }
    }

    package static func isPublicDomain(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2,
              !["localhost", "local", "internal", "test", "invalid", "example", "onion"].contains(String(labels.last ?? "")),
              labels.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                  label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }), labels.last?.contains(where: { $0.isLetter }) == true else { return false }
        return !labels.allSatisfy { label in
            label.allSatisfy(\.isNumber) || (label.hasPrefix("0x") && label.dropFirst(2).allSatisfy(\.isHexDigit))
        }
    }
}
