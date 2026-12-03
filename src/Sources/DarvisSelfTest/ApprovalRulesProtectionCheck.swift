import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func approvalRulesProtectionCheck(in parent: URL? = nil) async throws {
        let root = (parent ?? FileManager.default.temporaryDirectory).appendingPathComponent("darvis-rules-protection-\(UUID().uuidString)")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }

        let saved = root.appendingPathComponent("saved")
        let rules = try ApprovalRules(directory: saved)
        try await rules.addManual(kind: .fileChange, command: nil, folder: project)
        let file = saved.appendingPathComponent("approval-rules.json")
        let protection = dataProtectionClass(file)
        let hasClasses = protection.map { $0 != 0 } ?? false
        if hasClasses {
            try require(protection == ProtectedFile.untilFirstUnlock,
                        "saved approval-rules.json has protection class C (3), got \(protection!)")
        } else {
            print("SKIP: this volume has no data protection classes")
        }
        var info = stat()
        try require(lstat(file.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "saved approval-rules.json stays 0600")

        let old = root.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let oldFile = old.appendingPathComponent("approval-rules.json")
        let contents = try Data(contentsOf: file)
        try ProtectedFile.replace(oldFile, with: contents, protectionClass: ProtectedFile.completeUnlessOpen)
        if hasClasses { try require(dataProtectionClass(oldFile) == ProtectedFile.completeUnlessOpen, "fixture starts at class B (2)") }
        let probe = open(oldFile.path, O_RDONLY | O_CLOEXEC)
        if probe < 0 && errno == EPERM {
            print("SKIP: the Mac is locked, so the class B fixture cannot be reopened; the upgrade on load is checked unlocked")
            print("APPROVAL_RULES_PROTECTION_OK")
            return
        }
        if probe >= 0 { close(probe) }
        let inodeBefore = inode(oldFile)
        let loaded = try ApprovalRules(directory: old)
        try require(await loaded.all().count == 1, "old file's rule loads")
        if hasClasses {
            let upgraded = dataProtectionClass(oldFile)
            try require(upgraded == ProtectedFile.untilFirstUnlock,
                        "old approval-rules.json is class C (3) after one load, got \(upgraded.map(String.init) ?? "none")")
        }
        try require(inode(oldFile) == inodeBefore && (try Data(contentsOf: oldFile)) == contents,
                    hasClasses ? "class changed in place, contents unchanged" : "old file left in place, contents unchanged")
        print("APPROVAL_RULES_PROTECTION_OK")
    }

    private static func inode(_ file: URL) -> UInt64? {
        var info = stat()
        return lstat(file.path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    private static func dataProtectionClass(_ file: URL) -> Int32? {
        var list = attrlist(bitmapcount: UInt16(ATTR_BIT_MAP_COUNT), reserved: 0,
                            commonattr: attrgroup_t(bitPattern: ATTR_CMN_DATA_PROTECT_FLAGS), volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0)
        var buffer = [UInt32](repeating: 0, count: 2)
        guard getattrlist(file.path, &list, &buffer, MemoryLayout<UInt32>.size * 2, 0) == 0 else { return nil }
        return Int32(buffer[1] & 0x1f)
    }
}
