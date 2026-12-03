import Foundation
import DarvisCore

public struct MissionURLPolicy: Sendable {
    public static let maximumOpens = 40
    public static let maximumHosts = 12
    public static let deniedSegments: Set<String> = ["logout", "signout", "sign_out", "delete", "remove", "unsubscribe", "checkout",
                                                     "purchase", "pay", "payment", "oauth", "authorize", "intent", "messages", "inbox",
                                                     "mail", "settings", "account", "billing", "notifications", "wallet", "password", "security"]
    public static let deniedHosts: Set<String> = ["mail.google.com", "accounts.google.com", "myaccount.google.com", "pay.google.com",
                                                  "outlook.live.com", "outlook.office.com", "outlook.office365.com", "login.live.com",
                                                  "login.microsoftonline.com", "appleid.apple.com", "icloud.com", "paypal.com", "kbstar.com",
                                                  "ibk.co.kr", "toss.im", "kakaopay.com", "payco.com", "upbit.com", "bithumb.com"]
    static let deniedWords: Set<String> = Set(deniedSegments.map(compact)).union(["myaccount", "logoff", "signoff"])
    static let actionWords: Set<String> = ["logout", "signout", "logoff", "signoff", "delete", "remove", "unsubscribe"]
    static let actionNames: Set<String> = ["action", "do", "op", "cmd", "act", "mode", "task", "method"]
    static let pageExtensions = [".php", ".html", ".htm", ".aspx", ".asp", ".jsp", ".do", ".action"]

    public private(set) var opens = 0
    public private(set) var hosts: Set<String> = []

    public init() {}

    public var remainingOpens: Int { max(0, Self.maximumOpens - opens) }

    public static func shape(_ text: String) throws -> URL {
        guard text.count <= 2_048 else { throw denied("주소가 2,048자를 넘어요.") }
        guard let components = URLComponents(string: text), let url = components.url else { throw denied("주소 형식이 올바르지 않아요.") }
        guard components.scheme?.lowercased() == "https" else { throw denied("https 주소만 열 수 있어요.") }
        guard components.user == nil, components.password == nil else { throw denied("계정 정보가 들어간 주소는 열지 않아요.") }
        guard let host = components.host, !host.isEmpty else { throw denied("호스트가 없는 주소예요.") }
        guard (components.percentEncodedQuery?.count ?? 0) <= 300 else { throw denied("검색 조건(쿼리)이 300자를 넘어요.") }
        return url
    }

    public static func check(_ text: String) throws -> URL {
        let url = try shape(text)
        let host = normalizedHost(url)
        guard !deniedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }), !host.contains("bank") else {
            throw denied("\(host)은 메일·계정·금융 사이트라 열지 않아요.")
        }
        guard BrowserAction.isPublicDomain(host), host != "home.arpa", !host.hasSuffix(".home.arpa") else {
            throw denied("\(host)은 공개 인터넷 이름이 아니라 열지 않아요. IP 주소와 내부망 이름은 열 수 없어요.")
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let port = components?.port, port != 443 { throw denied("\(host)의 \(port)번 포트는 열지 않아요. 기본 https 포트만 열 수 있어요.") }
        if let segment = url.pathComponents.first(where: { $0 != "/" && isDeniedSegment($0) }) { throw segmentDenied(segment) }
        try checkQuery(components?.queryItems ?? [])
        let rawFragment = text.firstIndex(of: "#").map { String(text[text.index(after: $0)...]) } ?? components?.percentEncodedFragment
        if let fragment = rawFragment, fragment.contains("/") || fragment.contains("?") {
            for part in fragment.split(separator: "#", omittingEmptySubsequences: true) where part.contains("/") || part.contains("?") {
                let route = part.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
                let pieces = route[0].split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
                if let piece = pieces.first(where: isDeniedSegment) { throw segmentDenied(piece) }
                if route.count == 2 { try checkQuery(URLComponents(string: "?" + route[1])?.queryItems ?? []) }
            }
        }
        return url
    }

    private static func checkQuery(_ items: [URLQueryItem]) throws {
        for item in items {
            let name = compact(item.name), value = compact(item.value ?? "")
            if actionWords.contains(name) || (actionNames.contains(name) && (actionWords.contains(value) || isDeniedWord(value))) {
                throw denied("주소의 검색 조건 ‘\(item.name)=\(String((item.value ?? "").prefix(40)))’ 때문에 열지 않아요.")
            }
        }
    }

    public static func checkNetwork(host: String) async throws {
        let refusal = denied("\(host)의 주소를 공개 인터넷 주소로 확인하지 못해 열지 않아요(내부망·예약 주소 또는 DNS 실패).")
        guard let url = URL(string: "https://" + host + "/") else { throw refusal }
        do { try await PublicSourceNetwork.validate(url) }
        catch let error as CancellationError { throw error }
        catch { throw refusal }
    }

    public static func vet(_ text: String, network: @Sendable (String) async throws -> Void) async throws -> URL {
        let url = try check(text)
        try await network(normalizedHost(url))
        return url
    }

    public mutating func admit(_ text: String) throws -> URL {
        let url = try Self.check(text)
        guard opens < Self.maximumOpens else { throw Self.denied("이번 임무에서 열 수 있는 페이지 \(Self.maximumOpens)개를 모두 썼어요. 지금까지 찾은 내용으로 마무리하세요.") }
        let host = Self.normalizedHost(url)
        guard hosts.contains(host) || hosts.count < Self.maximumHosts else {
            throw Self.denied("이번 임무에서 방문할 수 있는 사이트 \(Self.maximumHosts)곳을 모두 썼어요. 이미 방문한 사이트만 열 수 있어요.")
        }
        opens += 1
        hosts.insert(host)
        return url
    }

    static func isDeniedSegment(_ segment: String) -> Bool {
        var low = segment.lowercased()
        if let semi = low.firstIndex(of: ";") { low = String(low[..<semi]) }
        if let ext = pageExtensions.first(where: { low.hasSuffix($0) }) { low.removeLast(ext.count) }
        let tokens = words(low)
        return isDeniedWord(tokens.joined()) || (!tokens.isEmpty && tokens.allSatisfy(isDeniedWord))
    }

    static func isDeniedWord(_ word: String) -> Bool {
        deniedWords.contains(word) || (word.hasSuffix("s") && deniedWords.contains(String(word.dropLast())))
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    static func compact(_ text: String) -> String { words(text).joined() }

    private static func segmentDenied(_ segment: String) -> DarvisError {
        denied("주소에 ‘\(segment)’가 있어 열지 않아요. 로그아웃·결제·계정·메시지 같은 화면은 열 수 없어요.")
    }

    static func normalizedHost(_ url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    private static func denied(_ reason: String) -> DarvisError { .unsupported("열지 않았어요: \(reason)") }
}
