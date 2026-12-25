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
        let hasClasses = try volumeHasDataProtection(root)
        if hasClasses {
            let protection = protectionClass(file)
            try require(protection == ProtectedFile.untilFirstUnlock,
                        "saved approval-rules.json has protection class C (3), got \(protection.map(String.init) ?? "none")")
        } else {
            print("SKIP: approval-rules-protection: volume has no data protection")
        }
        var info = stat()
        try require(lstat(file.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "saved approval-rules.json stays 0600")

        let old = root.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let oldFile = old.appendingPathComponent("approval-rules.json")
        let contents = try Data(contentsOf: file)
        try ProtectedFile.replace(oldFile, with: contents, protectionClass: ProtectedFile.completeUnlessOpen)
        if hasClasses { try require(protectionClass(oldFile) == ProtectedFile.completeUnlessOpen, "fixture starts at class B (2)") }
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
            let upgraded = protectionClass(oldFile)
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
}
