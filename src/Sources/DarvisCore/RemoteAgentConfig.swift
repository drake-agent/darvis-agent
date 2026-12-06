import Foundation

public enum RemoteAgentKind: String, Codable, CaseIterable, Sendable {
    case claude
    case codex
    case antigravity
}

public enum RemoteAgentConfig {
    public static let hostKey = "darvis.agents.remoteHost"
    public static let workspaceRootKey = "darvis.agents.remoteWorkspaceRoot"
    public static let claudePathKey = "darvis.agents.remoteClaudePath"
    public static let codexPathKey = "darvis.agents.remoteCodexPath"
    public static let agyPathKey = "darvis.agents.remoteAgyPath"

    public static let virtualPrefix = "/.darvis-remote-agent/"

    public struct Target: Equatable, Sendable {
        public let host: String
        public let kind: RemoteAgentKind
        public let remoteExecutable: String?
        public let workspaceRoot: String?

        public init(host: String, kind: RemoteAgentKind, remoteExecutable: String? = nil, workspaceRoot: String? = nil) {
            self.host = host
            self.kind = kind
            self.remoteExecutable = remoteExecutable
            self.workspaceRoot = workspaceRoot
        }
    }

    public static func virtualExecutable(for kind: RemoteAgentKind) -> URL {
        URL(fileURLWithPath: virtualPrefix + kind.rawValue)
    }

    public static func isVirtual(_ executable: URL) -> Bool {
        executable.path.hasPrefix(virtualPrefix)
    }

    public static func remoteHost(defaults: UserDefaults = .standard,
                                  environment: [String: String] = ProcessInfo.processInfo.environment,
                                  guest: Bool = DarvisProfile.isGuest) -> String? {
        guard !guest else { return nil }
        let raw = (environment["DARVIS_REMOTE_AGENT_HOST"] ?? defaults.string(forKey: hostKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, Machine.isValidHost(raw) else { return nil }
        return raw
    }

    public static func isEnabled(defaults: UserDefaults = .standard,
                                 environment: [String: String] = ProcessInfo.processInfo.environment,
                                 guest: Bool = DarvisProfile.isGuest) -> Bool {
        remoteHost(defaults: defaults, environment: environment, guest: guest) != nil
    }

    public static func target(for executable: URL,
                              expected: RemoteAgentKind? = nil,
                              defaults: UserDefaults = .standard,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              guest: Bool = DarvisProfile.isGuest) -> Target? {
        guard let host = remoteHost(defaults: defaults, environment: environment, guest: guest) else { return nil }
        let path = executable.path
        if isTemporaryTestFixture(path) { return nil }
        guard let kind = inferKind(for: executable, expected: expected) else { return nil }
        let remoteExec = configuredExecutable(for: kind, defaults: defaults)
        let workspaceRoot = (defaults.string(forKey: workspaceRootKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let validRoot = Machine.isValidPath(workspaceRoot) ? workspaceRoot : nil
        return Target(host: host, kind: kind, remoteExecutable: remoteExec, workspaceRoot: validRoot)
    }

    public static func configuredExecutable(for kind: RemoteAgentKind, defaults: UserDefaults = .standard) -> String? {
        let key: String
        switch kind {
        case .claude: key = claudePathKey
        case .codex: key = codexPathKey
        case .antigravity: key = agyPathKey
        }
        let raw = (defaults.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Machine.isValidPath(raw) ? raw : nil
    }

    public static func inferKind(for executable: URL, expected: RemoteAgentKind? = nil) -> RemoteAgentKind? {
        let name = executable.lastPathComponent.lowercased()
        if isVirtual(executable) {
            return RemoteAgentKind(rawValue: name) ?? expected
        }
        switch name {
        case "claude", "claude-acct":
            return .claude
        case "codex":
            return .codex
        case "agy", "antigravity":
            return .antigravity
        default:
            return nil
        }
    }

    private static func isTemporaryTestFixture(_ path: String) -> Bool {
        let prefixes = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
        return prefixes.contains { path.hasPrefix($0) }
    }
}
