import Foundation

public enum ChromeTabConsent {
    public static let command = "연결한 Chrome 탭의 제목·주소·본문 읽기" // copy:prompt
    public static let target = "Chrome" // copy:prompt
    public static let conversationReason = "연결한 Chrome 탭의 제목·주소·본문을 읽어요. 클릭이나 입력은 하지 않아요." // copy:voice

    public static func confirmation(reason: String, window: TimeInterval, now: Date = Date()) -> CodexApprovalRequest {
        CodexApprovalRequest(kind: .browser, command: command, cwd: target, reason: reason, expiresAt: now.addingTimeInterval(window))
    }

    public static func isRead(_ approval: CodexApprovalRequest) -> Bool {
        approval.kind == .browser && approval.cwd == target && approval.command == command
    }
}
