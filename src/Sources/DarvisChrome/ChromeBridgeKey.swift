import Foundation
import CoreFoundation
import CryptoKit
import Darwin
import DarvisCore

public struct ChromeBridgeKey: Sendable {
    private let key: SymmetricKey

    static let magic = Data("DCB1".utf8)
    private static let requestLabel = Data("darvis chrome request".utf8)
    private static let replyLabel = Data("darvis chrome reply".utf8)
    static let fileName = "bridge.key"
    package static let window: TimeInterval = 20
    package static let requestLimit = 16_000 + 4 + 8 + 28
    package static let replyLimit = 256_000

    private init(key: SymmetricKey) { self.key = key }

    package static func random() -> ChromeBridgeKey { ChromeBridgeKey(key: SymmetricKey(size: .bits256)) }

    public static let current = random()

    public static var folder: URL { DarvisProfile.folder("Chrome", override: "DARVIS_CHROME_KEY_DIR") }

    public func publish(to folder: URL = ChromeBridgeKey.folder) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let text = Data(key.withUnsafeBytes { Data($0) }.hex.utf8)
        do {
            try ProtectedFile.replace(folder.appendingPathComponent(Self.fileName), with: text, protectionClass: ProtectedFile.untilFirstUnlock)
        } catch { throw NSError(domain: "DarvisChrome", code: 5) }
    }

    public static func load(from folder: URL = ChromeBridgeKey.folder) -> ChromeBridgeKey? {
        let descriptor = open(folder.appendingPathComponent(fileName).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_size == 64 else { return nil }
        var text = [UInt8](repeating: 0, count: 64)
        guard read(descriptor, &text, 64) == 64 else { return nil }
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
            default: return nil
            }
        }
        var raw = [UInt8]()
        for index in stride(from: 0, to: 64, by: 2) {
            guard let high = nibble(text[index]), let low = nibble(text[index + 1]) else { return nil }
            raw.append(high << 4 | low)
        }
        return ChromeBridgeKey(key: SymmetricKey(data: raw))
    }

    package func sealRequest(_ body: Data, now: Date = Date()) throws -> (message: Data, tag: Data) {
        var milliseconds = UInt64(max(0, now.timeIntervalSince1970 * 1000)).bigEndian
        let time = withUnsafeBytes(of: &milliseconds) { Data($0) }
        let box = try ChaChaPoly.seal(body, using: key, authenticating: Self.requestLabel + time)
        return (Self.magic + time + box.combined, box.tag)
    }

    package func openRequest(_ message: Data, now: Date = Date()) -> (body: Data, tag: Data, sent: Date)? {
        let message = Data(message)
        guard message.count > 4 + 8 + 28, message.count <= Self.requestLimit, message.prefix(4) == Self.magic else { return nil }
        let time = message.subdata(in: 4..<12)
        let milliseconds = time.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let sent = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        guard abs(sent.timeIntervalSince(now)) <= Self.window,
              let box = try? ChaChaPoly.SealedBox(combined: message.subdata(in: 12..<message.count)),
              let body = try? ChaChaPoly.open(box, using: key, authenticating: Self.requestLabel + time) else { return nil }
        return (body, box.tag, sent)
    }

    package func sealReply(_ body: Data, to tag: Data) throws -> Data {
        let box = try ChaChaPoly.seal(body, using: key, authenticating: Self.replyLabel + tag)
        return Self.magic + box.combined
    }

    package func openReply(_ message: Data, to tag: Data) -> Data? {
        let message = Data(message)
        guard message.count > 4 + 28, message.count <= Self.replyLimit + 4 + 28, message.prefix(4) == Self.magic,
              let box = try? ChaChaPoly.SealedBox(combined: message.subdata(in: 4..<message.count)),
              let body = try? ChaChaPoly.open(box, using: key, authenticating: Self.replyLabel + tag),
              body.count <= Self.replyLimit else { return nil }
        return body
    }

    package func exchange(_ port: CFMessagePort, body: Data, sendTimeout: CFTimeInterval, receiveTimeout: CFTimeInterval) -> Data? {
        guard body.count <= 16_000, let sealed = try? sealRequest(body) else { return nil }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(port, 1, sealed.message as CFData, sendTimeout, receiveTimeout,
                                              CFRunLoopMode.defaultMode.rawValue, &reply)
        guard status == kCFMessagePortSuccess, let response = reply?.takeRetainedValue() else { return nil }
        return openReply(response as Data, to: sealed.tag)
    }
}
