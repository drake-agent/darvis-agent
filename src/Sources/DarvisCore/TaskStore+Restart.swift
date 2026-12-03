import Foundation

extension TaskStore {
    static func unsentContinuation(_ record: TaskRecord) -> Bool {
        [.claude, .codex].contains(record.kind) && record.status == .queued && record.parentTaskID != nil
            && record.threadID != nil && record.prompt.hasSuffix(ContinueRun.note)
    }
    static let unsentContinuationLine = "이어 하기 보내기 전 앱 종료 · 보낸 것 없음"
    public static let restartQuestionHints = [" · 답하고 이어 하기", " · 답은 상태 확인 뒤 이어서 보내기"]
    public static let leftoverStopped = "남아 있던 이전 실행은 멈췄어요."
    public static let restartStoppedLine = "앱이 다시 시작되어 실행 상태를 확인해야 해요. 자동 재실행하지 않았고, " + leftoverStopped
    static let restartMayRemainLine = "앱이 다시 시작되어 실행 상태를 확인해야 해요. 자동 재실행하지 않았으며, 이전 실행이 남아 있을 수 있어요."

    static func restartLine(beforeAccept: Bool, question: String?, workerStopped: Bool) -> String {
        if beforeAccept { return ProviderRun.restartBeforeAccept + (workerStopped ? " " + leftoverStopped : "") }
        if let question { return restartQuestionLine(question) + (workerStopped ? " " + leftoverStopped : "") }
        return workerStopped ? restartStoppedLine : restartMayRemainLine
    }
}
