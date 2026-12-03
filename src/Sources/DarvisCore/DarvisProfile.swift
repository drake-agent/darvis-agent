import Foundation

public enum DarvisProfile {
    public static let infoKey = "DarvisProfile"
    public static let guestValue = "guest"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var testingOverride: Bool?
    nonisolated(unsafe) private static var blocked: [String] = []
    private static let bundled: Bool = (Bundle.main.object(forInfoDictionaryKey: infoKey) as? String) == guestValue

    public static var isGuest: Bool { lock.withLock { testingOverride } ?? bundled }

    public static var newUser: Bool {
        true
    }

    public static func setGuestForTesting(_ value: Bool?) {
        lock.withLock { testingOverride = value; blocked = [] }
    }

    public static func allowsEstate(_ what: String) -> Bool {
        guard isGuest else { return true }
        lock.withLock { blocked.append(what) }
        return false
    }

    public static var blockedEstateCalls: [String] { lock.withLock { blocked } }

    public static var hearsOnThisMacOnly: Bool { hearsOnThisMacOnly(in: .standard) }

    public static func hearsOnThisMacOnly(in defaults: UserDefaults) -> Bool {
        isGuest && MachineRegistry.machine(for: .localModel, defaults) == nil
    }

    public static func addressed(_ text: String) -> String {
        isGuest ? text.replacingOccurrences(of: "Alex", with: "사용자") : text
    }

    public static var supportFolderName: String { isGuest ? "Darvis Guest" : "Darvis" }
    public static var supportDirectory: URL { applicationSupport.appendingPathComponent(supportFolderName) }

    public static var applicationSupport: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
    }

    public static func overrideFolder(_ key: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let path = environment[key], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public static func folder(_ name: String, override key: String) -> URL {
        overrideFolder(key) ?? supportDirectory.appendingPathComponent(name, isDirectory: true)
    }

    public static func keychainService(_ base: String) -> String {
        guard isGuest, base.hasPrefix("app.darvis.") else { return base }
        return "app.darvis.guest." + base.dropFirst("app.darvis.".count)
    }
}

public struct AgentAvailability: Sendable, Equatable {
    public var codexInstalled: Bool
    public var claudeInstalled: Bool
    public var codexLoggedIn: Bool?
    public var claudeLoggedIn: Bool?

    public init(codexInstalled: Bool = false, claudeInstalled: Bool = false, codexLoggedIn: Bool? = nil, claudeLoggedIn: Bool? = nil) {
        self.codexInstalled = codexInstalled; self.claudeInstalled = claudeInstalled
        self.codexLoggedIn = codexLoggedIn; self.claudeLoggedIn = claudeLoggedIn
    }

    public var codexReady: Bool { codexInstalled && codexLoggedIn != false }
    public var claudeReady: Bool { claudeInstalled && claudeLoggedIn != false }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = AgentAvailability()

    public static var current: AgentAvailability { lock.withLock { stored } }

    public static func update(_ change: (inout AgentAvailability) -> Void) {
        lock.withLock { change(&stored) }
    }
}
