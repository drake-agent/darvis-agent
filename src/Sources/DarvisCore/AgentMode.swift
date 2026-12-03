import Foundation

public enum AgentMode: String, Codable, Sendable, CaseIterable {
    case plan, review, build

    public var title: String {
        switch self {
        case .plan: "계획"
        case .review: "리뷰"
        case .build: "만들기"
        }
    }

    public var isReadOnly: Bool { self != .build }

    public func instruction(for kind: TaskKind) -> String? {
        switch self {
        case .build: return nil
        case .plan:
            return "Plan mode: read the project and reply with a numbered plan: the files to change, the steps, the risks and how to check the result. Do not change any file and do not run commands that change anything."
        case .review where kind == .claude || kind == .acp:
            return "Review mode: review the code or the diff the user's message gives (or, if none, the project's main source files) by reading it. Reply with findings, most severe first, each with file:line and why it is wrong. You cannot run git or any command and must not change any file."
        case .review:
            return "Review mode: when the user's message gives a diff, review exactly that diff and nothing else in the folder; otherwise review the uncommitted changes to tracked files against HEAD and, when the branch has an upstream, the commits not on it. Reply with findings, most severe first, each with file:line and why it is wrong. Do not change any file."
        }
    }

    public static func leading(in instruction: String) -> (mode: AgentMode, rest: String)? {
        let pattern = #"^(계획|플랜|plan|리뷰|검토|review|만들기|빌드|build)\s*(모드|mode)(?:\s*(?:으로|로)(?![A-Za-z0-9_가-힣]))?(?![A-Za-z0-9_가-힣])\s*[:,：]?\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: instruction, range: NSRange(instruction.startIndex..., in: instruction)),
              let whole = Range(match.range, in: instruction), let name = Range(match.range(at: 1), in: instruction) else { return nil }
        let mode: AgentMode
        switch instruction[name].lowercased() {
        case "계획", "플랜", "plan": mode = .plan
        case "리뷰", "검토", "review": mode = .review
        default: mode = .build
        }
        let rest = instruction[whole.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : (mode, rest)
    }

    public static func continues(_ picked: AgentMode, parent: AgentMode?) -> Bool { picked == (parent ?? .build) }

    public static func stored(_ raw: String?) -> AgentMode? {
        guard let raw, let mode = AgentMode(rawValue: raw), mode != .build else { return nil }
        return mode
    }
}
