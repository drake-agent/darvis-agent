import Foundation
import CryptoKit

public struct BuildStart: Codable, Sendable, Equatable {
    public var directory: String
    public var head: String
    public var dirty: [String]
    public var worktree: Bool
    public var absent: [String]?
    public var editLines: [String]?
    public var branch: String?
    public init(directory: String, head: String, dirty: [String], worktree: Bool, absent: [String]? = nil, editLines: [String]? = nil,
                branch: String? = nil) {
        self.directory = directory; self.head = head; self.dirty = dirty; self.worktree = worktree; self.absent = absent
        self.editLines = editLines; self.branch = branch
    }
}

public struct CrossReviewState: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case pending, clean, findings, missing, notRun }
    public var state: State
    public var reason: String?
    public var reviewTaskID: UUID?
    public var updatedAt: Date
    public var partial: Bool?
    public var diffHash: String?
    public var cachedFrom: UUID?
    public init(state: State, reason: String? = nil, reviewTaskID: UUID? = nil, updatedAt: Date = Date(),
                partial: Bool? = nil, diffHash: String? = nil, cachedFrom: UUID? = nil) {
        self.state = state; self.reason = reason; self.reviewTaskID = reviewTaskID; self.updatedAt = updatedAt
        self.partial = partial; self.diffHash = diffHash; self.cachedFrom = cachedFrom
    }
}

public enum CrossReview {
    public static let diffLimit = 16_000
    public static let briefLimit = 3_000
    static let skippedLimit = 20
    public static let promptLimit = 23_000
    static let skippedNameLimit = 200
    public static let cutMarker = "[cut: "

    public static let cacheVersion = "v2-repro"

    public enum Reason {
        public static func agentMissing(_ agent: CodingAgent) -> String { "\(agent.title) 없음" }
        public static func usageLimit(_ detail: String) -> String { "사용 한도 근접 · \(detail)" }
        public static let folderGone = "작업 공간 없음"
        public static let noStart = "시작 상태 기록 없음"
        public static let diffEmpty = "바뀐 파일 없음"
        public static let diffFailed = "변경 읽기 실패"
        public static let secret = "비밀처럼 보이는 내용"
        public static let startFileMoved = "시작 전 바뀐 내용 섞임"
        public static let submitFailed = "맡기기 실패"
    }

    public static func usageAgent(for agent: CodingAgent) -> UsageAgent {
        switch agent {
        case .claude: .claude
        case .codex: .codex
        }
    }

