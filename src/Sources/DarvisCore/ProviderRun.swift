import Foundation

public struct ProviderRun: Codable, Sendable, Equatable {
    public var executablePath: String?
    public var model: String?
    public var acceptedAt: Date?

    public init(executablePath: String? = nil, model: String? = nil, acceptedAt: Date? = nil) {
        self.executablePath = executablePath.flatMap { Self.clean($0, limit: 4096) }
        self.model = model.flatMap { Self.clean($0, limit: 200) }
        self.acceptedAt = acceptedAt
    }

    static func clean(_ text: String, limit: Int) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= limit, trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return trimmed
    }

    public var detailLine: String? {
        let parts = [executablePath, model].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public static let awaitingTitle = "접수 확인 중"
    public static let unconfirmedStart = "접수를 확인하기 전에 연결이 끊겼어요. 요청이 실행됐는지 알 수 없어 자동 재실행하지 않습니다."
    public static let restartBeforeAccept = "접수를 확인하기 전에 앱이 다시 시작됐어요. 요청이 실행됐는지 알 수 없어 자동 재실행하지 않았어요."
}
