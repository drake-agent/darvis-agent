import Foundation

public enum GrokBotError: Error, Equatable, Sendable, LocalizedError {
    case badText(String)
    case failed(String)

    public var message: String {
        switch self {
        case .badText(let text): text
        case .failed(let text): text
        }
    }
    public var errorDescription: String? { message }
}

public enum GrokBotConstants {
    public static let appName = "Grok Bot"
    public static let bundleID = "com.anysphere.sand"
    public static let statusToolName = "grokbot_status"
    public static let sendToolName = "grokbot_send"
    public static let t3StatusToolName = "t3_status"

    public static let approveTitles = ["allow", "approve", "accept", "confirm", "run", "허용", "승인", "확인", "실행"]
    public static let rejectTitles = ["deny", "reject", "decline", "cancel", "stop", "거절", "취소", "거부", "중단"]
    public static let inputRoles: Set<String> = ["textarea", "textfield", "axtextarea", "axtextfield", "combobox"]
    public static let buttonRoles: Set<String> = ["button", "axbutton", "menuitem"]
}

public struct GrokBotSendDraft: Sendable, Equatable {
    public static let toolName = GrokBotConstants.sendToolName
    public static let textLimit = 2_000

    public enum Action: String, Sendable, Equatable, CaseIterable {
        case prompt
        case approve
        case reject

        public var label: String {
            switch self {
            case .prompt: "메시지 보내기"
            case .approve: "승인 버튼 누르기"
            case .reject: "거절 버튼 누르기"
            }
        }
    }

    public let action: Action
    public let text: String?

    public init(action rawAction: String, text rawText: String = "") throws(GrokBotError) {
        guard let parsed = Action(rawValue: rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            throw .badText("action은 prompt, approve, reject 중 하나여야 해요.") // copy:prompt
        }
        let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch parsed {
        case .prompt:
            guard !cleaned.isEmpty, cleaned.utf8.count <= Self.textLimit,
                  cleaned.rangeOfCharacter(from: .newlines) == nil,
                  CodingControlText.plain(cleaned, newlines: false) else {
                throw .badText("Grok Bot에 보낼 메시지는 줄바꿈 없는 한 줄, \(Self.textLimit)바이트 이하여야 해요.") // copy:prompt
            }
            guard !SecretText.refusesCodingSend(cleaned) else {
                throw .badText(SecretText.codingRefusal)
            }
            self.action = .prompt
            self.text = cleaned
        case .approve, .reject:
            if cleaned.isEmpty {
                self.action = parsed
                self.text = nil
            } else {
                guard cleaned.count <= 120, cleaned.rangeOfCharacter(from: .newlines) == nil,
                      CodingControlText.plain(cleaned, newlines: false) else {
                    throw .badText("버튼 이름은 한 줄, 120자 이하여야 해요.") // copy:prompt
                }
                guard !SecretText.refusesCodingSend(cleaned) else {
                    throw .badText(SecretText.codingRefusal)
                }
                self.action = parsed
                self.text = cleaned
            }
        }
    }

    public var shown: String {
        switch action {
        case .prompt:
            "Grok Bot으로 메시지 보내기\n내용:\n\(text ?? "")" // copy:prompt
        case .approve:
            "Grok Bot \(action.label)" + (text.map { "\n버튼: \($0)" } ?? "") // copy:prompt
        case .reject:
            "Grok Bot \(action.label)" + (text.map { "\n버튼: \($0)" } ?? "") // copy:prompt
        }
    }
}
