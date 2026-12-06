import Foundation

public enum ScratchDefaults {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var folderReady = false
    public static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("darvis-scratch-defaults-\(UUID().uuidString)", isDirectory: true)

    public static func suite(_ name: String) -> UserDefaults? {
        UserDefaults(suiteName: path(name))
    }

    public static func path(_ name: String) -> String {
        if name.hasPrefix(folder.path + "/") { return name }
        lock.lock()
        if !folderReady {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            atexit { try? FileManager.default.removeItem(at: ScratchDefaults.folder) }
            folderReady = true
        }
        lock.unlock()
        return folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_")).path
    }

    public static func file(_ name: String) -> URL { URL(fileURLWithPath: path(name) + ".plist") }

    public static func discard(_ name: String) {
        try? FileManager.default.removeItem(at: file(name))
    }
}
