import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func storeProtectionCheck() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-store-protection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("[\"store protection\"]".utf8)

        if getuid() != 0 {
            let reopening = root.appendingPathComponent("reopening.tmp")
            try payload.write(to: reopening, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: reopening.path)
            try require((try? FileHandle(forWritingTo: reopening)) == nil, "fixture refuses a second open, as a locked Mac does")
        }

        let sealed = root.appendingPathComponent("sealed.json")
        try ProtectedFile.replace(sealed, with: payload, permissions: 0, protectionClass: 3)
        try require(mode(sealed) == 0, "file written through its creating descriptor only")
        try require(chmod(sealed.path, 0o600) == 0 && (try Data(contentsOf: sealed)) == payload, "written bytes are complete")
        let longer = Data(repeating: 0x61, count: 3_000_000)
        try ProtectedFile.replace(sealed, with: longer, permissions: 0, protectionClass: 3)
        try require(chmod(sealed.path, 0o600) == 0 && (try Data(contentsOf: sealed)) == longer, "existing file is replaced whole")

        do {
            try ProtectedFile.replace(root.appendingPathComponent("missing/tasks.json"), with: payload)
            throw CheckError.failed("write into a missing directory accepted")
        } catch is POSIXError { print("PASS: failed write reports an error") }
        let blocked = root.appendingPathComponent("blocked.json")
        try FileManager.default.createDirectory(at: blocked.appendingPathComponent("child"), withIntermediateDirectories: true)
        do { try ProtectedFile.replace(blocked, with: payload); throw CheckError.failed("rename over a directory accepted") }
        catch is POSIXError {}
        try require(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasSuffix(".tmp") || $0 == "reopening.tmp" },
                    "failed write leaves no temporary file")

        try require(try recordThree(in: root.appendingPathComponent("sealed-store"), permissions: 0) == 0,
                    "TaskStore records requests into a file it cannot reopen")
        let directory = root.appendingPathComponent("store")
        let file = directory.appendingPathComponent("tasks.json")
        try require(try recordThree(in: directory, permissions: 0o600) == 0o600, "tasks.json is readable by the owner only")
        try require(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["tasks.json"], "TaskStore leaves no temporary file")
        if let protection = protectionClass(file), protection != 0 {
            try require(protection == ProtectedFile.completeUnlessOpen, "tasks.json keeps protection class B (complete unless open)")
        } else {
            print("SKIP: this volume has no data protection classes")
        }
        print("STORE_PROTECTION_OK")
    }

    static func sessionFileProtectionCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-session-file-\(UUID().uuidString)")
        let bin = root.appendingPathComponent("fake-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = bin.appendingPathComponent("claude")
        try fakeClaude.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let work = root.appendingPathComponent("claude-conversation", isDirectory: true)
        let file = root.appendingPathComponent("claude-conversation-sessions.json")
        var calls = 0
        func open() -> ClaudeConversation {
            ClaudeConversation(executable: script, tools: ConversationTools(), workingDirectory: work, timeout: .seconds(20),
                               logDirectory: root, persistsSessions: true)
        }
        func turn(_ conversation: ClaudeConversation, _ chain: UUID) async throws -> (session: String, resumed: Bool) {
            _ = try await conversation.turn(chain: chain, prompt: "안녕?", history: []) { _ in }
            let args = try String(contentsOf: bin.appendingPathComponent("argv-\(calls)"), encoding: .utf8).components(separatedBy: "\n")
            calls += 1
            for flag in ["--resume", "--session-id"] {
                if let at = args.firstIndex(of: flag), at + 1 < args.count { return (args[at + 1], flag == "--resume") }
            }
            throw CheckError.failed("the CLI got no session id")
        }
        func saved() throws -> [String: String] { try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file)) }

        let broken = Data("{".utf8)
        try broken.write(to: file)
        var conversation = open()
        let chain = UUID()
        let first = try await turn(conversation, chain)
        try require(try Data(contentsOf: file) == broken, "a sessions file that did not decode at launch is kept byte for byte")
        let second = try await turn(conversation, chain)
        try require(!first.resumed && second.resumed && second.session == first.session, "the chain uses its session in memory")
        print("PASS: sessions: an undecodable file is not written over")

        let old = UUID(), oldSession = UUID().uuidString.lowercased()
        let valid = try JSONEncoder().encode([old.uuidString: oldSession])
        if getuid() != 0 {
            try valid.write(to: file)
            try require(chmod(file.path, 0) == 0 && (try? Data(contentsOf: file)) == nil, "the mode-000 file cannot be read here")
            conversation = open()
            _ = try await turn(conversation, UUID())
            try require(mode(file) == 0, "an unreadable sessions file keeps its mode")
            try require(chmod(file.path, 0o600) == 0 && (try Data(contentsOf: file)) == valid, "an unreadable sessions file keeps its bytes")
            print("PASS: sessions: an unreadable file is not written over")
        } else {
            print("SKIP: sessions: root reads a mode-000 file")
        }

        try FileManager.default.removeItem(at: file)
        conversation = open()
        let fresh = UUID()
        let made = try await turn(conversation, fresh)
        try require(try saved() == [fresh.uuidString: made.session], "a missing sessions file is created with the new session")
        print("PASS: sessions: a missing file is saved")

        try valid.write(to: file)
        conversation = open()
        try broken.write(to: file)
        let later = UUID()
        let added = try await turn(conversation, later)
        try require(try saved() == [old.uuidString: oldSession, later.uuidString: added.session],
                    "a file damaged after a good load is replaced with the old entries plus the new one")
        print("PASS: sessions: a file damaged after a good load is saved from memory")
        print("SESSION_FILE_PROTECTION_OK")
    }

    private static func recordThree(in directory: URL, permissions: mode_t) throws -> mode_t? {
        let store = try TaskStore(directory: directory, permissions: permissions)
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<Int, Error> = .success(0)
        Task {
            do {
                for index in 0..<3 { _ = try await store.submit(.init(kind: .conversation, prompt: "잠금 중 요청 \(index)", target: "Darvis")) }
                outcome = .success(await store.all().count)
            } catch { outcome = .failure(error) }
            semaphore.signal()
        }
        semaphore.wait()
        guard try outcome.get() == 3 else { throw CheckError.failed("TaskStore lost a request") }
        return mode(directory.appendingPathComponent("tasks.json"))
    }

    private static func mode(_ file: URL) -> mode_t? {
        var info = stat()
        return lstat(file.path, &info) == 0 ? info.st_mode & 0o777 : nil
    }

    static func protectionClass(_ file: URL) -> Int32? {
        var list = attrlist(bitmapcount: UInt16(ATTR_BIT_MAP_COUNT), reserved: 0,
                            commonattr: attrgroup_t(bitPattern: ATTR_CMN_DATA_PROTECT_FLAGS), volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0)
        var buffer = [UInt32](repeating: 0, count: 2)
        guard getattrlist(file.path, &list, &buffer, MemoryLayout<UInt32>.size * 2, 0) == 0 else { return nil }
        return Int32(buffer[1] & 0x1f)
    }
}
