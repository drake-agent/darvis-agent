import Foundation

public struct DasksAnswered {
    public let board: URL
    private let defaults: UserDefaults

    public init(board: URL, defaults: UserDefaults = .standard) {
        self.board = board
        self.defaults = defaults
    }

    public static func key(for board: URL) -> String {
        MachineMigration.isLegacyBoard(board) ? "darvis.dasks.answered" : "darvis.dasks.answered." + DasksRequests.origin(board)
    }

    public var keys: Set<String> { Set(defaults.stringArray(forKey: Self.key(for: board)) ?? []) }

    public func record(_ answerKey: String) {
        var stored = defaults.stringArray(forKey: Self.key(for: board)) ?? []
        stored.removeAll { $0 == answerKey }
        stored.append(answerKey)
        defaults.set(Array(stored.suffix(300)), forKey: Self.key(for: board))
    }
}
