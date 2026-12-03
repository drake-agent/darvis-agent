import Foundation

public struct SteerNote: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    public var createdAt: Date
    public var sentAt: Date?
    public var failure: String?
    public var afterDone: Bool?
    public var deliveryStartedAt: Date?
    public var followUpTaskID: UUID?

    public init(id: UUID, text: String, createdAt: Date = Date(), sentAt: Date? = nil, failure: String? = nil, afterDone: Bool? = nil) {
        self.id = id; self.text = text; self.createdAt = createdAt; self.sentAt = sentAt; self.failure = failure; self.afterDone = afterDone
    }

    public var isWaiting: Bool { afterDone == true && sentAt == nil && failure == nil }

    public static let maxBytes = 2_000
    public static let maxPerTask = 50
    public static let unconfirmed = "전달 확인 필요 · 다시 보내지 않아요"
    public static let afterDoneDropped = "작업 멈춤 · 안 보냄"
    public static let afterDoneRestart = "앱 다시 시작 · 안 보냄"
    public static let afterDoneUnsupported = "연결한 Mac은 끝나고 하기 미지원 · Mac Darvis 업데이트 필요"
    public static let afterDoneSentInSession = "끝나고 하기 메모를 다음 지시로 보냄"
    public static let afterDoneTaken = "끝나고 하기는 작업마다 하나 · 이미 기다리는 말 있음"
    public static let afterDoneUnavailable = "끝나고 하기는 대기·진행 중인 Codex 작업에만"
    public static let unsupported = "연결한 Mac은 한마디를 지원하지 않아요. Mac의 Darvis를 갱신해 주세요."

    public static func cleaned(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxBytes else { throw DarvisError.invalidRequest }
        return trimmed
    }
}
