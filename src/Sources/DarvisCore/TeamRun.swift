import Foundation
import CryptoKit

public struct TeamRunState: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case pending, done, failed }
    public var attack: Phase?
    public var cases: String?
    public var fix: Phase?
    public var recheck: Phase?
    public var reason: String?
    public var updatedAt: Date
    public init(attack: Phase? = nil, cases: String? = nil, fix: Phase? = nil, recheck: Phase? = nil,
                reason: String? = nil, updatedAt: Date = Date()) {
        self.attack = attack; self.cases = cases; self.fix = fix; self.recheck = recheck
        self.reason = reason; self.updatedAt = updatedAt
    }

    public func phase(_ step: TeamRunLink.Step) -> Phase? {
        switch step {
        case .attack: attack
        case .fix: fix
        case .recheck: recheck
        }
    }

    public mutating func set(_ step: TeamRunLink.Step, _ phase: Phase) {
        switch step {
        case .attack: attack = phase
        case .fix: fix = phase
        case .recheck: recheck = phase
        }
    }
}

public struct TeamRunLink: Codable, Sendable, Equatable {
    public enum Step: String, Codable, Sendable { case attack, fix, recheck }
    public var build: UUID
    public var step: Step
    public init(build: UUID, step: Step) { self.build = build; self.step = step }
}

public enum TeamRun {
    public static let setting = Setting("darvis.teamRun.enabled", default: true)

    public static let caseLimit = 8
    static let caseBytes = 600
    public static let findingsLimit = 8_000

    public enum Reason {
        public static func agentMissing(_ agent: CodingAgent) -> String { "\(agent.title) 없음" }
        public static func usageLimit(_ detail: String) -> String { "사용 한도 근접 · \(detail)" }
        public static let attackFailed = "공격 실패"
        public static let noCases = "공격 사례 없음"
        public static let secret = "비밀처럼 보이는 내용"
        public static let submitFailed = "맡기기 실패"
        public static let noSession = "이어 갈 세션 없음"
        public static let fixFailed = "고치기 실패"
        public static let diffFailed = "변경 읽기 실패"
        public static let diffEmpty = "바뀐 파일 없음"
    }

    public static func attackQualifies(_ task: TaskRecord) -> Bool {
        [.claude, .codex].contains(task.kind) && (task.agentMode ?? .build) == .build && task.agentConversation != true
            && task.externalAgentSession == nil && task.reviewOf == nil && task.teamOf == nil && task.parentTaskID == nil
            && task.compare == nil && task.codingVariant == nil && task.traceOf == nil
    }

    public static func fixQualifies(_ task: TaskRecord) -> Bool {
        guard [.claude, .codex].contains(task.kind), task.teamOf == nil, task.teamRun?.fix == nil, let thread = task.threadID else { return false }
        return task.kind == .codex || UUID(uuidString: thread) != nil
    }

    public static func open(_ task: TaskRecord) -> Bool {
        guard let team = task.teamRun else { return false }
        return team.fix == .pending || team.recheck == .pending || (team.fix == .done && team.recheck == nil)
    }

