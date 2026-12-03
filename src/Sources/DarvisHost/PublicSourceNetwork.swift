import Foundation
import Darwin
import DarvisCore

public enum PublicSourceNetwork {
    public static func validate(_ url: URL) async throws { try await validate(url, resolve: resolve) }

    public static func validate(_ url: URL, resolve: @escaping @Sendable (String) -> [String]?) async throws {
        _ = try await publicAddresses(url, resolve: resolve)
    }

    public static func publicAddresses(_ url: URL, resolve: @escaping @Sendable (String) -> [String]?) async throws -> [String] {
        _ = try WebReadCommand.validatedURL(url.absoluteString)
        guard let host = url.host else { throw DarvisError.invalidRequest }
        try Task.checkCancellation()
        let permitted = await Task.detached(priority: .utility) { () -> [String]? in
            guard let addresses = resolve(host), !addresses.isEmpty, addresses.allSatisfy(isPublicAddress) else { return nil }
            return addresses
        }.value
        try Task.checkCancellation()
        guard let permitted else { throw DarvisError.unsupported("출처의 공개 인터넷 주소를 확인하지 못했어요. 내부·예약 주소에는 연결하지 않았습니다.") } // copy:prompt
        return permitted
    }

    public static func resolve(_ host: String) -> [String]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(first) }
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        var addresses: [String] = []
        while let entry = cursor {
            guard addresses.count < 32, let address = entry.pointee.ai_addr else { return nil }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, entry.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            addresses.append(String(cString: text))
            cursor = entry.pointee.ai_next
        }
        return addresses
    }

    public static func isPublicAddress(_ text: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            let bytes = withUnsafeBytes(of: &v4) { Array($0) }
            let a = Int(bytes[0]), b = Int(bytes[1]), c = Int(bytes[2])
            return !(a == 0 || a == 10 || a == 127 || a >= 224 || (a == 100 && (64...127).contains(b)) ||
                     (a == 169 && b == 254) || (a == 172 && (16...31).contains(b)) ||
                     (a == 192 && (b == 168 || (b == 0 && [0, 2].contains(c)) || (b == 88 && c == 99))) ||
                     (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) || (a == 203 && b == 0 && c == 113))
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        guard bytes[0] & 0xE0 == 0x20 else { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && (bytes[2] < 2 || (bytes[2] == 0x0D && bytes[3] == 0xB8)) { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return false }
        if bytes[0] == 0x3F && bytes[1] == 0xFF && bytes[2] & 0xF0 == 0 { return false }
        return true
    }
}

public struct PublicNetwork: @unchecked Sendable {
    public var resolve: @Sendable (String) -> [String]?
    public var fetch: @Sendable (PinnedPageRequest) async throws -> PinnedPageResponse
    public init(resolve: @escaping @Sendable (String) -> [String]?,
                fetch: @escaping @Sendable (PinnedPageRequest) async throws -> PinnedPageResponse = { try await PinnedHTTP.fetch($0) }) {
        self.resolve = resolve; self.fetch = fetch
    }
    public static let live = PublicNetwork(resolve: PublicSourceNetwork.resolve)
    func publicAddresses(_ url: URL) async throws -> [String] { try await PublicSourceNetwork.publicAddresses(url, resolve: resolve) }
}
