import Foundation

public enum CanvasLineOutcome: Equatable, Sendable {
    case trace(CanvasMark)
    case draft(words: String, marks: [CanvasMark])
    case continueJob(jobID: String, text: String, appMark: CanvasMark?)
    case continueCard(cardID: String, text: String)
    case desk(String)
    case unchanged(String)
    case gone
}

public enum CanvasLineRoute {
    static let draftPatterns = [
        #"(?:나중에|이따가|다음에)\s*(?:\S+\s*){0,2}?(?:해|하자|할게|하기|고쳐|고치|봐|보자|볼게|만들)"#,
        #"카드로\s*(?:만들|남겨|남기|올려|적어|써)"#, #"이것도\s*(?:나중에\s*)?해야"#, #"보드에\s*(?:올려|적어|남겨)"#,
    ]

    public static func asksDraft(_ words: String) -> Bool {
        guard !asksGrouping(words) else { return false }
        return draftPatterns.contains { words.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    public static func asksGrouping(_ words: String) -> Bool {
        words.range(of: #"(?:초안(?:을|들을)?\s*)?카드로\s*(?:정리|묶어|모아)"#, options: .regularExpression) != nil
    }

    public static func decide(_ words: String, marks: [CanvasMark], liveNodes: Set<String>, liveJobs: [String: String],
                              cards: Set<String> = [], goneFrames: [String: String] = [:]) -> CanvasLineOutcome {
        guard !marks.isEmpty else { return asksDraft(words) ? .draft(words: words, marks: []) : .unchanged(words) }
        guard marks.allSatisfy({ liveNodes.contains($0.nodeID) }) else { return .gone }
        if CodeTrace.asks(words), let app = marks.first(where: { $0.kind == .app }) { return .trace(app) }
        if asksDraft(words) { return .draft(words: words, marks: marks) }
        var jobs: [String] = [], cardIDs: [String] = [], loose = false
        var named: [CanvasMark] = []
        for mark in marks {
            switch mark.kind {
            case .page, .turn, .work: continue
            case .card:
                guard cards.contains(mark.nodeID), mark.nodeID.hasPrefix("card-") else { loose = true; continue }
                let id = String(mark.nodeID.dropFirst("card-".count))
                if !cardIDs.contains(id) { cardIDs.append(id) }
            case .agent, .app, .box:
                if let job = liveJobs[mark.nodeID] {
                    if !jobs.contains(job) { jobs.append(job) }
                } else {
                    loose = true
                    if mark.kind == .app, let name = goneFrames[mark.nodeID] {
                        var renamed = mark
                        renamed.name = name
                        named.append(renamed)
                        continue
                    }
                }
            }
            named.append(mark)
        }
        let renamedMarks = marks.map { mark in named.first { $0.id == mark.id } ?? mark }
        let text = CanvasMark.text(words, marks: renamedMarks)
        if !loose, jobs.count + cardIDs.count == 1 {
            if let job = jobs.first {
                return .continueJob(jobID: job, text: text, appMark: marks.first { $0.kind == .app && liveJobs[$0.nodeID] == job })
            }
            return .continueCard(cardID: cardIDs[0], text: text)
        }
        return .desk(text)
    }

    public static func chip(_ outcome: CanvasLineOutcome, newJob: String? = nil) -> String? {
        switch outcome {
        case .trace: "코드 찾는 중"
        case .draft: "초안 +1"
        case .continueJob(let job, _, _): "\(job)번에 이어서"
        case .continueCard: "카드 고치는 중"
        case .desk, .unchanged: newJob.map { "새 작업 \($0)번" }
        case .gone: nil
        }
    }

    public static let chatChip = "대화"
}

public struct CanvasDraft: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var words: String
    public var marks: [String]
    public var nodeID: String?
    public var jobTitle: String?
    public var folder: String?
    public var branch: String?
    public var lastResult: String?
    public var context: String?
    public var createdAt: Date

    public static let contextLimit = 600

    public init(id: UUID = UUID(), words: String, marks: [String] = [], nodeID: String? = nil, jobTitle: String? = nil,
                folder: String? = nil, branch: String? = nil, lastResult: String? = nil, context: String? = nil, createdAt: Date = Date()) {
        self.id = id; self.words = words; self.marks = marks; self.nodeID = nodeID; self.jobTitle = jobTitle
        self.folder = folder; self.branch = branch; self.lastResult = lastResult; self.context = context; self.createdAt = createdAt
    }

    public static func branch(in folder: String) -> String? {
        let root = URL(fileURLWithPath: folder)
        var gitDir = root.appendingPathComponent(".git")
        if let pointer = try? String(contentsOf: gitDir, encoding: .utf8), pointer.hasPrefix("gitdir:") {
            let path = pointer.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            gitDir = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        }
        guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8),
              head.hasPrefix("ref: refs/heads/") else { return nil }
        return String(head.dropFirst("ref: refs/heads/".count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var lines: [String] {
        var out = ["- " + words.split(whereSeparator: \.isNewline).joined(separator: " ")]
        out += marks.map { "  - " + $0 }
        if let jobTitle { out.append("  - 작업: " + jobTitle) } // copy:prompt
        if let folder, !folder.isEmpty { out.append("  - 폴더: " + folder) } // copy:prompt
        if let branch, !branch.isEmpty { out.append("  - 브랜치: " + branch) } // copy:prompt
        if let lastResult, !lastResult.isEmpty { out.append("  - 마지막 결과: " + lastResult) } // copy:prompt
        if let context, !context.isEmpty { out += context.split(whereSeparator: \.isNewline).map { "  " + $0 } }
        return out
    }
}

public struct CanvasCardBatch: Codable, Sendable, Equatable {
    public struct Card: Codable, Sendable, Equatable, Identifiable {
        public var id: String { requestID }
        public var requestID: String
        public var draftIDs: [UUID]
        public var title: String
        public var body: String
    }

    public var key: String
    public var cards: [Card]

    public static let titleLimit = 120

    public static func make(board: CanvasBoard, drafts: [CanvasDraft]) -> CanvasCardBatch? {
        guard !drafts.isEmpty else { return nil }
        let key = "\(board.id.uuidString.prefix(8).lowercased())-" + String(StableHash.fnv1a(drafts.map(\.id.uuidString).sorted().joined(separator: ",")), radix: 16)
        var groups: [(key: String, drafts: [CanvasDraft])] = []
        for draft in drafts.sorted(by: { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id.uuidString < $1.id.uuidString }) {
            let group = draft.nodeID ?? draft.id.uuidString
            if let index = groups.firstIndex(where: { $0.key == group }) { groups[index].drafts.append(draft) }
            else { groups.append((group, [draft])) }
        }
        let cards = groups.map { group -> Card in
            let first = group.drafts[0]
            let request = "darvis-\(key)-\(first.id.uuidString.prefix(8).lowercased())"
            let flat = first.words.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            let title = flat.count > titleLimit ? String(flat.prefix(titleLimit - 1)) + "…" : (flat.isEmpty ? board.name : flat)
            let node = group.drafts.compactMap(\.jobTitle).first
            let body = """
            ## Context
            Darvis 캔버스 보드 "\(board.name)"\(board.folder.isEmpty ? "" : " (\(board.folder))")에서 펜으로 짚고 남긴 초안이에요.\(node.map { " 짚은 작업: \($0)." } ?? "")

            ## State
            \(group.drafts.flatMap(\.lines).joined(separator: "\n"))

            ## Next
            초안의 일을 해요. 짚은 작업이 있으면 그 결과에서 이어서 해요.

            Darvis 초안: \(request)
            """ // copy:prompt
            return Card(requestID: request, draftIDs: group.drafts.map(\.id), title: title, body: body)
        }
        return CanvasCardBatch(key: key, cards: cards)
    }
}

public struct CanvasCardFixPlan: Equatable, Sendable {
    public var card: String
    public var source: String
    public var pushTo: String
    public var ownBranch: Bool
    public var worktree: String
    public var localBranch: String

    public static let prefix = "darvis-card-"

    public static func make(card: String, status: String, claimedBy: String?, prHead: String?, prOpen: Bool, base: String,
                            stamp: String) -> CanvasCardFixPlan? {
        let slug = card.lowercased().replacingOccurrences(of: #"[^a-z0-9.-]+"#, with: "-", options: .regularExpression)
        let validStamp = !stamp.isEmpty && !stamp.contains("..") && stamp != "."
            && stamp.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        guard !slug.isEmpty, slug != ".", slug != "..", !slug.contains(".."), validStamp else { return nil }
        let claim = claimedBy?.trimmingCharacters(in: .whitespaces) ?? ""
        let live = status == "doing" && !claim.isEmpty && !claim.lowercased().hasPrefix("darvis")
        let head = prOpen ? prHead?.trimmingCharacters(in: .whitespaces) : nil
        let source = (head?.isEmpty == false ? head : nil) ?? base
        let own = "darvis/fix-\(slug)-\(stamp)"
        let pushTo = live ? own : (head?.isEmpty == false ? head! : "darvis/\(slug)")
        guard !source.isEmpty, !isProtected(pushTo, base: base) else { return nil }
        return CanvasCardFixPlan(card: card, source: source, pushTo: pushTo, ownBranch: live,
                                 worktree: "\(prefix)\(slug)-\(stamp)", localBranch: "darvis/local-\(slug)-\(stamp)")
    }

    public static func isProtected(_ branch: String, base: String) -> Bool {
        let name = branch.lowercased()
        return name.isEmpty || name == base.lowercased() || ["main", "master", "trunk", "develop"].contains(name) || name.hasPrefix("release")
    }

    public func jobText(_ text: String, title: String) -> String {
        """
        \(text)

        Dasks 카드 \(card) (\(title))의 브랜치 \(source)에서 코드를 고쳐 줘. 이 폴더가 그 브랜치의 작업 공간이에요. 커밋은 해도 되고, 푸시는 Darvis가 해요.
        """ // copy:prompt
    }

    public func conclusion(change: String, commit: String?, check: String) -> String {
        var lines = ["Darvis 통화에서 고침: \(change)"] // copy:prompt
        if let commit { lines.append("브랜치: \(pushTo)@\(commit.prefix(10))") } // copy:prompt
        else { lines.append("브랜치: \(pushTo) (새 커밋 없음)") } // copy:prompt
        lines.append("확인: \(check)") // copy:prompt
        if ownBranch, commit != nil { lines.append("다른 세션이 이 카드를 짓는 중이라 카드 브랜치에는 올리지 않았어요. 가져가려면 \(pushTo)를 쓰세요.") } // copy:prompt
        return lines.joined(separator: "\n")
    }
}
