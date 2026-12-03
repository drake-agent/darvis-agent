import Foundation
import Network
import Security

public struct PinnedPageRequest: Sendable, Equatable {
    public let url: URL
    public let addresses: [String]
    public init(url: URL, addresses: [String]) { self.url = url; self.addresses = addresses }
}

public struct PinnedPageResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }
    public var mimeType: String {
        (headers["content-type"] ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }
    public var textEncodingName: String? {
        for parameter in (headers["content-type"] ?? "").split(separator: ";").dropFirst() {
            let pair = parameter.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0].lowercased() == "charset" { return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        }
        return nil
    }
}

public enum PinnedHTTP {
    static let headLimit = 64 * 1024

    public static func fetch(_ request: PinnedPageRequest) async throws -> PinnedPageResponse {
        let head = try requestHead(for: request.url)
        guard request.url.scheme?.lowercased() == "https", let host = request.url.host else { throw URLError(.badURL) }
        let deadline = DispatchTime.now() + 25
        for address in request.addresses.prefix(3) {
            do {
                return try await PinnedExchange(host: host, address: address, port: request.url.port ?? 443, request: head,
                                                limit: PublicPageReader.maximumBytes, deadline: deadline).run()
            } catch PinnedExchange.Failure.notConnected { continue }
        }
        throw URLError(.cannotConnectToHost)
    }

    public static func requestHead(for url: URL) throws -> Data {
        guard let host = url.host, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { target += "?" + query }
        let authority = url.port.map { "\(host):\($0)" } ?? host
        guard (target + authority).unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else { throw URLError(.badURL) }
        return Data(("GET \(target) HTTP/1.1\r\nHost: \(authority)\r\nAccept: text/html, text/plain;q=0.9\r\n" +
                      "Accept-Encoding: identity\r\nUser-Agent: Darvis\r\nConnection: close\r\n\r\n").utf8)
    }

    public static func parse(_ buffer: Data, complete: Bool, limit: Int) throws -> PinnedPageResponse? {
        let bytes = [UInt8](buffer)
        var start = 0
        while true {
            guard let end = find([13, 10, 13, 10], in: bytes, from: start) else {
                guard bytes.count - start <= headLimit, !complete else { throw malformed }
                return nil
            }
            guard end - start <= headLimit else { throw malformed }
            var lines = String(decoding: bytes[start..<end], as: UTF8.self).components(separatedBy: "\r\n")
            let statusLine = lines.removeFirst().split(separator: " ", maxSplits: 2)
            guard statusLine.count >= 2, statusLine[0].hasPrefix("HTTP/1."), statusLine[1].count == 3,
                  let status = Int(statusLine[1]), (100...599).contains(status) else { throw malformed }
            var headers: [String: String] = [:]
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { throw malformed }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[name] = headers[name].map { "\($0), \(value)" } ?? value
            }
            let bodyStart = end + 4
            if status < 200 { start = bodyStart; continue }
            guard (200...299).contains(status) else { return PinnedPageResponse(status: status, headers: headers) }
            if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
                guard let body = try dechunk(bytes, from: bodyStart, limit: limit) else {
                    if complete { throw malformed }
                    return nil
                }
                return PinnedPageResponse(status: status, headers: headers, body: body)
            }
            if let lengthText = headers["content-length"] {
                guard !lengthText.isEmpty, lengthText.allSatisfy(\.isASCII), lengthText.allSatisfy(\.isNumber),
                      lengthText.count <= 12, let length = Int(lengthText) else { throw malformed }
                guard length <= limit else { throw PublicPageReader.tooLarge }
                guard bytes.count - bodyStart >= length else {
                    if complete { throw malformed }
                    return nil
                }
                return PinnedPageResponse(status: status, headers: headers, body: Data(bytes[bodyStart..<(bodyStart + length)]))
            }
            guard bytes.count - bodyStart <= limit else { throw PublicPageReader.tooLarge }
            return complete ? PinnedPageResponse(status: status, headers: headers, body: Data(bytes[bodyStart...])) : nil
        }
    }

    private static func dechunk(_ bytes: [UInt8], from start: Int, limit: Int) throws -> Data? {
        var body = Data()
        var at = start
        while true {
            guard let lineEnd = find([13, 10], in: bytes, from: at) else {
                guard bytes.count - at <= 1024 else { throw malformed }
                return nil
            }
            let line = String(decoding: bytes[at..<lineEnd], as: UTF8.self)
            let sizeText = (line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                .trimmingCharacters(in: .whitespaces)
            guard !sizeText.isEmpty, sizeText.count <= 8, sizeText.allSatisfy(\.isHexDigit),
                  let size = Int(sizeText, radix: 16) else { throw malformed }
            if size == 0 { return body }
            guard body.count + size <= limit else { throw PublicPageReader.tooLarge }
            let dataStart = lineEnd + 2
            guard bytes.count >= dataStart + size + 2 else { return nil }
            guard bytes[dataStart + size] == 13, bytes[dataStart + size + 1] == 10 else { throw malformed }
            body.append(contentsOf: bytes[dataStart..<(dataStart + size)])
            at = dataStart + size + 2
        }
    }

    private static func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= needle.count, start <= bytes.count - needle.count else { return nil }
        for index in start...(bytes.count - needle.count) where bytes[index] == needle[0] {
            if Array(bytes[index..<(index + needle.count)]) == needle { return index }
        }
        return nil
    }

    static var malformed: URLError { URLError(.badServerResponse) }
}

