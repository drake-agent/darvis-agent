import Foundation

public struct CodexPromptDraft: Codable, Sendable, Equatable {
    public var original: String
    public var text: String
    public var model: String?
    public var note: String?
    public init(original: String, text: String, model: String? = nil, note: String? = nil) {
        self.original = original; self.text = text; self.model = model; self.note = note
    }
    public func validate() throws {
        guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, original.utf8.count <= 24_000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 24_000,
              (model?.utf8.count ?? 0) <= 200, (note?.utf8.count ?? 0) <= 1024 else { throw DarvisError.invalidRequest }
    }
}

public enum CodexPromptParts {
    static let lead = "원래 요청을 기준으로 작업하세요. 참고 정리에 누락·추가·충돌이 있으면 원래 요청을 우선하세요."
    static let originalHeading = "[원래 요청]"
    static let referenceHeading = "[로컬 모델의 참고 정리]"

    public static func joined(original: String, reference: String) -> String {
        "\(lead)\n\n\(originalHeading)\n\(original)\n\n\(referenceHeading)\n\(reference)"
    }

    public static func split(_ text: String, original: String) -> (original: String, reference: String)? {
        let head = "\(lead)\n\n\(originalHeading)\n\(original)\n\n\(referenceHeading)\n"
        guard text.hasPrefix(head) else { return nil }
        return (original, String(text.dropFirst(head.count)))
    }
}

public struct CodexSummary: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case preparing, ready, unavailable }
    public var state: State
    public var text: String?
    public var model: String?
    public var note: String?
    public init(state: State, text: String? = nil, model: String? = nil, note: String? = nil) {
        self.state = state; self.text = text; self.model = model; self.note = note
    }
}