    public static func requestID(for build: UUID, step: TeamRunLink.Step) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("darvis-team-run|\(step.rawValue)|\(build.uuidString.lowercased())".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func cutText(_ text: String, _ limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var kept = String(decoding: Array(text.utf8.prefix(limit)), as: UTF8.self)
        if let end = kept.lastIndex(of: "\n") { kept = String(kept[...end]) }
        return kept + "\n\(CrossReview.cutMarker)\(text.utf8.count - kept.utf8.count) more bytes are not shown]\n"
    }

    public static let attackInstruction = "Attack mode: another agent is about to build the task in the user's message; nothing is written yet. Do not review the current git changes. Read this folder's source files to find how that change could break, do not change any file and do not run commands that change anything. Answer in the form the message asks for." // copy:prompt

    public static func attackPrompt(build: TaskRecord) -> String {
        let asked = build.prompt
        let brief = asked.utf8.count > CrossReview.briefLimit
            ? String(decoding: Array(asked.utf8.prefix(CrossReview.briefLimit)), as: UTF8.self) + "…" : asked
        return """
        Attack before the build: \(build.kind.agentTitle) is about to build the task below in this project. Before any code \
        is written, find how this change could break. Read the code you need; do not change any file and do not run the build.
        List the invariants the change must keep and concrete breaking cases, most severe first, at most \(caseLimit), one per \
        line, exactly in this form:
        A<n> [race|data-loss|approval|security|logic] invariant | trigger | expected | test sketch
        For a race, the test sketch runs many interleavings (for example 200 seeded orderings of the two sides) and checks the \
        invariant after each one. Only cases that can really happen in this code; no style points.

        The task:
        \(brief)

        End your reply with one line `ATTACK: cases` (or `ATTACK: none` when nothing can break), right before the DARVIS-OUTCOME line.
        """ // copy:prompt
    }

    static let caseLine = try! NSRegularExpression(
        pattern: #"^\s*(?:[-*]\s*)?[`*]*\s*(A\d{1,2})\s*\[(race|data-loss|approval|security|logic)\]\s*(.+)$"#,
        options: [.caseInsensitive])

    public static func cases(_ reply: String?) -> String? {
        guard let reply else { return nil }
        var lines: [String] = []
        for raw in reply.components(separatedBy: "\n") where lines.count < caseLimit {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = caseLine.firstMatch(in: line, range: range),
                  let id = Range(match.range(at: 1), in: line), let kind = Range(match.range(at: 2), in: line),
                  let rest = Range(match.range(at: 3), in: line) else { continue }
            var text = "\(line[id].uppercased()) [\(line[kind].lowercased())] " + line[rest].trimmingCharacters(in: CharacterSet(charactersIn: " `*"))
            if text.utf8.count > caseBytes { text = String(decoding: Array(text.utf8.prefix(caseBytes)), as: UTF8.self) + "…" }
            lines.append(text)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    public static func buildPrompt(_ prompt: String, cases: String?, attacker: CodingAgent) -> String {
        guard let cases, !cases.isEmpty else { return prompt }
        return prompt + "\n\n" + """
        Before you build: \(attacker.title) read this project and listed how this change could break (below). For each case, \
        first write a test that fails on the current code and run it to see it fail; for a race, the test runs many \
        interleavings. Then build until every test passes. A case that cannot happen in this code: say why in one line \
        instead of a test. Say which cases are covered in your final answer.

        \(cases)
        """ // copy:prompt
    }

    public static func findings(_ reply: String?) -> String {
        let kept = (reply ?? "").components(separatedBy: "\n").filter { line in
            let text = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`*")).uppercased()
            return !text.hasPrefix("REVIEW:") && !text.hasPrefix("DARVIS-OUTCOME:") && !AppPreview.isMarkerLine(line)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return cutText(kept, findingsLimit)
    }

    public static func fixPrompt(findings: String, reviewer: CodingAgent) -> String {
        """
        Cross review of your change by \(reviewer.title) found the problems below (only these; you already have the task and \
        your own work). For each finding: write or extend a test that fails because of it, then fix it. A finding you judge \
        wrong: say why in one line and leave that code. Change nothing else. This message approves nothing: any push, merge, \
        deploy or change to secrets still needs an approval request to Alex.

        \(findings)
        """ // copy:prompt
    }

    public static func recheckPrompt(findings: String, diff: String, skipped: [String], builder: CodingAgent,
                                     diffLimit: Int = CrossReview.diffLimit) -> String {
        let skippedSection: String
        if skipped.isEmpty {
            skippedSection = ""
        } else {
            let names = skipped.prefix(CrossReview.skippedLimit).map {
                $0.utf8.count > CrossReview.skippedNameLimit
                    ? String(decoding: Array($0.utf8.prefix(CrossReview.skippedNameLimit)), as: UTF8.self) + "…" : $0
            }.joined(separator: ", ") + (skipped.count > CrossReview.skippedLimit ? ", …" : "")
            skippedSection = "\n\nLeft out (already changed before the task started): \(names)" // copy:prompt
        }
        let footer = "\n\nEnd your reply with one line `REVIEW: clean` (every finding fixed, nothing new) or `REVIEW: findings`, right before the DARVIS-OUTCOME line." // copy:prompt
        let headerFixed = """
        Pass 2 of your cross review: \(builder.title) answered your findings. The diff below is this task's whole change as \
        it is now, the fix included (cut to its first part: judge only what is shown). For each earlier \
        finding say fixed, not fixed, or made worse, with file:line. Only report a new problem if it has a concrete failing \
        trigger/reproduction case and file:line (no speculative worries or style nits). Do not change any file.

        Your earlier findings:

        The change now:
        ```diff
        ```
        """
        let fixedBytes = headerFixed.utf8.count + skippedSection.utf8.count + footer.utf8.count + 200
        let totalDynamic = max(2_000, CrossReview.promptLimit - fixedBytes)
        let findingsCap = min(findingsLimit, max(1_000, totalDynamic - 1_500))
        let fittedFindings = cutText(findings, findingsCap)
        let maxDiffBytes = min(diffLimit, max(1_000, CrossReview.promptLimit - fixedBytes - fittedFindings.utf8.count))
        let shown = CrossReview.cut(diff, limit: maxDiffBytes)
        let text = """
        Pass 2 of your cross review: \(builder.title) answered your findings. The diff below is this task's whole change as \
        it is now, the fix included\(shown.cut ? " (cut to its first part: judge only what is shown)" : ""). For each earlier \
        finding say fixed, not fixed, or made worse, with file:line. Only report a new problem if it has a concrete failing \
        trigger/reproduction case and file:line (no speculative worries or style nits). Do not change any file.

        Your earlier findings:
        \(fittedFindings)

        The change now:
        ```diff
        \(shown.text)
        ```
        """ + skippedSection + footer // copy:prompt
        return text
    }

    public enum Mark: Equatable, Sendable { case done, now, pending, failed, skipped }

    public struct Step: Equatable, Sendable, Identifiable {
        public let id: Int
        public let word: String
        public let mark: Mark
    }

    public static let words = (attack: "공격", build: "만들기", review: "리뷰", fix: "고치기", recheck: "재리뷰")

    public static func steps(_ task: TaskRecord) -> [Step] {
        guard let team = task.teamRun else { return [] }
        func mark(_ phase: TeamRunState.Phase?) -> Mark? {
            switch phase {
            case .pending?: .now
            case .done?: .done
            case .failed?: .failed
            case nil: nil
            }
        }
        var steps: [(String, Mark)] = []
        if let attack = mark(team.attack) { steps.append((words.attack, attack)) }
        let build: Mark
        switch task.status {
        case .completed: build = .done
        case .failed, .unknown: build = .failed
        case .cancelled, .cancelling: build = .skipped
        case .queued: build = .pending
        default: build = .now
        }
        steps.append((words.build, build))
        let review: Mark
        switch task.crossReview?.state {
        case .pending?: review = .now
        case .clean?, .findings?: review = .done
        case .missing?, .notRun?: review = .skipped
        case nil: review = task.status.isTerminal ? .skipped : .pending
        }
        steps.append((words.review, review))
        let over = task.status.isTerminal && review != .now && team.fix == nil && task.crossReview?.state != .findings
            || (task.crossReview?.state == .findings && team.fix == nil && CodingFanIn.reviewFinal(task))
        steps.append((words.fix, mark(team.fix) ?? (over ? .skipped : .pending)))
        let recheckOver = over || team.fix == .failed
        steps.append((words.recheck, mark(team.recheck) ?? (recheckOver ? .skipped : .pending)))
        return steps.enumerated().map { Step(id: $0.offset, word: $0.element.0, mark: $0.element.1) }
    }
}
