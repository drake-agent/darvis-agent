import Foundation

public struct Setting<Value: Sendable>: Sendable {
    public let key: String
    public let defaultValue: Value

    public init(_ key: String, default defaultValue: Value) {
        self.key = key
        self.defaultValue = defaultValue
    }
}

public extension Setting where Value == Bool {
    func value(in defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: key) as? Bool ?? defaultValue }
}

public extension Setting where Value == Double {
    func value(in defaults: UserDefaults = .standard) -> Double { defaults.object(forKey: key) as? Double ?? defaultValue }
}

public extension Setting where Value == Int {
    func value(in defaults: UserDefaults = .standard) -> Int { defaults.object(forKey: key) as? Int ?? defaultValue }
}

public extension Setting where Value == String {
    func value(in defaults: UserDefaults = .standard) -> String { defaults.string(forKey: key) ?? defaultValue }
}
