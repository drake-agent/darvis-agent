import Foundation

public struct AgentCommand: Sendable, Equatable {
    public let kind: TaskKind
    public let instruction: String
    public let startsNewSession: Bool
    public let isConversation: Bool
    public let mode: AgentMode?

    static let claudeNames = AppCatalog.claude.names(for: .agent)
    static let codexNames = AppCatalog.codex.names(for: .agent)

    public static func parse(_ prompt: String) throws -> AgentCommand? {
        let blockers: Set<RequestRoute.Step> = RequestRoute.namesCodingWorker(prompt) ? [.agentApp] : [.textOnly, .launchableApp, .agentApp]
        guard RequestRoute.first(prompt, among: blockers) == nil else { return nil }
        let claude = claudeNames.joined(separator: "|"), codex = codexNames.joined(separator: "|")
        let either = #"\s*(?:랑|와|하고|또는|or|and)\s*"#
        if prompt.range(of: #"^\s*(?:(?:"# + claude + ")" + either + "(?:" + codex + ")|(?:" + codex + ")" + either + "(?:" + claude + "))",
                        options: [.regularExpression, .caseInsensitive]) != nil {
            throw DarvisError.unsupported("Claude·Codex 중 하나만 지정")
        }
        let pattern = #"^\s*(?:(?:ask|tell|call)\s+)?("# + claude + "|" + codex + #")(?:\s*(?:코드|code))?(?:(?:에서|에게|한테|로|으로)\s*|\s*[:：]\s*|\s+(?:to\s+)?)(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)),
              let name = Range(match.range(at: 1), in: prompt), let body = Range(match.range(at: 2), in: prompt) else { return nil }
        let kind: TaskKind = claudeNames.contains(prompt[name].lowercased()) ? .claude : .codex
        var instruction = String(prompt[body]).trimmingCharacters(in: .whitespacesAndNewlines)
        let nameEnd = Range(match.range(at: 1), in: prompt)!.upperBound
        let separator = prompt[nameEnd..<body.lowerBound].replacingOccurrences(of: #"(?i)\s*(?:코드|code)"#, with: "", options: .regularExpression)
        if separator.allSatisfy(\.isWhitespace), instruction.range(of: #"^(?:앱|어플|애플리케이션|창|화면|윈도우|데스크톱|데스크탑|app|window|desktop)(?:\b|[을를이가은는에의도서]|\s|$)"#,
                             options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        guard instruction.range(of: #"^(?:불러\s*줘|호출해\s*줘|열어\s*줘)[.!?\s]*$"#, options: .regularExpression) == nil else {
            throw DarvisError.unsupported("맡길 일 없음 · 예: ‘클로드한테 오늘 날씨 물어봐’")
        }
        let startsNew = instruction.range(of: #"^(?:(?:새\s*)?(?:세션|대화)\s*(?:열어서|열고|시작해서|시작하고)|new\s+(?:session|chat)\s*[:,]?)\s*"#, options: [.regularExpression, .caseInsensitive])
        if let startsNew { instruction.removeSubrange(startsNew) }
        if let prefix = instruction.range(of: #"^(?:불러서|불러|호출해서)\s*"#, options: .regularExpression) { instruction.removeSubrange(prefix) }
        instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        try CodexPromptDraft(original: prompt, text: instruction).validate()
        let named = AgentMode.leading(in: instruction)
        let namesChanges = named.map {
            $0.rest.range(of: #"(?:브랜치|변경|diff|\bbranch\b|\bPR\b|pull request|풀\s*리퀘)"#, options: [.regularExpression, .caseInsensitive]) != nil
        } ?? false
        let isConversation = !CodingCommand.requiresProject(instruction) && !namesChanges
        let mode = isConversation ? nil : named
        return .init(kind: kind, instruction: mode?.rest ?? instruction, startsNewSession: startsNew != nil,
                     isConversation: isConversation, mode: mode?.mode)
    }
}
