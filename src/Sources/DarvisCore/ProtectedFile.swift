import Foundation
import Darwin

public enum ProtectedFile {
    public static let completeUnlessOpen: Int32 = 2
    public static let untilFirstUnlock: Int32 = 3

    public static func replace(_ file: URL, with data: Data, permissions: mode_t = 0o600,
                               protectionClass: Int32 = completeUnlessOpen) throws {
        let name = file.deletingPathExtension().lastPathComponent
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".\(name)-\(UUID().uuidString).tmp").path
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failure() }
        do {
            guard fchmod(descriptor, 0o600) == 0 else { throw failure() }
            // A volume without data protection (a disk image, an external or VM disk) answers EINVAL, some ENOTSUP.
            guard fcntl(descriptor, F_SETPROTECTIONCLASS, protectionClass) == 0 || errno == ENOTSUP || errno == EINVAL else {
                throw failure()
            }
            guard PrivateFile.writeAll(data, to: descriptor) else { throw failure() }
            guard fsync(descriptor) == 0 else { throw failure() }
            guard permissions == 0o600 || fchmod(descriptor, permissions) == 0 else { throw failure() }
        } catch {
            close(descriptor)
            unlink(temporary)
            throw error
        }
        guard close(descriptor) == 0 else { let error = failure(); unlink(temporary); throw error }
        guard rename(temporary, file.path) == 0 else { let error = failure(); unlink(temporary); throw error }
    }

    private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

public enum PrivateFile {
    public static func create(_ name: String, in folder: Int32 = AT_FDCWD) -> Int32 {
        openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    }

    public static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }
}

public enum StoreFileRead {
    case missing
    case read(Data)
    case unreadable

    public static func read(_ file: URL) -> StoreFileRead {
        if let data = try? Data(contentsOf: file) { return .read(data) }
        var info = stat()
        return lstat(file.path, &info) != 0 && errno == ENOENT ? .missing : .unreadable
    }
}
