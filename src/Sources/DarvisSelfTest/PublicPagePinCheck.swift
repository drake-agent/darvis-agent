import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func publicPagePinCheck() async throws {
        for address in ["127.0.0.1", "127.255.0.9", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.169.254",
                        "0.0.0.0", "0.1.2.3", "::1", "::", "fc00::1", "fd12:3456::1", "fe80::1", "febf::1", "::ffff:127.0.0.1",
                        "::ffff:10.0.0.1", "::ffff:172.16.0.1", "::ffff:192.168.0.1", "::ffff:169.254.169.254", "::ffff:0.0.0.0"] {
            try require(!PublicSourceNetwork.isPublicAddress(address), "pin: \(address) is refused")
        }
        print("PASS: pin: private, loopback, link-local and IPv4-mapped ranges are refused")

        let lookups = FlippingResolver(["rebind.example.net": [["93.184.215.14"], ["127.0.0.1"]],
                                        "hop.example.net": [["93.184.215.15"], ["192.168.0.1"]],
                                        "router.example.net": [["192.168.1.1"]]])
        let web: [String: StubWeb.Page] = [
            "https://rebind.example.net/": .init(status: 200, html: "<html><head><title>Rebind</title></head><body><p>Public rebind text.</p></body></html>"),
            "https://rebind.example.net/hop": .init(status: 302, location: "https://hop.example.net/page"),
            "https://hop.example.net/page": .init(status: 200, html: "<html><head><title>Hop</title></head><body><p>Public hop text.</p></body></html>"),
            "https://rebind.example.net/router": .init(status: 302, location: "https://router.example.net/admin"),
            "https://router.example.net/admin": .init(status: 200, html: "<html><body><p>Router admin console.</p></body></html>")]
        let network = StubWeb.network(web, resolve: { lookups.resolve($0) })

        let page = try await PublicPageReader.read(URL(string: "https://rebind.example.net/")!, publicNetworkOnly: true, network: network)
        try require(page.text.contains("Public rebind text."), "pin: the public page is read")
        try require(StubWeb.pinned == [PinnedPageRequest(url: URL(string: "https://rebind.example.net/")!, addresses: ["93.184.215.14"])],
                    "pin: the request goes to the checked address, not a later answer (sent: \(StubWeb.pinned))")
        try require(lookups.count("rebind.example.net") == 1, "pin: the host is looked up exactly once per read")
        print("PASS: pin: a rebinding host is connected at the address that was checked, looked up once")

        StubWeb.reset(); lookups.reset()
        let hop = try await PublicPageReader.read(URL(string: "https://rebind.example.net/hop")!, publicNetworkOnly: true, network: network)
        try require(hop.text.contains("Public hop text.") && hop.sourceURL.host == "hop.example.net", "pin: a public redirect is followed")
        try require(StubWeb.pinned.map(\.addresses) == [["93.184.215.14"], ["93.184.215.15"]],
                    "pin: every redirect hop goes to its own checked address (sent: \(StubWeb.pinned))")
        try require(lookups.count("rebind.example.net") == 1 && lookups.count("hop.example.net") == 1, "pin: each hop is looked up once")
        print("PASS: pin: every redirect hop is looked up once, checked and pinned")

        StubWeb.reset(); lookups.reset()
        let router = try? await PublicPageReader.read(URL(string: "https://rebind.example.net/router")!, publicNetworkOnly: true, network: network)
        try require(router == nil && StubWeb.sent == ["https://rebind.example.net/router"],
                    "pin: a redirect to a private host sends nothing there (sent: \(StubWeb.sent))")
        print("PASS: pin: a redirect hop to a private address is refused before any request")

        let gzip = PublicNetwork(resolve: { _ in ["93.184.215.14"] }, fetch: { _ in
            PinnedPageResponse(status: 200, headers: ["content-type": "text/html", "content-encoding": "gzip"], body: Data("<p>x</p>".utf8))
        })
        let compressed = try? await PublicPageReader.read(URL(string: "https://example.com/")!, publicNetworkOnly: true, network: gzip)
        try require(compressed == nil, "pin: a compressed body we did not ask for is not read as text")

        try pinnedHTTPParserCheck()
        try await pinnedTransportLoopbackCheck()
        print("DARVIS_PUBLIC_PAGE_PIN_OK")
    }

    private static func pinnedHTTPParserCheck() throws {
        func parse(_ text: String, complete: Bool, limit: Int = 1000) throws -> PinnedPageResponse? {
            try PinnedHTTP.parse(Data(text.utf8), complete: complete, limit: limit)
        }
        func refused(_ text: String, complete: Bool, limit: Int = 1000) -> Bool { (try? parse(text, complete: complete, limit: limit)) == nil }
        let sized = try parse("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=\"EUC-KR\"\r\nContent-Length: 5\r\n\r\nhelloEXTRA", complete: false)
        try require(sized?.body == Data("hello".utf8) && sized?.mimeType == "text/html" && sized?.textEncodingName == "EUC-KR",
                    "http: Content-Length body, MIME type and charset")
        try require(try parse("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel", complete: false) == nil, "http: a short body waits for more")
        try require(refused("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel", complete: true), "http: a body cut short by close is refused")
        let chunked = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;x=y\r\n world\r\n0\r\n\r\n"
        try require(try parse(chunked, complete: false)?.body == Data("hello world".utf8), "http: chunked body")
        try require(try parse(String(chunked.prefix(60)), complete: false) == nil, "http: a partial chunked body waits for more")
        try require(refused("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-5\r\nhello\r\n0\r\n\r\n", complete: false), "http: a negative chunk size is refused")
        try require(try parse("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", complete: false)?.body == Data("ok".utf8),
                    "http: an interim 1xx response is skipped")
        let redirect = try parse("HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 900\r\n\r\n", complete: false)
        try require(redirect?.status == 302 && redirect?.headers["location"] == "/next" && redirect?.body.isEmpty == true,
                    "http: a redirect is returned at its headers, body never read")
        try require(refused("HTTP/1.1 200 OK\r\nContent-Length: 1001\r\n\r\n", complete: false), "http: a Content-Length over the limit is refused")
        try require(refused("HTTP/1.1 200 OK\r\n\r\n" + String(repeating: "a", count: 1001), complete: false), "http: a close-delimited body over the limit is refused")
        try require(try parse("HTTP/1.1 200 OK\r\n\r\nuntil close", complete: false) == nil && parse("HTTP/1.1 200 OK\r\n\r\nuntil close", complete: true)?.body == Data("until close".utf8),
                    "http: a close-delimited body ends at close")
        try require(refused("hello\r\n\r\n", complete: false) && refused("HTTP/1.1 200 OK\r\nno colon\r\n\r\n", complete: false), "http: a malformed head is refused")
        let headData = try PinnedHTTP.requestHead(for: URL(string: "https://example.com/a%20b?q=1&r=%ED")!)
        let head = String(decoding: headData, as: UTF8.self)
        try require(head.hasPrefix("GET /a%20b?q=1&r=%ED HTTP/1.1\r\nHost: example.com\r\n") && head.hasSuffix("Connection: close\r\n\r\n"),
                    "http: the request keeps the original path, query and Host")
        let rootData = try PinnedHTTP.requestHead(for: URL(string: "https://example.com")!)
        try require(String(decoding: rootData, as: UTF8.self).hasPrefix("GET / HTTP/1.1\r\n"), "http: an empty path is sent as /")
        print("PASS: pin: HTTP/1.1 parser and request head")
    }

    private static func pinnedTransportLoopbackCheck() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try require(listener >= 0, "pin loopback: listener socket")
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> Bool in
                guard bind(listener, raw, length) == 0 else { return false }
                return getsockname(listener, raw, &length) == 0
            }
        }
        guard bound, listen(listener, 1) == 0 else { close(listener); throw CheckError.failed("pin loopback: bind 127.0.0.1") }
        let port = UInt16(bigEndian: address.sin_port)
        async let hello: Data = withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: readClientHello(listener)) }
        }
        let url = URL(string: "https://rebind.invalid:\(port)/secret")!
        let fetched = try? await PinnedHTTP.fetch(PinnedPageRequest(url: url, addresses: ["127.0.0.1"]))
        let bytes = await hello
        try require(fetched == nil, "pin loopback: a server that drops the handshake gives no page")
        try require(bytes.range(of: Data("rebind.invalid".utf8)) != nil,
                    "pin loopback: the connection went to the pinned 127.0.0.1 with the original hostname as SNI (\(bytes.count) bytes)")
        try require(bytes.range(of: Data("GET /secret".utf8)) == nil, "pin loopback: no plaintext request before TLS is up")
        print("PASS: pin loopback: the live transport connects to the pinned address and keeps the hostname for TLS")
    }

    private static func readClientHello(_ listener: Int32) -> Data {
        defer { close(listener) }
        var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&waiting, 1, 10_000) > 0 else { return Data() }
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return Data() }
        defer { close(client) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while received.count < 64 * 1024, received.range(of: Data("rebind.invalid".utf8)) == nil {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            received.append(contentsOf: buffer[0..<count])
        }
        return received
    }
}

private final class FlippingResolver: @unchecked Sendable {
    private let lock = NSLock()
    private let answers: [String: [[String]]]
    private var counts: [String: Int] = [:]
    init(_ answers: [String: [[String]]]) { self.answers = answers }
    func resolve(_ host: String) -> [String]? {
        lock.withLock {
            let index = counts[host, default: 0]
            counts[host] = index + 1
            guard let list = answers[host], !list.isEmpty else { return nil }
            return list[min(index, list.count - 1)]
        }
    }
    func count(_ host: String) -> Int { lock.withLock { counts[host, default: 0] } }
    func reset() { lock.withLock { counts = [:] } }
}
