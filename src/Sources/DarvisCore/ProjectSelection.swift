import Foundation

public enum ProjectSelection {
    private static let key = "darvis.project.selectedPath"

    public static func restore(defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: key), !path.isEmpty else { return nil }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else { return nil }
        let selected = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = selected.resolvingSymlinksInPath().standardizedFileURL
        guard selected.path == resolved.path else { return nil }
        return resolved
    }

    public static func save(_ directory: URL, defaults: UserDefaults = .standard) {
        defaults.set(directory.resolvingSymlinksInPath().standardizedFileURL.path, forKey: key)
    }
}
