import Foundation

public enum MachineRole: String, Codable, CaseIterable, Hashable, Sendable {
    case localModel
    case memoryServer

    public var title: String {
        switch self {
        case .localModel: "로컬 모델"
        case .memoryServer: "기억"
        }
    }
}

public struct Machine: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var sshHost: String
    public var roles: Set<MachineRole>
    public var home: String?
    public var pythonBin: String?

    public init(id: String = UUID().uuidString, name: String, sshHost: String, roles: Set<MachineRole>,
                home: String? = nil, pythonBin: String? = nil) {
        self.id = id; self.name = name; self.sshHost = sshHost; self.roles = roles
        self.home = home; self.pythonBin = pythonBin
    }

    public var python: String { pythonBin.map { $0 + "/python" } ?? "python3" }

    public func isThisMac(home here: String = Machine.thisHome) -> Bool {
        guard let home, !home.isEmpty else { return false }
        return home == here
    }

    public static var thisHome: String {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser.path
        #else
        NSHomeDirectory()
        #endif
    }

    public static func isValidPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count <= 512 && !path.split(separator: "/").contains("..")
            && path.unicodeScalars.allSatisfy { scalar in
                scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._/+-".unicodeScalars.contains(scalar))
            }
    }

    public static func isValidHost(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 255 && !host.hasPrefix("-") && host.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-@:".unicodeScalars.contains(scalar))
        }
    }

    private enum CodingKeys: String, CodingKey { case id, name, sshHost, roles, home, pythonBin }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        sshHost = try c.decode(String.self, forKey: .sshHost)
        roles = Set((try c.decodeIfPresent([String].self, forKey: .roles) ?? []).compactMap(MachineRole.init(rawValue:)))
        home = Self.folder(c, .home)
        pythonBin = Self.folder(c, .pythonBin)
    }

    private static func folder(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        guard let value = (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil, isValidPath(value) else { return nil }
        return value
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(sshHost, forKey: .sshHost)
        try c.encode(roles.map(\.rawValue).sorted(), forKey: .roles)
        try c.encodeIfPresent(home, forKey: .home)
        try c.encodeIfPresent(pythonBin, forKey: .pythonBin)
    }

    public var isValid: Bool {
        !id.isEmpty && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.isValidHost(sshHost)
            && (home.map(Self.isValidPath) ?? true) && (pythonBin.map(Self.isValidPath) ?? true)
    }
}

public enum MachineRegistry {
    public static let listKey = "darvis.machines"

    public static func load(_ defaults: UserDefaults = .standard) -> [Machine] {
        guard let data = defaults.data(forKey: listKey),
              let list = try? JSONDecoder().decode([Machine].self, from: data) else { return [] }
        var seen = Set<String>()
        return list.filter { $0.isValid && seen.insert($0.id).inserted }
    }

    public static func save(_ machines: [Machine], to defaults: UserDefaults = .standard) {
        var seen = Set<String>()
        let valid = machines.filter { $0.isValid && seen.insert($0.id).inserted }
        if let data = try? JSONEncoder().encode(valid) { defaults.set(data, forKey: listKey) }
    }

    @discardableResult
    public static func upsert(_ machine: Machine, in defaults: UserDefaults = .standard) -> Bool {
        guard machine.isValid, !unreadable(defaults) else { return false }
        var list = load(defaults)
        if let index = list.firstIndex(where: { $0.id == machine.id }) { list[index] = machine } else { list.append(machine) }
        save(list, to: defaults)
        return true
    }

    public static func unreadable(_ defaults: UserDefaults = .standard) -> Bool {
        guard let data = defaults.data(forKey: listKey) else { return defaults.object(forKey: listKey) != nil }
        return (try? JSONDecoder().decode([Machine].self, from: data)) == nil
    }

    public static func remove(_ id: String, from defaults: UserDefaults = .standard) {
        guard !unreadable(defaults) else { return }
        save(load(defaults).filter { $0.id != id }, to: defaults)
    }

    public static func machine(for role: MachineRole, in machines: [Machine]) -> Machine? {
        machines.first { $0.roles.contains(role) }
    }

    public static func machine(for role: MachineRole, _ defaults: UserDefaults = .standard) -> Machine? {
        machine(for: role, in: load(defaults))
    }

    public static func chipTitle(_ machines: [Machine]) -> String {
        let (name, more) = chipParts(machines)
        return more > 0 ? "\(name) +\(more)" : name
    }

    public static func chipParts(_ machines: [Machine]) -> (name: String, more: Int) {
        guard let first = machine(for: .localModel, in: machines) ?? machines.first else { return ("이 Mac", 0) }
        return (first.name, machines.count - 1)
    }

    public static let fallbackName = "다른 컴퓨터"

    public static func name(for role: MachineRole, _ defaults: UserDefaults = .standard) -> String {
        machine(for: role, defaults)?.name ?? fallbackName
    }

    public static func host(for role: MachineRole, _ defaults: UserDefaults = .standard) -> String {
        machine(for: role, defaults)?.sshHost ?? ""
    }
}
