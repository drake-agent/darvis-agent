import Foundation
import DarvisCore
import Darwin

public enum ChromeRegistration {
    public static let hostName = "app.darvis.chrome"
    public static let hostDescription = "Darvis selected Chrome tab reader"
    public static let defaultExtensionName = "Darvis · 이 탭 연결"

    public static var chromeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
    }
    public static var manifestURL: URL {
        chromeDirectory.appendingPathComponent("NativeMessagingHosts/\(hostName).json")
    }
    public static var backupDirectory: URL {
        DarvisProfile.supportDirectory
            .appendingPathComponent("chrome-registration-backups", isDirectory: true)
    }

    public static func isValidExtensionID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "p") }
    }

    public static func manifest(bridgePath: String, extensionID: String) -> [String: Any] {
        ["name": hostName, "description": hostDescription, "path": bridgePath, "type": "stdio",
         "allowed_origins": ["chrome-extension://\(extensionID)/"]]
    }

    public static func manifestData(bridgePath: String, extensionID: String) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: manifest(bridgePath: bridgePath, extensionID: extensionID),
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }

    public static func isSameRegistration(existing: Data, bridgePath: String, extensionID: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else { return false }
        return NSDictionary(dictionary: object).isEqual(to: manifest(bridgePath: bridgePath, extensionID: extensionID))
    }

    public static func registeredIDs(in data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let origins = object["allowed_origins"] as? [String] else { return [] }
        return origins.compactMap { origin in
            guard origin.hasPrefix("chrome-extension://"), origin.hasSuffix("/") else { return nil }
            let id = String(origin.dropFirst("chrome-extension://".count).dropLast())
            return isValidExtensionID(id) ? id : nil
        }
    }

    public static func backupName(date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return formatter.string(from: date) + ".json"
    }

    public struct Detection: Equatable, Sendable {
        public enum Match: Equatable, Sendable { case path, name }
        public var id: String
        public var match: Match
        public init(id: String, match: Match) { self.id = id; self.match = match }
    }

    public static func detectExtensionID(preferences: [Data], bundledFolder: URL?, bundledName: String?,
                                         preferredIDs: [String] = [],
                                         manifestName: (URL) -> String? = Self.manifestName(in:)) -> Detection? {
        let target = bundledFolder.map(canonical)
        let name = bundledName ?? defaultExtensionName
        var byPath: [String] = []
        var byName: [String] = []
        for data in preferences {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let extensions = root["extensions"] as? [String: Any],
                  let settings = extensions["settings"] as? [String: Any] else { continue }
            for id in settings.keys.sorted() where isValidExtensionID(id) {
                guard let entry = settings[id] as? [String: Any], let path = entry["path"] as? String,
                      path.hasPrefix("/") else { continue }
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                if let target, canonical(folder) == target { byPath.append(id) }
                else if manifestName(folder) == name { byName.append(id) }
            }
        }
        func pick(_ ids: [String]) -> String? { ids.first { preferredIDs.contains($0) } ?? ids.first }
        if let id = pick(byPath) { return Detection(id: id, match: .path) }
        if let id = pick(byName) { return Detection(id: id, match: .name) }
        return nil
    }

    public static func preferenceFiles(chromeDirectory: URL = chromeDirectory) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: chromeDirectory.path)) ?? []
        let profiles = names.filter { $0 == "Default" || $0.hasPrefix("Profile ") }
            .sorted { ($0 == "Default" ? "" : $0).localizedStandardCompare($1 == "Default" ? "" : $1) == .orderedAscending }
        return profiles.flatMap { profile in
            ["Secure Preferences", "Preferences"].map { chromeDirectory.appendingPathComponent(profile).appendingPathComponent($0) }
        }
    }

    public static func detectExtensionID(chromeDirectory: URL = chromeDirectory, bundledFolder: URL?,
                                         preferredIDs: [String] = []) -> Detection? {
        let data = preferenceFiles(chromeDirectory: chromeDirectory).compactMap { try? Data(contentsOf: $0) }
        let name = bundledFolder.flatMap(manifestName(in:))
        return detectExtensionID(preferences: data, bundledFolder: bundledFolder, bundledName: name, preferredIDs: preferredIDs)
    }

    public static func manifestName(in folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["name"] as? String
    }

    static func canonical(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    public enum Outcome: Equatable, Sendable {
        case alreadyRegistered
        case registered(backup: URL?)
    }

    public enum Failure: Error, Equatable, Sendable {
        case invalidExtensionID, symlink, verifyFailed
        case otherApp(String)
    }

    public static func registeredBridgePath(in data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["path"] as? String
    }

    public static func register(extensionID: String, bridgePath: String, destination: URL = manifestURL,
                                backupDirectory: URL = backupDirectory, now: Date = Date(),
                                keepOtherApp: Bool = DarvisProfile.isGuest) throws -> Outcome {
        guard isValidExtensionID(extensionID) else { throw Failure.invalidExtensionID }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var info = stat()
        let exists = lstat(destination.path, &info) == 0
        if exists && (info.st_mode & S_IFMT) == S_IFLNK { throw Failure.symlink }
        var backup: URL?
        if exists {
            let existing = try Data(contentsOf: destination)
            if isSameRegistration(existing: existing, bridgePath: bridgePath, extensionID: extensionID) { return .alreadyRegistered }
            if keepOtherApp, let other = registeredBridgePath(in: existing), other != bridgePath { throw Failure.otherApp(other) }
            try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            var target = backupDirectory.appendingPathComponent(backupName(date: now))
            var suffix = 2
            while fileManager.fileExists(atPath: target.path) {
                target = backupDirectory.appendingPathComponent(backupName(date: now).replacingOccurrences(of: ".json", with: "-\(suffix).json"))
                suffix += 1
            }
            try existing.write(to: target, options: .withoutOverwriting)
            backup = target
        }
        try ProtectedFile.replace(destination, with: manifestData(bridgePath: bridgePath, extensionID: extensionID),
                                  protectionClass: ProtectedFile.untilFirstUnlock)
        guard let written = try? Data(contentsOf: destination),
              isSameRegistration(existing: written, bridgePath: bridgePath, extensionID: extensionID) else { throw Failure.verifyFailed }
        return .registered(backup: backup)
    }
}

public enum AsideSetup: Equatable, Sendable {
    case ready, cliMissing, appMissing, bothMissing

    public static let appBundleID = "at.studio.AsideBrowser"
    public static let docsURL = URL(string: "https://docs.aside.com/help/developers")!
    public static var cliURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aside/cli/Aside CLI.app/Contents/MacOS/aside")
    }

    public init(app: Bool, cli: Bool) {
        switch (app, cli) {
        case (true, true): self = .ready
        case (true, false): self = .cliMissing
        case (false, true): self = .appMissing
        case (false, false): self = .bothMissing
        }
    }

    public var detail: String {
        switch self {
        case .ready: "Aside와 CLI가 준비돼 있어요. Aside에 로그인하고 창을 하나 열어 두세요."
        case .cliMissing: "Aside 앱은 있어요. CLI가 아직 없어요."
        case .appMissing: "Aside CLI는 있지만 Aside 앱이 없어요."
        case .bothMissing: "Aside와 Aside CLI가 이 Mac에 없어요. 검색 비교는 쓸 수 없어요."
        }
    }
}
