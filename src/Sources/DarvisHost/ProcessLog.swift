import Foundation
import DarvisCore
import Darwin

package enum OffPool {
    package static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: work()) }
        }
    }

    package static func runThrowing<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(with: Result { try work() }) }
        }
    }
}

extension FileHandle {
    package func availableDataOffPool() async -> Data { await OffPool.run { self.availableData } }
}

public final class ProcessLog: @unchecked Sendable {
    private static let lock = NSLock()
    private static let isoFormatter = ISO8601DateFormatter()
    private let directory: URL
    private let name: String
    public init(directory: URL = DarvisProfile.supportDirectory, name: String) {
        self.directory = directory.appendingPathComponent("logs", isDirectory: true)
        self.name = name
    }
    package static let lineLimit = 65_536
    @discardableResult
    package func capture(from handle: FileHandle) -> Int {
        var buffer = Data()
        var peak = 0
        var skipping = false
        var pending: [String] = []
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            peak = max(peak, buffer.count)
            pending.removeAll(keepingCapacity: true)
            var cursor = buffer.startIndex
            while cursor < buffer.endIndex {
                let slice = buffer[cursor...]
                let end = slice.firstIndex(of: 10)
                if skipping {
                    guard let end else { cursor = buffer.endIndex; break }
                    cursor = buffer.index(after: end)
                    skipping = false
                } else if let end, buffer.distance(from: cursor, to: end) <= Self.lineLimit {
                    pending.append(String(decoding: buffer[cursor..<end], as: UTF8.self))
                    cursor = buffer.index(after: end)
                } else if buffer.distance(from: cursor, to: buffer.endIndex) > Self.lineLimit {
                    let cut = buffer.index(cursor, offsetBy: Self.lineLimit)
                    pending.append(String(decoding: buffer[cursor..<cut], as: UTF8.self) + " [truncated]")
                    cursor = cut
                    skipping = true
                } else {
                    break
                }
            }
            if cursor == buffer.endIndex {
                buffer.removeAll(keepingCapacity: true)
            } else if cursor > buffer.startIndex {
                buffer = Data(buffer[cursor...])
            }
            if !pending.isEmpty { appendBatch(pending) }
        }
        if !buffer.isEmpty, !skipping { append(String(decoding: buffer, as: UTF8.self)) }
        return peak
    }
    @discardableResult
    package func captureOffPool(from handle: FileHandle) async -> Int { await OffPool.run { self.capture(from: handle) } }
    public func append(_ line: String) { appendBatch([line]) }
    private func appendBatch(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        Self.lock.lock(); defer { Self.lock.unlock() }
        do {
            let file = directory.appendingPathComponent("\(name).log")
            let old = directory.appendingPathComponent("\(name).1.log")
            let stamp = Self.isoFormatter.string(from: Date())
            var payload = Data()
            payload.reserveCapacity(lines.reduce(0) { $0 + $1.utf8.count + stamp.utf8.count + 4 })
            for line in lines {
                payload.append(contentsOf: "[\(stamp)] \(line)\n".utf8)
            }
            var info = stat()
            let currentSize = stat(file.path, &info) == 0 ? Int(info.st_size) : 0
            if currentSize + payload.count > 2_000_000 {
                guard rename(file.path, old.path) == 0 || errno == ENOENT else { return } // pattern-ok:
            }
            var descriptor = open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
            if descriptor < 0, errno == ENOENT {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                descriptor = open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
            }
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            _ = payload.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        } catch { }
    }
    public func lastLine() -> String? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("\(name).log")) else { return nil }
        let text = String(decoding: data.suffix(4096), as: UTF8.self)
        return text.split(separator: "\n").last.map { String($0.suffix(200)) }
    }
}
