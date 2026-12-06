import Foundation
import DarvisCore
import DarvisUI

@MainActor
func composerModeCheck() async throws {
    let line = "내일 회의 몇 시였지?"
    let chat = try CallCodingRig(preference: "codex")
    defer { chat.close() }
    try require(chat.model.composerMode == .chat, "composer-mode: a new Mac starts on chat")
    chat.model.draft = line
    chat.model.send()
    var deadline = Date().addingTimeInterval(5)
    while chat.client.submitted.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    try require(chat.client.submitted.first?.kind == .conversation && !chat.model.showCodexPrompt,
                "composer-mode: on chat a plain question is a Darvis conversation turn")

    for (preference, kind) in [("codex", TaskKind.codex), ("claude", TaskKind.claude)] {
        let work = try CallCodingRig(preference: preference)
        defer { work.close() }
        work.model.setComposerMode(.work)
        for words in [line, "크롬 열어줘", "클로드한테 이 화면 설명해 줘", "미션 두 사이트를 비교해서 보고서를 문서로 정리해 줘"] {
            work.model.draft = words
            work.model.send()
            deadline = Date().addingTimeInterval(5)
            while !work.model.showCodexPrompt || work.model.isBusy, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            let expected = words.hasPrefix("클로드") ? TaskKind.claude : kind
            try require(work.model.showCodexPrompt && work.model.promptAgentKind == expected && work.client.submitted.isEmpty,
                        "composer-mode: on work \"\(words)\" opens the \(expected.agentTitle) coding prompt, nothing sent yet")
            work.model.cancelCodexDraft()
            while work.model.showCodexPrompt || work.model.isBusy, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        }
        work.model.draft = line
        work.model.send(timingID: UUID(), keepsComposer: true)
        deadline = Date().addingTimeInterval(5)
        while work.client.submitted.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try require(work.client.submitted.last?.kind == .conversation && !work.model.showCodexPrompt,
                    "composer-mode: words that never came from the composer keep the chat route on work")
        guard let defaults = ScratchDefaults.suite(work.suite) else { throw CheckError.failed("suite defaults") }
        let relaunched = DarvisViewModel(client: work.client, speech: CallCodingSpeechInput(), voiceDefaults: defaults)
        try require(relaunched.composerMode == .work, "composer-mode: the work pick is kept for the next launch")
    }
}
