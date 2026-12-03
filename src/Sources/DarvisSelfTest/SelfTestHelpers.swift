import Foundation
import Darwin
import DarvisCore

func unwrapOrFail<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    return value
}

func awaitEvent<T>(seconds: Double, _ awaited: String, _ check: () async throws -> T?) async throws -> T {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
        if let value = try await check() { return value }
        guard Date() < deadline else { throw CheckError.failed("waited \(Int(seconds)) s for \(awaited)") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    @discardableResult func mutate<T>(_ change: (inout Value) -> T) -> T { lock.withLock { change(&stored) } }
}

final class LockedState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    @discardableResult func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T { try lock.withLock { try body(&value) } }
}

final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func set(_ value: Value) { lock.withLock { stored = value } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}

private func bindLoopback(_ port: UInt16) -> (fd: Int32, port: UInt16)? {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = port.bigEndian
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) } }
    let named = bound == 0
        ? withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &length) } }
        : -1
    let got = UInt16(bigEndian: address.sin_port)
    guard named == 0, got > 0 else { Darwin.close(fd); return nil }
    return (fd, got)
}

func freeLoopbackPort() throws -> UInt16 {
    guard let socket = bindLoopback(0) else { throw CheckError.failed("free port: no 127.0.0.1 socket") }
    Darwin.close(socket.fd)
    return socket.port
}

func freeLoopbackPortPair() throws -> UInt16 {
    for _ in 0..<50 {
        guard let first = bindLoopback(UInt16.random(in: 20000..<49000)) else { continue }
        defer { Darwin.close(first.fd) }
        guard let second = bindLoopback(first.port + 1) else { continue }
        Darwin.close(second.fd)
        return first.port
    }
    throw CheckError.failed("free port pair: none found in 50 tries")
}

func startOnFreePort(_ listener: PairedListener, name: String,
                     handler: @escaping @Sendable (Data) async throws -> Data) async throws -> PairingEndpoint {
    var attempt = 0
    while true {
        attempt += 1
        let endpoint = try PairingEndpoint.generate(host: "127.0.0.1", port: try freeLoopbackPort(), name: name)
        do {
            try await listener.start(endpoint: endpoint, bindHost: endpoint.host, handler: handler)
            return endpoint
        } catch {
            if error is CancellationError || attempt >= 2 { throw error }
            print("RETRY: \(name) listener did not start on port \(endpoint.port); trying a new free port")
        }
    }
}
