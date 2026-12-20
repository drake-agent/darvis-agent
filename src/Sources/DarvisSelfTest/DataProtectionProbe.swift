import Foundation
import Darwin
import DarvisCore

extension SelfTest {
    /// Whether the volume holding `folder` supports data protection classes (statfs `MNT_CPROTECT`, the `protect`
    /// mount flag every Mac's internal data volume has). The answer is checked against what the volume actually
    /// does: a probe file must take class B where the flag is set and be refused where it is not, so a wrong
    /// probe fails the check instead of silently skipping it.
    static func volumeHasDataProtection(_ folder: URL) throws -> Bool {
        var volume = statfs()
        try require(statfs(folder.path, &volume) == 0, "data protection probe reads the volume flags")
        let flagged = volume.f_flags & UInt32(MNT_CPROTECT) != 0

        let probe = folder.appendingPathComponent(".darvis-protection-probe-\(UUID().uuidString)").path
        let descriptor = open(probe, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        try require(descriptor >= 0, "data protection probe creates its file")
        defer { close(descriptor); unlink(probe) }
        let set = fcntl(descriptor, F_SETPROTECTIONCLASS, ProtectedFile.completeUnlessOpen) == 0
        let setError = errno
        let taken = set && fcntl(descriptor, F_GETPROTECTIONCLASS) == ProtectedFile.completeUnlessOpen
        if flagged {
            try require(taken, "volume flagged for data protection takes class B on a new file")
        } else {
            try require(!set && (setError == EINVAL || setError == ENOTSUP),
                        "volume without the data protection flag refuses a class (errno \(set ? 0 : setError))")
        }
        return flagged
    }
}