private final class PinnedExchange: @unchecked Sendable {
    enum Failure: Error { case notConnected }
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let request: Data
    private let limit: Int
    private let deadline: DispatchTime
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PinnedPageResponse, Error>?
    private var outcome: Result<PinnedPageResponse, Error>?
    private var ready = false
    private var buffer = Data()

    init(host: String, address: String, port: Int, request: Data, limit: Int, deadline: DispatchTime) throws {
        let queue = DispatchQueue(label: "darvis.public-page")
        let pinned: NWEndpoint.Host
        if let v4 = IPv4Address(address) { pinned = .ipv4(v4) } else if let v6 = IPv6Address(address) { pinned = .ipv6(v6) } else { throw Failure.notConnected }
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw URLError(.badURL) }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(options, host)
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            let trust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess else { complete(false); return }
            complete(SecTrustEvaluateWithError(trust, nil))
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 12
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.preferNoProxies = true
        connection = NWConnection(to: .hostPort(host: pinned, port: port), using: parameters)
        self.queue = queue; self.request = request; self.limit = limit; self.deadline = deadline
    }

    func run() async throws -> PinnedPageResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PinnedPageResponse, Error>) in
                let early: Result<PinnedPageResponse, Error>? = lock.withLock {
                    if outcome == nil { self.continuation = continuation }
                    return outcome
                }
                if let early { continuation.resume(with: early); return }
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.lock.withLock { self.ready = true }
                        self.send()
                    case .failed, .waiting: self.fail(URLError(.networkConnectionLost))
                    case .cancelled: self.fail(CancellationError())
                    default: break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: deadline) { [weak self] in self?.finish(.failure(URLError(.timedOut))) }
            }
        } onCancel: { finish(.failure(CancellationError())) }
    }

    private func send() {
        connection.send(content: request, completion: .contentProcessed { [self] error in
            if error != nil { fail(URLError(.networkConnectionLost)) } else { receive() }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, failure in
            if let data { buffer.append(data) }
            guard buffer.count <= 2 * limit + PinnedHTTP.headLimit else { finish(.failure(PublicPageReader.tooLarge)); return }
            do {
                if let response = try PinnedHTTP.parse(buffer, complete: isComplete || failure != nil, limit: limit) {
                    finish(.success(response)); return
                }
            } catch { finish(.failure(error)); return }
            if isComplete || failure != nil { finish(.failure(URLError(.networkConnectionLost))) } else { receive() }
        }
    }

    private func fail(_ error: Error) {
        let connected = lock.withLock { ready }
        let reported: Error = connected || error is CancellationError ? error : Failure.notConnected
        finish(.failure(reported))
    }

    private func finish(_ result: Result<PinnedPageResponse, Error>) {
        let (first, waiter) = lock.withLock { () -> (Bool, CheckedContinuation<PinnedPageResponse, Error>?) in
            guard outcome == nil else { return (false, nil) }
            outcome = result
            defer { continuation = nil }
            return (true, continuation)
        }
        guard first else { return }
        connection.cancel()
        waiter?.resume(with: result)
    }
}
