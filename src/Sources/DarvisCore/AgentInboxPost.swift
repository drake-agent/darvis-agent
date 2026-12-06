#if os(macOS)
import Foundation
import Darwin

extension AgentInbox {
    public static func readEndpoint(_ url: URL = endpointURL()) -> Endpoint? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              (info.st_mode & 0o077) == 0, info.st_size <= 4096,
              let data = FileManager.default.contents(atPath: url.path),
              let endpoint = try? JSONDecoder().decode(Endpoint.self, from: data),
              endpoint.port > 0, endpoint.token.count >= 32 else { return nil }
        return endpoint
    }

    public enum PostResult: Equatable, Sendable {
        case accepted
        case refused(Int)
        case unreachable
    }

    public static func post(_ event: Event, to endpoint: Endpoint, timeout: TimeInterval = 1) -> PostResult {
        guard let body = try? JSONEncoder().encode(event), body.count <= maxBodyBytes else { return .refused(413) }
        return post(body: body, to: endpoint, token: endpoint.token, timeout: timeout)
    }

    public static func post(body: Data, to endpoint: Endpoint, token: String?, path: String = eventPath,
                            timeout: TimeInterval = 1) -> PostResult {
        guard let (code, _) = exchange(body: body, to: endpoint, token: token, path: path, timeout: timeout,
                                       replyTimeout: timeout) else { return .unreachable }
        return (200..<300).contains(code) ? .accepted : .refused(code)
    }

    public static func ask(_ request: AskRequest, to endpoint: Endpoint, wait: TimeInterval = askWait + 2) -> Decision? {
        guard let body = try? JSONEncoder().encode(request), body.count <= maxBodyBytes,
              let (code, reply) = exchange(body: body, to: endpoint, token: endpoint.token, path: askPath, timeout: 1, replyTimeout: wait),
              code == 200, let answer = try? JSONDecoder().decode(AskReply.self, from: reply),
              replyMatches(answer, request) else { return nil }
        return answer.decision
    }

    public enum DecisionReply: Equatable, Sendable {
        case answer(Decision, delivery: String?)
        case kept
        case none
    }

    public static func askDecision(_ request: AskRequest, to endpoint: Endpoint, wait: TimeInterval) -> DecisionReply {
        guard let body = try? JSONEncoder().encode(request), body.count <= maxBodyBytes,
              let (code, reply) = exchange(body: body, to: endpoint, token: endpoint.token, path: askPath, timeout: 1, replyTimeout: wait)
        else { return .none }
        if code == 202 { return .kept }
        guard code == 200, let answer = try? JSONDecoder().decode(AskReply.self, from: reply) else { return .none }
        return .answer(answer.decision, delivery: answer.delivery)
    }

    public enum QuestionReply: Equatable, Sendable {
        case answer(Decision, answer: String?, delivery: String?)
        case kept
        case none
    }

    public static func askQuestion(_ request: AskRequest, to endpoint: Endpoint, wait: TimeInterval) -> QuestionReply {
        guard let body = try? JSONEncoder().encode(request), body.count <= maxBodyBytes,
              let (code, reply) = exchange(body: body, to: endpoint, token: endpoint.token, path: askPath, timeout: 1, replyTimeout: wait)
        else { return .none }
        if code == 202 { return .kept }
        guard code == 200, let decoded = try? JSONDecoder().decode(AskReply.self, from: reply) else { return .none }
        return .answer(decoded.decision, answer: decoded.answer, delivery: decoded.delivery)
    }

    @discardableResult
    public static func acknowledgeDecision(_ delivery: String, to endpoint: Endpoint) -> PostResult {
        guard let body = try? JSONEncoder().encode(DecisionAck(delivery: delivery)) else { return .refused(400) }
        return post(body: body, to: endpoint, token: endpoint.token, path: decisionAckPath, timeout: 2)
    }

    static func exchange(body: Data, to endpoint: Endpoint, token: String?, path: String,
                         timeout: TimeInterval, replyTimeout: TimeInterval) -> (Int, Data)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = endpoint.port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let started = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if started != 0 {
            guard errno == EINPROGRESS else { return nil }
            var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&poller, 1, Int32(timeout * 1000)) == 1 else { return nil }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else { return nil }
        }
        _ = fcntl(fd, F_SETFL, flags)
        var head = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let token { head += "\(tokenHeader): \(token)\r\n" }
        head += "\r\n"
        var request = Data(head.utf8)
        request.append(body)
        let sent = request.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let wrote = send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                guard wrote > 0 else { return false }
                offset += wrote
            }
            return true
        }
        guard sent else { return nil }
        var wait = timeval(tv_sec: Int(replyTimeout), tv_usec: Int32((replyTimeout - floor(replyTimeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let headerSeparator = Data("\r\n\r\n".utf8)
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var headEnd: Range<Data.Index>?
        var expectedBodyLength: Int?
        var hitLimit = false
        while true {
            if let end = headEnd, let expected = expectedBodyLength, reply.count - end.upperBound >= expected {
                break
            }
            let remaining = maxReplyBytes - reply.count
            if remaining <= 0 {
                var extra: UInt8 = 0
                if recv(fd, &extra, 1, MSG_PEEK | MSG_DONTWAIT) > 0 { hitLimit = true }
                break
            }
            let got = recv(fd, &buffer, min(buffer.count, remaining), 0)
            if got < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if got == 0 { break }
            reply.append(contentsOf: buffer[0..<got])
            if headEnd == nil, let found = reply.range(of: headerSeparator) {
                headEnd = found
                let headerText = String(decoding: reply[reply.startIndex..<found.lowerBound], as: UTF8.self)
                let lines = headerText.components(separatedBy: "\r\n")
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    if name == "content-length" {
                        let raw = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        guard let length = Int(raw), length >= 0, found.upperBound + length <= maxReplyBytes else { return nil }
                        expectedBodyLength = length
                    }
                }
            }
        }
        guard !hitLimit, let headEnd, reply.count > 12 else { return nil }
        let statusLine = String(decoding: reply[reply.startIndex..<headEnd.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n").first ?? ""
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let code = Int(parts[1]) else { return nil }
        let body = Data(reply[headEnd.upperBound...])
        if let expected = expectedBodyLength {
            guard body.count >= expected else { return nil }
            return (code, Data(body.prefix(expected)))
        }
        return (code, body)
    }
}
#endif
