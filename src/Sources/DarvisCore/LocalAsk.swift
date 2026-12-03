import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum LocalAsk {
    public enum Call: Codable, Sendable, Equatable {
        case ask(String)
        case status(UUID)
    }

    public struct Reply: Codable, Sendable, Equatable {
        public var id: UUID?
        public var status: TaskStatus?
        public var result: String?
        public var error: String?
        public init(id: UUID? = nil, status: TaskStatus? = nil, result: String? = nil, error: String? = nil) {
            self.id = id; self.status = status; self.result = result; self.error = error
        }
    }

    public enum Outcome: Int32, Sendable {
        case done = 0
        case failed = 1
        case usage = 2
        case waitingOnPerson = 3
        case timedOut = 4
        case unreachable = 5
        case incompatible = 6
        case busy = 7
    }

    public static let maxAskBytes = 3_000
    public static let maxFrameBytes = 64 * 1024
    public static let maxReplyBytes = 1024 * 1024

    public static func socketPath(support: URL = DarvisProfile.supportDirectory) -> String {
        support.appendingPathComponent("run", isDirectory: true).appendingPathComponent("darvis.sock").path
    }

    public typealias Transport = @Sendable (Data) async throws -> Data

    public enum TransportError: Error, Equatable, Sendable {
        case notRunning
        case busy
        case timeout
        case closed
        case badPath
    }

    public static func frame(_ data: Data) -> Data {
        var length = UInt32(data.count).bigEndian
        return Data(bytes: &length, count: 4) + data
    }

    public static func readFrame(_ descriptor: Int32, max: Int = maxFrameBytes) -> Data? {
        var timedOut = false
        return readFrame(descriptor, max: max, timedOut: &timedOut)
    }

    static func readFrame(_ descriptor: Int32, max: Int, timedOut: inout Bool) -> Data? {
        guard let head = readExactly(descriptor, 4, timedOut: &timedOut) else { return nil }
        let length = head.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard length <= max else { return nil }
        return length == 0 ? Data() : readExactly(descriptor, length, timedOut: &timedOut)
    }

    public static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    static func readExactly(_ descriptor: Int32, _ count: Int, timedOut: inout Bool) -> Data? {
        var data = Data(count: count)
        var offset = 0
        var gaveUp = false
        let complete = data.withUnsafeMutableBytes { buffer -> Bool in
            while offset < count {
                let got = read(descriptor, buffer.baseAddress! + offset, count - offset)
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { gaveUp = got < 0 && (errno == EAGAIN || errno == EWOULDBLOCK); return false }
                offset += got
            }
            return true
        }
        timedOut = gaveUp
        return complete ? data : nil
    }

    @discardableResult public static func noSigpipe(_ descriptor: Int32) -> Bool {
        var on: Int32 = 1
        return setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    public static func setTimeouts(_ descriptor: Int32, seconds: Int) {
        var limit = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    package static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    public static func socketTransport(path: String, seconds: Int = 10) -> Transport {
        { payload in
            try await Task.detached {
                guard var address = address(path) else { throw TransportError.badPath }
                let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
                guard descriptor >= 0 else { throw TransportError.notRunning }
                defer { close(descriptor) }
                setTimeouts(descriptor, seconds: seconds)
                guard noSigpipe(descriptor) else { throw TransportError.notRunning }
                let connected = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
                }
                guard connected == 0 else { throw errno == EAGAIN ? TransportError.busy : TransportError.notRunning }
                guard writeAll(descriptor, frame(payload)) else { throw TransportError.closed }
                var timedOut = false
                guard let reply = readFrame(descriptor, max: maxReplyBytes, timedOut: &timedOut) else {
                    throw timedOut ? TransportError.timeout : TransportError.closed
                }
                return reply
            }.value
        }
    }
}
