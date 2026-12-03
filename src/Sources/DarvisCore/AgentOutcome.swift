import Foundation

public enum AgentOutcome: String, Codable, Sendable, Equatable {
    case succeeded, failed

    static let marker = "DARVIS-OUTCOME:"

    public static let instruction = "작업을 마치는 마지막 답의 맨 끝에 다음 두 줄 중 하나를 그대로 한 번만 쓰세요: `DARVIS-OUTCOME: succeeded` 또는 `DARVIS-OUTCOME: failed`. 요청한 일을 다 했고 확인했으면 succeeded, 못 했거나 일부만 했거나 확인하지 못했으면 failed입니다. 실패를 글 속에 숨기지 마세요. 그 줄 바로 앞에는 무엇을 했고 무엇이 남았는지 3문장 이내로 적으세요. " + jobRules + " " + AppPreview.instruction

    static let jobRules = "이 작업은 Darvis가 실행하고 기록합니다. Dasks나 다른 보드에 카드를 올리거나 글을 쓰지 말고, 작업을 다른 곳에 기록하라는 사용자 수준 규칙도 따르지 마세요. 작업 안에서 claude, codex 같은 다른 에이전트 CLI를 실행하지 마세요. 파일은 직접 가진 편집 도구로 바꾸세요. 실행과 편집 확인은 Darvis가 Alex에게 받습니다."

    public static let declineNote = "그 단계는 Alex가 거절했어요. 같은 요청을 다시 하지 말고, 다른 방법으로 이어서 하거나 못 하면 이유를 말해 주세요."

    public static let failedProgress = "에이전트가 실패라고 알림 · 결과 확인"

    public static func shownProgress(_ task: TaskRecord) -> String {
        let line: String
        if task.agentOutcome == .failed, task.progress != failedProgress {
            line = task.progress.isEmpty ? failedProgress : failedProgress + " · " + task.progress
        } else { line = task.progress }
        guard let review = CrossReview.shownLine(task) else { return line }
        let shown = task.status == .completed && task.agentOutcome != .failed && task.keepGoing?.stopped?.shownLine == nil ? "" : line
        return shown.isEmpty ? review : shown + "\n" + review
    }

    public static func read(_ text: String) -> (outcome: AgentOutcome?, text: String) {
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last else { return (nil, text) }
        let line = last.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`*"))
        guard line.uppercased().hasPrefix(marker),
              let outcome = AgentOutcome(rawValue: line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased())
        else { return (nil, text) }
        lines.removeLast()
        while let tail = lines.last, tail.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return (outcome, lines.joined(separator: "\n"))
    }
}
