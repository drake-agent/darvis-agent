import Foundation
import DarvisHost

extension SelfTest {
    static func chromeConnectCheck() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("darvis-chrome-connect-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let goodID = String(repeating: "a", count: 31) + "p"
        try require(ChromeRegistration.isValidExtensionID("nhipfbdgiikjlapcdeeamegggdpcepde"), "real-shaped ID is valid")
        try require(ChromeRegistration.isValidExtensionID(goodID), "a–p 32 letters valid")
        for bad in ["", "abc", String(repeating: "q", count: 32), String(repeating: "A", count: 32), goodID + "a",
                    String(repeating: "a", count: 31) + "1", String(repeating: "a", count: 31) + "가"] {
            try require(!ChromeRegistration.isValidExtensionID(bad), "invalid ID refused: \(bad.prefix(12))…(\(bad.count))")
        }

        let bundled = root.appendingPathComponent("Darvis.app/Contents/Resources/ChromeExtension", isDirectory: true)
        let other = root.appendingPathComponent("worktree/chrome-extension", isDirectory: true)
        let unrelated = root.appendingPathComponent("unrelated-ext", isDirectory: true)
        for (folder, name) in [(bundled, "Darvis · 이 탭 연결"), (other, "Darvis · 이 탭 연결"), (unrelated, "Other Extension")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"manifest_version":3,"name":"\#(name)","version":"1"}"#.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        }
        let link = root.appendingPathComponent("linked-ext")
        try fm.createSymbolicLink(at: link, withDestinationURL: bundled)
        try require(ChromeRegistration.manifestName(in: bundled) == "Darvis · 이 탭 연결", "bundled manifest name read")

        func prefs(_ entries: [String: String], extra: [String: Any] = [:]) throws -> Data {
            var settings: [String: Any] = [:]
            for (id, path) in entries { settings[id] = ["path": path, "location": 4, "state": 1] }
            var root: [String: Any] = ["extensions": ["settings": settings], "profile": ["name": "secret profile"]]
            for (k, v) in extra { root[k] = v }
            return try JSONSerialization.data(withJSONObject: root)
        }
        let idA = String(repeating: "a", count: 32), idB = String(repeating: "b", count: 32)
        let idC = String(repeating: "c", count: 32), idD = String(repeating: "d", count: 32)
        let name = ChromeRegistration.manifestName(in: bundled)

        var found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idA: unrelated.path, idB: bundled.path])],
                                                         bundledFolder: bundled, bundledName: name)
        try require(found == .init(id: idB, match: .path), "match by exact path")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idA: unrelated.path, idB: bundled.path + "/"])],
                                                     bundledFolder: bundled, bundledName: name)
        try require(found == .init(id: idB, match: .path), "match by path with trailing slash")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idC: link.path])], bundledFolder: bundled, bundledName: name)
        try require(found == .init(id: idC, match: .path), "match by symlinked path")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idA: unrelated.path, idD: other.path])],
                                                     bundledFolder: bundled, bundledName: name)
        try require(found == .init(id: idD, match: .name), "match by manifest name when no path matches")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idD: other.path, idB: bundled.path])],
                                                     bundledFolder: bundled, bundledName: name)
        try require(found == .init(id: idB, match: .path), "path match beats name match")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idA: unrelated.path])], bundledFolder: bundled, bundledName: name)
        try require(found == nil, "no match returns nil")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idA: "relative/1.0_0"])], bundledFolder: bundled, bundledName: name)
        try require(found == nil, "relative (store) path ignored")
        found = ChromeRegistration.detectExtensionID(preferences: [Data("{not json".utf8), Data("[]".utf8), Data(#"{"extensions":7}"#.utf8)],
                                                     bundledFolder: bundled, bundledName: name)
        try require(found == nil, "malformed preference files ignored")
        found = ChromeRegistration.detectExtensionID(preferences: [Data("{oops".utf8), try prefs([idB: bundled.path])],
                                                     bundledFolder: bundled, bundledName: name)
        try require(found?.id == idB, "malformed file does not hide a good profile")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([:]), try prefs([idA: unrelated.path]), try prefs([idC: bundled.path])],
                                                     bundledFolder: bundled, bundledName: name)
        try require(found?.id == idC, "match found in a later profile")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idB: bundled.path]), try prefs([idC: bundled.path])],
                                                     bundledFolder: bundled, bundledName: name, preferredIDs: [idC])
        try require(found?.id == idC, "current registration preferred among several")
        found = ChromeRegistration.detectExtensionID(preferences: [try prefs([idD: other.path])], bundledFolder: nil, bundledName: nil)
        try require(found == .init(id: idD, match: .name), "debug run (no bundle) falls back to the default name")

        let chrome = root.appendingPathComponent("Chrome", isDirectory: true)
        for profile in ["Default", "Profile 2", "Guest Profile", "System Profile"] {
            try fm.createDirectory(at: chrome.appendingPathComponent(profile), withIntermediateDirectories: true)
        }
        try prefs([idA: unrelated.path]).write(to: chrome.appendingPathComponent("Default/Secure Preferences"))
        try Data("{".utf8).write(to: chrome.appendingPathComponent("Default/Preferences"))
        try prefs([idB: bundled.path]).write(to: chrome.appendingPathComponent("Profile 2/Preferences"))
        try prefs([idC: bundled.path]).write(to: chrome.appendingPathComponent("Guest Profile/Preferences"))
        let files = ChromeRegistration.preferenceFiles(chromeDirectory: chrome).map { $0.pathComponents.suffix(2).joined(separator: "/") }
        try require(files.first == "Default/Secure Preferences" && !files.contains { $0.hasPrefix("Guest") || $0.hasPrefix("System") },
                    "profiles scanned: Default first, guest/system skipped")
        try require(ChromeRegistration.detectExtensionID(chromeDirectory: chrome, bundledFolder: bundled)?.id == idB, "multi-profile scan finds Profile 2")

        let bridge = "/Applications/Darvis.app/Contents/MacOS/darvis-chrome-bridge"
        let expected: NSDictionary = ["name": "app.darvis.chrome", "description": "Darvis selected Chrome tab reader",
                                      "path": bridge, "type": "stdio", "allowed_origins": ["chrome-extension://\(idA)/"]]
        let data = try ChromeRegistration.manifestData(bridgePath: bridge, extensionID: idA)
        let parsed = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        try require(parsed == expected, "manifest equals prepare-chrome-bridge.py shape")
        try require(String(decoding: data, as: UTF8.self).hasSuffix("}\n") && !String(decoding: data, as: UTF8.self).contains("\\/"),
                    "manifest text ends with newline, slashes unescaped")
        let python = #"{"name": "app.darvis.chrome", "description": "Darvis selected Chrome tab reader", "path": "\#(bridge)", "type": "stdio", "allowed_origins": ["chrome-extension://\#(idA)/"]}"#
        try require(ChromeRegistration.isSameRegistration(existing: Data(python.utf8), bridgePath: bridge, extensionID: idA),
                    "python-written manifest counts as same")
        try require(!ChromeRegistration.isSameRegistration(existing: Data(python.utf8), bridgePath: bridge, extensionID: idB), "different ID is not same")
        try require(!ChromeRegistration.isSameRegistration(existing: Data(python.utf8), bridgePath: "/other/bridge", extensionID: idA), "different path is not same")
        try require(ChromeRegistration.registeredIDs(in: Data(python.utf8)) == [idA], "registered IDs parsed")
        let date = Date(timeIntervalSince1970: 1_791_000_000.123)
        try require(ChromeRegistration.backupName(date: date) == "20261003T040000.123Z.json", "backup name: \(ChromeRegistration.backupName(date: date))")

        let hosts = root.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        let destination = hosts.appendingPathComponent("app.darvis.chrome.json")
        let backups = root.appendingPathComponent("backups", isDirectory: true)
        try require(!destination.path.contains("Library/Application Support/Google"), "test never targets the real Chrome folder")
        var outcome = try ChromeRegistration.register(extensionID: idA, bridgePath: bridge, destination: destination, backupDirectory: backups, now: date)
        try require(outcome == .registered(backup: nil), "fresh registration writes, no backup")
        try require(ChromeRegistration.isSameRegistration(existing: try Data(contentsOf: destination), bridgePath: bridge, extensionID: idA), "written file verified")
        try require((try fm.attributesOfItem(atPath: destination.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                    "written registration is owner-only (0600), like the Python script")
        let modified = try fm.attributesOfItem(atPath: destination.path)[.modificationDate] as? Date
        try await Task.sleep(for: .milliseconds(20))
        outcome = try ChromeRegistration.register(extensionID: idA, bridgePath: bridge, destination: destination, backupDirectory: backups, now: date)
        try require(outcome == .alreadyRegistered, "identical registration is a no-op")
        try require((try fm.attributesOfItem(atPath: destination.path)[.modificationDate] as? Date) == modified, "no-op leaves the file untouched")
        try require(!fm.fileExists(atPath: backups.path), "no-op makes no backup")
        let previous = try Data(contentsOf: destination)
        outcome = try ChromeRegistration.register(extensionID: idB, bridgePath: bridge, destination: destination, backupDirectory: backups, now: date)
        guard case .registered(let backup?) = outcome else { throw CheckError.failed("different registration should back up") }
        try require(try Data(contentsOf: backup) == previous && backup.lastPathComponent == "20261003T040000.123Z.json", "different file backed up unchanged")
        try require(ChromeRegistration.registeredIDs(in: try Data(contentsOf: destination)) == [idB], "new ID written")
        outcome = try ChromeRegistration.register(extensionID: idA, bridgePath: bridge, destination: destination, backupDirectory: backups, now: date)
        guard case .registered(let second?) = outcome, second != backup else { throw CheckError.failed("second backup needs its own name") }
        try require(fm.fileExists(atPath: backup.path), "earlier backup kept: \(second.lastPathComponent)")
        let leftovers = try fm.contentsOfDirectory(atPath: hosts.path)
        try require(leftovers == ["app.darvis.chrome.json"], "atomic write leaves no temp files")

        let linkedHosts = root.appendingPathComponent("LinkedHosts", isDirectory: true)
        try fm.createDirectory(at: linkedHosts, withIntermediateDirectories: true)
        let realTarget = root.appendingPathComponent("elsewhere.json")
        try Data("{}".utf8).write(to: realTarget)
        let linkedManifest = linkedHosts.appendingPathComponent("app.darvis.chrome.json")
        try fm.createSymbolicLink(at: linkedManifest, withDestinationURL: realTarget)
        do {
            _ = try ChromeRegistration.register(extensionID: idA, bridgePath: bridge, destination: linkedManifest, backupDirectory: backups, now: date)
            throw CheckError.failed("symlink must be refused")
        } catch ChromeRegistration.Failure.symlink {
            try require(try Data(contentsOf: realTarget) == Data("{}".utf8), "symlink refused, its target untouched")
        }
        let dangling = linkedHosts.appendingPathComponent("dangling.json")
        try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: root.appendingPathComponent("missing.json").path)
        do {
            _ = try ChromeRegistration.register(extensionID: idA, bridgePath: bridge, destination: dangling, backupDirectory: backups, now: date)
            throw CheckError.failed("dangling symlink must be refused")
        } catch ChromeRegistration.Failure.symlink {
            try require(!fm.fileExists(atPath: root.appendingPathComponent("missing.json").path), "dangling symlink refused")
        }
        do {
            _ = try ChromeRegistration.register(extensionID: "bad", bridgePath: bridge, destination: destination, backupDirectory: backups, now: date)
            throw CheckError.failed("invalid ID must be refused")
        } catch ChromeRegistration.Failure.invalidExtensionID {
            try require(ChromeRegistration.registeredIDs(in: try Data(contentsOf: destination)) == [idA], "invalid ID refused before writing")
        }

        try require(AsideSetup(app: true, cli: true) == .ready && AsideSetup(app: true, cli: false) == .cliMissing
                    && AsideSetup(app: false, cli: true) == .appMissing && AsideSetup(app: false, cli: false) == .bothMissing, "Aside missing part")

        if CommandLine.arguments.contains("--probe-real") {
            let registered = (try? Data(contentsOf: ChromeRegistration.manifestURL)).map(ChromeRegistration.registeredIDs(in:)) ?? []
            let real = ChromeRegistration.detectExtensionID(bundledFolder: URL(fileURLWithPath: "/Applications/Darvis.app/Contents/Resources/ChromeExtension"),
                                                            preferredIDs: registered)
            print("REAL_PROBE: found=\(real != nil) match=\(real.map { "\($0.match)" } ?? "-") equalsKnown=\(real?.id == "nhipfbdgiikjlapcdeeamegggdpcepde")")
        }
        print("CHROME_CONNECT_OK")
    }
}
