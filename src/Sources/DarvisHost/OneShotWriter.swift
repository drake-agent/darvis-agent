import Foundation

public typealias OneShotWriter = @Sendable (_ system: String, _ input: String) async throws -> String
