import Foundation
import DarvisCore
import Darwin

public actor ConversationMemory {
    public struct Fact: Codable, Sendable, Equatable {
        public let id: UUID
        public let text: String
        public let createdAt: Date
        public let estateID: String?
        public init(id: UUID, text: String, createdAt: Date, estateID: String? = nil) {
            self.id = id; self.text = text; self.createdAt = createdAt; self.estateID = estateID
        }
    }

    public struct EstateFact: Sendable, Equatable {
        public let id: String
        public let text: String
        public let since: Date?
        public init(id: String, text: String, since: Date?) { self.id = id; self.text = text; self.since = since }
    }

    public struct SyncResult: Sendable, Equatable {
        public let added: [Fact], removed: [Fact], skipped: Int
        public var changed: Bool { !added.isEmpty || !removed.isEmpty }
    }

    public static let hotSetLimit = 10

    public struct Snapshot: Sendable {
        public let version: Int
        public let facts: [Fact]
    }

    public enum RememberResult: Sendable { case stored(Fact), existing(Fact) }

    private struct FileContent: Codable {
        var version: Int
        var facts: [Fact]
        var forgottenEstate: [String]?
        static let keys: Set<String> = ["version", "facts", "forgottenEstate"]
        static let factKeys: Set<String> = ["id", "text", "createdAt", "estateID"]
    }

    private enum Loaded {
        case missing
        case accepted(FileContent)
        case rejected(bytes: Data, usable: FileContent?)
        case unreadable
    }

    private let file: URL
    private let log: ProcessLog
    private var content: FileContent
    private var unkept: Data?
    private var unreadable = false

    public static var defaultDirectory: URL {
        DarvisProfile.overrideFolder("DARVIS_MEMORY_DIRECTORY") ?? DarvisProfile.supportDirectory
    }

    public init(directory: URL = ConversationMemory.defaultDirectory) {
        file = directory.appendingPathComponent("memory.json")
        log = ProcessLog(directory: directory, name: "memory")
        content = FileContent(version: 0, facts: [])
        switch Self.read(file) {
        case .missing: log.append("memory.json 없음: 빈 기억으로 시작합니다.")
        case .accepted(let decoded): content = decoded
        case .unreadable:
            unreadable = true
            log.append("memory.json을 읽지 못했어요: 빈 기억으로 시작하고, 읽을 수 있을 때까지 저장하지 않습니다.")
        case .rejected(let bytes, let usable):
            if let usable { content = usable }
            unkept = bytes
            log.append(usable == nil ? "memory.json 손상: 빈 기억으로 시작합니다." : "memory.json에 이 버전이 모르는 내용이 있어요.")
            do { try keepUnkept() } catch { log.append("memory.json 원본을 보관하지 못했어요: 보관할 때까지 저장하지 않습니다.") }
        }
    }

    private static func read(_ file: URL) -> Loaded {
        let data: Data
        switch StoreFileRead.read(file) {
        case .missing: return .missing
        case .unreadable: return .unreadable
        case .read(let bytes): data = bytes
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(FileContent.self, from: data),
              decoded.version >= 0, decoded.facts.count <= 80,
              decoded.facts.allSatisfy({ $0.text.count <= 200 && $0.text.rangeOfCharacter(from: .controlCharacters) == nil }),
              decoded.facts.reduce(0, { $0 + $1.text.utf8.count }) <= 8_000 else { return .rejected(bytes: data, usable: nil) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: FileContent.keys),
              (object["facts"] as? [[String: Any]] ?? []).allSatisfy({ Set($0.keys).isSubset(of: FileContent.factKeys) }) else {
            return .rejected(bytes: data, usable: decoded)
        }
        return .accepted(decoded)
    }

    public func reload() {
        switch Self.read(file) {
        case .accepted(let decoded): content = decoded; unkept = nil; unreadable = false
        case .rejected(let bytes, let usable):
            if let usable { content = usable }
            unkept = bytes
            unreadable = false
        case .unreadable: unreadable = true
        case .missing: break
        }
    }

    private func keepUnkept() throws {
        guard let bytes = unkept else { return }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let digest = String(bytes.sha256Hex.prefix(12))
        for attempt in 0..<20 {
            let copy = folder.appendingPathComponent("memory.damaged-\(digest)\(attempt == 0 ? "" : "-\(attempt)").json")
            if FileManager.default.fileExists(atPath: copy.path) {
                if (try? Data(contentsOf: copy)) == bytes { unkept = nil; return }
                continue
            }
            try Self.writeExclusive(bytes, to: copy)
            unkept = nil
            log.append("memory.json 원본을 \(copy.lastPathComponent)에 보관했어요.")
            return
        }
        throw DarvisError.transport("손상된 기억 파일을 보관하지 못했어요.") // copy:prompt
    }

    private static func writeExclusive(_ data: Data, to file: URL) throws {
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            guard fchmod(descriptor, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    offset += written
                }
            }
            guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            close(descriptor); unlink(file.path); throw error
        }
        guard close(descriptor) == 0 else { unlink(file.path); throw POSIXError(.EIO) }
    }

    public func forget(id: UUID) throws -> Fact? {
        guard let fact = content.facts.first(where: { $0.id == id }) else { return nil }
        var next = content
        next.facts.removeAll { $0.id == id }
        if let estateID = fact.estateID { next.forgottenEstate = Array(Set((next.forgottenEstate ?? []) + [estateID])).sorted() }
        next.version += 1
        try persist(next)
        content = next
        return fact
    }

    public func snapshot() -> Snapshot { Snapshot(version: content.version, facts: content.facts) }

    public func remember(_ text: String) throws -> RememberResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { throw DarvisError.invalidRequest }
        guard !SecretText.containsCredentials(trimmed) else {
            throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용은 저장하지 않아요.") // copy:prompt
        }
        if let fact = content.facts.first(where: { $0.text.caseInsensitiveCompare(trimmed) == .orderedSame }) { return .existing(fact) }
        guard trimmed.count <= 200 else {
            throw DarvisError.unsupported("기억은 200자까지만 저장할 수 있어요. 짧게 줄여서 다시 저장하세요.") // copy:prompt
        }
        guard content.facts.count < 80,
              content.facts.reduce(trimmed.utf8.count, { $0 + $1.text.utf8.count }) <= 8_000 else {
            throw DarvisError.unsupported("기억 한도에 도달했어요. 무엇을 잊을지 사용자에게 물어봐 주세요.") // copy:prompt
        }
        let fact = Fact(id: UUID(), text: trimmed, createdAt: Date())
        var next = content
        next.facts.append(fact)
        next.version += 1
        try persist(next)
        content = next
        return .stored(fact)
    }

    public func forget(_ query: String) throws -> [Fact] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DarvisError.invalidRequest }
        let removed = content.facts.filter { $0.text.localizedCaseInsensitiveContains(trimmed) }
        guard !removed.isEmpty else { return [] }
        var next = content
        next.facts.removeAll { $0.text.localizedCaseInsensitiveContains(trimmed) }
        let tombstones = removed.compactMap(\.estateID)
        if !tombstones.isEmpty { next.forgottenEstate = Array(Set((next.forgottenEstate ?? []) + tombstones)).sorted() }
        next.version += 1
        try persist(next)
        content = next
        return removed
    }

    public func syncEstate(_ incoming: [EstateFact]) throws -> SyncResult {
        var next = content
        let forgotten = Set(next.forgottenEstate ?? [])
        let wanted = incoming.filter { fact in
            let text = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !fact.id.isEmpty && !text.isEmpty && text.count <= 200 && text.rangeOfCharacter(from: .controlCharacters) == nil
                && !SecretText.containsCredentials(text) && !forgotten.contains(fact.id)
        }.prefix(Self.hotSetLimit)
        let wantedIDs = Set(wanted.map(\.id))
        var removed: [Fact] = []
        next.facts.removeAll { fact in
            guard let estateID = fact.estateID else { return false }
            let stale = !wantedIDs.contains(estateID) || wanted.contains { $0.id == estateID && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) != fact.text }
            if stale { removed.append(fact) }
            return stale
        }
        var added: [Fact] = []
        var skipped = 0
        for fact in wanted {
            let text = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if next.facts.contains(where: { $0.estateID == fact.id || $0.text.caseInsensitiveCompare(text) == .orderedSame }) { continue }
            guard next.facts.count < 80, next.facts.reduce(text.utf8.count, { $0 + $1.text.utf8.count }) <= 8_000 else { skipped += 1; continue }
            let stored = Fact(id: UUID(), text: text, createdAt: fact.since ?? Date(), estateID: fact.id)
            next.facts.append(stored)
            added.append(stored)
        }
        let stillSent = Set(incoming.map(\.id))
        next.forgottenEstate = (next.forgottenEstate ?? []).filter(stillSent.contains)
        if next.forgottenEstate?.isEmpty == true { next.forgottenEstate = nil }
        let result = SyncResult(added: added, removed: removed, skipped: skipped)
        if result.changed || next.forgottenEstate != content.forgottenEstate {
            next.version += result.changed ? 1 : 0
            try persist(next)
            content = next
        }
        return result
    }

    private func persist(_ next: FileContent) throws {
        guard !unreadable else { throw DarvisError.transport("기억 파일을 읽지 못해 저장하지 않았어요.") } // copy:prompt
        try keepUnkept()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try Self.writeProtected(try encoder.encode(next), to: file)
    }

    package static func writeProtected(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
    }
}
