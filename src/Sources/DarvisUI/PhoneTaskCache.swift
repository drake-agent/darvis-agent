import Foundation
import DarvisCore

package struct PhoneTaskCache: Sendable {
    package let fileURL: URL

    package init(base: URL = DarvisProfile.supportDirectory, computer: UUID) {
        let dir = base.appendingPathComponent("task-cache", isDirectory: true)
        self.fileURL = dir.appendingPathComponent("\(computer.uuidString).json")
    }

    package func load() -> [TaskRecord]? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode([TaskRecord].self, from: data)
    }

    package func save(_ records: [TaskRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        let dir = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: Self.protection)
            excludeFromBackup(dir)
            #if os(iOS)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: fileURL, options: .atomic)
            #endif
            excludeFromBackup(fileURL)
        } catch {}
    }

    package func remove() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    private static var protection: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.complete]
        #else
        nil
        #endif
    }
}
