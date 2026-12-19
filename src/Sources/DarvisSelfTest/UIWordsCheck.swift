import Foundation
import DarvisCore
import DarvisUI

// Real case: Settings said "노치 옆 방울" and "노치 일꾼 칩", the canvas said "일꾼 3" and a Dasks card node read
// "카드 · review": in-house words and a raw board value where a person expected plain words.
/// Default suite, also `darvis-selftest --ui-words`: no string a person sees or hears in the Mac or iPhone app says 일꾼 or
/// 방울 (apart from `kept`, each with its reason, and search words and aliases, which are never drawn), the renamed Settings rows are still found by their old words, the live
/// line's choices say 알림, and a canvas card node shows a Korean status word.
func uiWordsCheck() throws {
    let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized
    let old = ["일꾼", "방울"]

    // Settings row titles and their search words (the darvis app target cannot be linked here, so read the source).
    let sidebar = try String(contentsOf: src.appendingPathComponent("DarvisMac/SettingsSidebar.swift"), encoding: .utf8)
    func titleLine(_ name: String) throws -> String {
        guard let line = sidebar.split(separator: "\n").first(where: { $0.contains("static let \(name) = \"") }) else {
            throw CheckError.failed("ui-words: SettingsRowTitle.\(name) not found")
        }
        return String(line)
    }
    func keywords(_ name: String) throws -> String {
        guard let line = sidebar.split(separator: "\n").first(where: { $0.contains("title: SettingsRowTitle.\(name),") }),
              let start = line.range(of: "keywords: \""),
              let end = line.range(of: "\"", range: start.upperBound..<line.endIndex) else {
            throw CheckError.failed("ui-words: the search row of SettingsRowTitle.\(name) not found")
        }
        return String(line[start.upperBound..<end.lowerBound])
    }
    // Each renamed row: its new title, then its old title and old keywords (every word of either must still find it).
    let renamed: [(name: String, title: String, old: String, newWord: String)] = [
        ("notchBubbles", "노치 알림", "노치 옆 방울 방울 Claude Codex 일하는 확인 필요 메뉴 막대", "알림"),
        ("bubbleBar", "알림을 누르면 노치에서 바로 처리", "방울을 누르면 노치에서 바로 처리 방울 조작 막대 허용 거절 멈춤 바로 처리 노치 승인 실행 확인", "알림"),
        ("workerChips", "노치 작업 표시", "노치 일꾼 칩 일꾼 칩 여러 Claude Codex 작업 고르기 경과 질문 끝남 펼친 노치", "에이전트"),
        ("acpWorkers", "ACP 에이전트", "ACP 일꾼 ACP 일꾼 Antigravity Gemini OpenCode agy 워커 에이전트", "에이전트"),
    ]
    for row in renamed {
        let line = try titleLine(row.name)
        try require(line.contains("= \"\(row.title)\""), "ui-words: SettingsRowTitle.\(row.name) reads \(row.title), got \(line)")
        let text = row.title + " " + (try keywords(row.name))
        for word in row.old.split(separator: " ").map(String.init) + [row.newWord] {
            try require(text.localizedCaseInsensitiveContains(word), "ui-words: searching \(word) still finds \(row.title)")
        }
    }
    try require((try keywords("agentLiveLine")).contains("알림만") && (try keywords("agentLiveLine")).contains("방울만"),
                "ui-words: 일하는 동안 노치 is found by 알림만 and by 방울만")

    // The live line's choices, as Settings and the conversation settings tool show them.
    let choices = AgentLiveLine.Mode.allCases.map(\.title)
    try require(choices.contains("알림만") && !choices.contains { title in old.contains { title.contains($0) } },
                "ui-words: the live-line choices say 알림만, got \(choices)")

    // A canvas card node shows a Korean status word; an unknown one shows its raw value.
    let words = ["todo": StatusWord.waiting, "doing": StatusWord.working, "review": "리뷰 중", "done": StatusWord.done,
                 "cancelled": "취소됨", "blocked": "막힘", "blocked-on-user": "결정 필요", "parked-xyz": "parked-xyz"]
    for (status, word) in words {
        try require(DasksCard.statusWord(status) == word, "ui-words: card status \(status) reads \(word), got \(DasksCard.statusWord(status))")
    }
    let drafts = try String(contentsOf: src.appendingPathComponent("DarvisUI/CallCanvasDrafts.swift"), encoding: .utf8)
    try require(drafts.contains("Text(\"카드 · \\(DasksCard.statusWord(card.status))\")") && !drafts.contains("\\(card.status)"),
                "ui-words: the canvas card node draws DasksCard.statusWord, never the raw card.status")

    // A PR-follow return keeps its saved reason; the worker's card words it with 에이전트.
    for (saved, shown) in [(TaskPRFollow.sharedReason, "안 보냄 · 같은 PR 에이전트 둘"), (TaskPRFollow.endedReason, "안 보냄 · 에이전트 끝남"),
                           (TaskPRFollow.lostReason, "안 보냄 · 에이전트 없음"), (TaskPRFollow.refusedByAlex, "안 보냄 · 거절됨"), ("other", "안 보냄")] {
        let record = AgentPRReturnRecord(id: "ui-words", agentPane: "thread:ui-words", agentName: "Codex", repo: "example-org/darvis",
                                         branch: "feature", number: 1, url: "https://github.com/example-org/darvis/pull/1",
                                         events: [], text: "red check", createdAt: Date(), state: .refused(saved))
        try require(TaskPRFollowSummary.row(record).state == shown, "ui-words: a return refused as \(saved) reads \(shown)")
    }

    // Every visible string: no 일꾼 or 방울 outside comments, copy:prompt / copy:fixture lines and the kept list below.
    let kept: [(file: String, text: String, why: String)] = [
        ("DarvisCore/TaskPRFollow.swift", "\"일꾼 끝남\"", "saved with each PR-follow record and compared when shown"),
        ("DarvisCore/TaskPRFollow.swift", "\"같은 PR 일꾼 둘\"", "saved with each PR-follow record and compared when shown"),
        ("DarvisCore/TaskPRFollow.swift", "\"일꾼 없음\"", "saved with each PR-follow record and compared when shown"),
        ("DarvisCore/CourierKeys.swift", "\"Darvis 일꾼 키 넣기\"", "the --why text passed to the Estate Secret Courier"),
        ("DarvisHost/ConversationTools+Dispatch.swift", "ACP 일꾼 이름", "the dispatch tool's description sent to the model"),
    ]
    var found: [String] = []
    let roots = ["DarvisUI", "DarvisMac", "DarvisCore", "DarvisHost", "../iOS"]
    for root in roots {
        let dir = src.appendingPathComponent(root).standardized
        guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
        for case let file as URL in files where file.pathExtension == "swift" {
            let relative = root + "/" + file.path.dropFirst(dir.path.count + 1)
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if line.contains("// copy:prompt") || line.contains("// copy:fixture") { continue }
                // Settings search words and spoken aliases are never drawn; they keep the old words on purpose.
                if line.contains("keywords: \"") || line.contains("aliases: ") { continue }
                let code = line.range(of: "//").map { line[..<$0.lowerBound] } ?? line[...]
                guard old.contains(where: { code.contains($0) }) else { continue }
                if kept.contains(where: { relative == $0.file && code.contains($0.text) }) { continue }
                found.append("\(relative):\(number + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
    }
    try require(found.isEmpty, "ui-words: visible strings still say 일꾼 or 방울 (rename, or add to `kept` with why):\n"
                + found.joined(separator: "\n"))
    print("DARVIS_UI_WORDS_OK")
}
