import Foundation

public enum ComposerMode: String, CaseIterable, Codable, Sendable {
    case chat
    case work

    public static let setting = Setting("darvis.composer.mode", default: ComposerMode.chat.rawValue)

    public static func stored(in defaults: UserDefaults) -> ComposerMode {
        ComposerMode(rawValue: setting.value(in: defaults)) ?? .chat
    }

    public var title: String { rawValue }
}