    public static func cacheKey(reviewer: CodingAgent, projectPath: String?, baseHead: String,
                                taskPrompt: String, diff: String, skipped: [String]) -> String {
        let project = (projectPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let skippedSorted = skipped.sorted().joined(separator: "\0")
        var hasher = SHA256()
        for part in [cacheVersion, reviewer.rawValue, project, baseHead, taskPrompt, skippedSorted, diff] {
            var len = UInt64(part.utf8.count).bigEndian
            hasher.update(data: Data(bytes: &len, count: MemoryLayout<UInt64>.size))
            hasher.update(data: Data(part.utf8))
        }
        return Data(hasher.finalize()).hex
    }

    public static func qualifies(_ task: TaskRecord) -> Bool {
        task.kind.isCodingAgent && task.kind != .acp && (task.agentMode ?? .build) == .build && task.agentConversation != true
            && task.externalAgentSession == nil && task.reviewOf == nil && task.teamOf == nil && task.compare == nil
            && task.status == .completed && task.agentOutcome == .succeeded
    }

    public static func reviewer(of kind: TaskKind) -> CodingAgent { kind == .claude ? .codex : .claude }

    public static func requestID(for build: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("darvis-cross-review|\(build.uuidString.lowercased())".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static let marker = "REVIEW:"

    public static func verdict(_ text: String?) -> CrossReviewState.State {
        guard let last = text?.components(separatedBy: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !AppPreview.isMarkerLine($0) }) else { return .missing }
        let line = last.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`*"))
        guard line.uppercased().hasPrefix(marker) else { return .missing }
        switch line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased() {
        case "clean": return .clean
        case "findings": return .findings
        default: return .missing
        }
    }

    public static func cut(_ diff: String, limit: Int = diffLimit) -> (text: String, cut: Bool) {
        let limit = max(0, limit)
        guard diff.utf8.count > limit else { return (diff, false) }
        var kept = String(decoding: Array(diff.utf8.prefix(limit)), as: UTF8.self)
        if let end = kept.lastIndex(of: "\n") { kept = String(kept[...end]) }
        let left = diff.utf8.count - kept.utf8.count
        return (kept + "\n\(cutMarker)\(left) more bytes of the diff are not shown]\n", true)
    }

    public static func prompt(build: TaskRecord, diff: String, skipped: [String], diffLimit limit: Int = diffLimit) -> String {
        let asked = build.prompt
        let brief = asked.utf8.count > briefLimit ? String(decoding: Array(asked.utf8.prefix(briefLimit)), as: UTF8.self) + "…" : asked
        let shown = cut(diff, limit: limit)
        var text = """
        Cross review: \(build.kind.agentTitle) finished the task below and said it succeeded. Review only the change in the \
        diff below\(shown.cut ? " (cut to its first part: judge only what is shown and say that the rest was not seen)" : ", which is everything this task changed"); \
        the files in this folder may not have it yet, and other uncommitted changes in this folder are not part of the review. \
        You do not need git or a shell. Report only concrete defects (correctness, data loss, race, security, or spec violation), \
        most severe first: every finding MUST include file:line, a concrete failing trigger or minimal reproduction case (not \
        speculation), why it is wrong, and what is expected. Omit style nits and unverified worries; if no finding has a concrete \
        trigger, report clean. Do not change any file.

        The task it was given:
        \(brief)

        The diff:
        ```diff
        \(shown.text)
        ```
        """
        if !skipped.isEmpty {
            let names = skipped.prefix(skippedLimit).map { $0.utf8.count > skippedNameLimit ? String(decoding: Array($0.utf8.prefix(skippedNameLimit)), as: UTF8.self) + "…" : $0 }
                .joined(separator: ", ") + (skipped.count > skippedLimit ? ", …" : "")
            text += "\n\nLeft out (already changed before the task started, not part of this review): \(names)"
        }
        text += "\n\nEnd your reply with one line `REVIEW: clean` (no finding) or `REVIEW: findings`, right before the DARVIS-OUTCOME line."
        if text.utf8.count > promptLimit, limit > 1_000 {
            return prompt(build: build, diff: diff, skipped: skipped, diffLimit: max(1_000, limit - (text.utf8.count - promptLimit) - 200))
        }
        return text
    }

    public static func credentialFile(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        let folders: Set<String> = [".ssh", ".docker", ".aws", ".kube", ".gnupg", ".azure", ".gcloud", ".config/gcloud"]
        let names: Set<String> = [".npmrc", ".netrc", ".pypirc", ".git-credentials", ".dockercfg", "credentials", "credentials.json",
                                  "auth.json", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", ".envrc", "secrets.json", "service-account.json"]
        let extensions = [".pem", ".key", ".p12", ".pfx", ".p8", ".keystore", ".jks", ".mobileprovision", ".kdbx"]
        return parts.contains(where: folders.contains) || names.contains(name) || name == ".env" || name.hasPrefix(".env.")
            || extensions.contains(where: name.hasSuffix)
    }

    public static let editLineLimit = 5_000

    public static func lineKey(_ line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.count >= 16 else { return nil }
        return String(Data(text.utf8).sha256Hex.prefix(16))
    }

    public static func carriesStartEdits(_ diff: String, editLines: [String]?) -> Bool {
        let edits = Set(editLines ?? [])
        guard !edits.isEmpty else { return false }
        return Set(addedLines(diff).compactMap(lineKey).filter(edits.contains)).count >= 2
    }

    public static func addedLines(_ diff: String) -> [String] {
        diff.components(separatedBy: "\n").filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.map { String($0.dropFirst()) }
    }

    public static func credentialText(_ diff: String) -> Bool {
        let pattern = SecretText.configCredentialPattern
        return diff.range(of: pattern, options: .regularExpression) != nil
    }

    public static func shownLine(_ task: TaskRecord) -> String? {
        guard let review = task.crossReview else { return nil }
        let agent = reviewer(of: task.kind).title + (task.teamRun?.recheck == .done ? " " + TeamRun.words.recheck : " 리뷰")
        let cachedSuffix = review.cachedFrom != nil ? " · 캐시" : ""
        switch review.state {
        case .pending: return "\(agent) 중"
        case .clean: return "\(agent) · 문제 없음" + (review.partial == true ? " · 일부만 봄" : "") + cachedSuffix
        case .findings: return "\(agent) · 지적 있음" + cachedSuffix
        case .missing: return "\(agent) 판정 없음"
        case .notRun: return "리뷰 안 함" + (review.reason.map { " · " + $0 } ?? "")
        }
    }
}
