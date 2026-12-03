import Foundation

public struct TaskPRFile: Codable, Sendable, Equatable, Identifiable {
    public var path: String
    public var additions: Int
    public var deletions: Int
    public var id: String { path }
    public init(path: String, additions: Int, deletions: Int) { self.path = path; self.additions = additions; self.deletions = deletions }
}

public struct TaskPRDetail: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable {
        case open, draft, merged, closed
        public var word: String {
            switch self {
            case .open: "열림"
            case .draft: "초안"
            case .merged: "머지됨"
            case .closed: "닫힘"
            }
        }
    }
    public var repo: String
    public var number: Int
    public var title: String?
    public var url: String?
    public var state: State?
    public var headSHA: String?
    public var passed: Int
    public var failed: Int
    public var running: Int
    public var files: [TaskPRFile]
    public var fileCount: Int
    public var mergeBlock: String?
    public var unavailable: Bool
    public var additions: Int?
    public var deletions: Int?
    public var commitCount: Int?
    public var review: String?
    public var lanes: [TaskCILane]?
    public var ciFailed: Bool?
    public var id: String { "\(repo)#\(number)" }

    public init(repo: String, number: Int, title: String? = nil, url: String? = nil, state: State? = nil, headSHA: String? = nil,
                passed: Int = 0, failed: Int = 0, running: Int = 0, files: [TaskPRFile] = [], fileCount: Int = 0,
                mergeBlock: String? = nil, unavailable: Bool = false) {
        self.repo = repo; self.number = number; self.title = title; self.url = url; self.state = state; self.headSHA = headSHA
        self.passed = passed; self.failed = failed; self.running = running; self.files = files; self.fileCount = fileCount
        self.mergeBlock = mergeBlock; self.unavailable = unavailable
    }

    public static func unavailable(repo: String, number: Int) -> TaskPRDetail {
        TaskPRDetail(repo: repo, number: number, mergeBlock: TaskMergeRule.Reason.unreadable, unavailable: true)
    }

    public var offersMerge: Bool {
        !unavailable && mergeBlock == nil && state == .open && TaskMergeRule.isRepo(repo) && headSHA.map(TaskMergeRule.isSHA) == true
    }
    public var shortHead: String { String((headSHA ?? "").prefix(7)) }

    public var scope: String? {
        guard let title, let range = title.range(of: ": "), range.lowerBound > title.startIndex else { return nil }
        return String(title[..<range.lowerBound])
    }
    public var shortTitle: String? {
        guard let title, let range = title.range(of: ": "), range.lowerBound > title.startIndex else { return title }
        return String(title[range.upperBound...])
    }
    public var showsCICard: Bool { ciFailed == true && lanes?.count == TaskCILane.letters.count }
    public var offersRerun: Bool {
        !unavailable && showsCICard && (state == .open || state == .draft) && repo == TaskCIRerunRule.repo
            && headSHA.map(TaskMergeRule.isSHA) == true
    }
}

public struct TaskCILane: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case passed, failed, running, unknown }
    public var letter: String
    public var state: State
    public var modes: [String]
    public var id: String { letter }
    public init(letter: String, state: State, modes: [String] = []) { self.letter = letter; self.state = state; self.modes = modes }

    public static let letters = ["A", "B", "C", "D", "E", "F"]
    public static let maxModes = 8
    public static func name(_ letter: String) -> String {
        switch letter {
        case "A": "기본 묶음"
        case "B": "통화·코딩"
        case "C": "저장 데이터"
        case "D": "기타 모드 1"
        case "E": "기타 모드 2"
        case "F": "파이썬"
        default: letter
        }
    }
    public static func all(_ state: State) -> [TaskCILane] { letters.map { TaskCILane(letter: $0, state: state) } }
}

public enum TaskCILanes {
    public static func parse(_ messages: [String], laneOf: [String: String] = [:]) -> [TaskCILane]? {
        let summary = messages.last(where: { $0.hasPrefix(summaryPrefix) })
        var red = Set<String>()
        if let summary {
            for entry in summary.dropFirst(summaryPrefix.count).split(whereSeparator: { $0 == " " || $0 == "," }) {
                if entry == "--reading-focus(marker)" { red.insert("B"); continue }
                let name = entry.split(separator: "(").first.map(String.init) ?? ""
                if let letter = summaryLanes[name] { red.insert(letter) }
            }
        } else {
            for message in messages {
                if let mode = named(message, "mode failed: "), let letter = laneOf[mode] { red.insert(letter) }
                else if named(message, "pin failed: ") != nil { red.insert("C") }
                else if named(message, "python suite failed: ") != nil { red.insert("F") }
            }
        }
        guard !red.isEmpty else { return nil }
        var modes: [String: [String]] = [:]
        func add(_ mode: String, to letter: String?) {
            guard let letter, red.contains(letter), !mode.isEmpty, modes[letter, default: []].count < TaskCILane.maxModes,
                  !modes[letter, default: []].contains(mode) else { return }
            modes[letter, default: []].append(mode)
        }
        let modeLanes = red.intersection(["B", "D", "E"])
        for message in messages {
            if let mode = named(message, "mode failed: ") {
                add(mode, to: modeLanes.count == 1 ? modeLanes.first : laneOf[mode])
            } else if let pin = named(message, "pin failed: ") {
                add(pin, to: "C")
            } else if let suite = named(message, "python suite failed: ") {
                add(suite, to: "F")
            }
        }
        let others: TaskCILane.State = summary == nil ? .unknown : .passed
        return TaskCILane.letters.map { TaskCILane(letter: $0, state: red.contains($0) ? .failed : others, modes: modes[$0] ?? []) }
    }

    public static func needsLaneLists(_ messages: [String]) -> Bool {
        guard messages.contains(where: { $0.hasPrefix("mode failed: ") }) else { return false }
        guard let lanes = parse(messages), messages.contains(where: { $0.hasPrefix(summaryPrefix) }) else { return true }
        return lanes.filter { ["B", "D", "E"].contains($0.letter) && $0.state == .failed }.count > 1
    }

    public static func laneLists(_ ciYAML: String) -> [String: String] {
        var map: [String: String] = [:]
        for (letter, list) in [("B", "lane_b_modes=("), ("D", "lane_d_modes=("), ("E", "lane_e_modes=(")] {
            guard let start = ciYAML.range(of: list), let end = ciYAML[start.upperBound...].firstIndex(of: ")") else { continue }
            for word in ciYAML[start.upperBound..<end].split(whereSeparator: \.isWhitespace) where word.hasPrefix("--") {
                map[String(word)] = letter
            }
        }
        return map
    }

    static let summaryPrefix = "selftests failed:"
    static let summaryLanes = ["default": "A", "lane-b": "B", "pins": "C", "lane-d": "D", "lane-e": "E", "python": "F"]

    static func named(_ message: String, _ prefix: String) -> String? {
        guard message.hasPrefix(prefix) else { return nil }
        let rest = message.dropFirst(prefix.count)
        let name = rest.split(separator: " ").first.map(String.init) ?? ""
        return name.isEmpty ? nil : name
    }
}

public enum TaskPRReview {
    public static func line(_ body: String?) -> String? {
        guard let body else { return nil }
        let verdicts = body.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("verdict: ") }
        guard let last = verdicts.last else { return nil }
        let rest = last.dropFirst("verdict: ".count)
        if rest.hasPrefix("clean") { return "리뷰 통과" }
        if rest.hasPrefix("open") {
            if let range = rest.range(of: #"blocking: (\d+)"#, options: .regularExpression),
               let count = Int(rest[range].dropFirst("blocking: ".count)) { return "리뷰 막힘 \(count)" }
            return "리뷰 막힘"
        }
        return nil
    }
}

public enum TaskCIRerunRule {
    public static let repo = "example-org/darvis"
    public static let workflow = "ci.yml"
    public enum Reason {
        public static let notDarvis = "darvis 저장소 아님"
        public static let noRun = "CI 실행 없음"
        public static let running = "CI 도는 중"
        public static let notFailed = "CI 실패 없음"
    }
}

public enum TaskCIRerunOutcome: Codable, Sendable, Equatable {
    case started
    case refused(String)
    case unconfirmed

    public static let startedText = "CI 다시 돌림"
    public static let failedText = "다시 돌리기 실패"
    public static let unconfirmedText = "다시 돌리기 확인 필요"
    public var line: String {
        switch self {
        case .started: Self.startedText
        case .refused(let reason): "\(Self.failedText) · \(reason)"
        case .unconfirmed: Self.unconfirmedText
        }
    }
}

public struct TaskDetail: Codable, Sendable, Equatable {
    public var taskID: UUID
    public var steps: [AgentStep]
    public var stepSummary: AgentStepSummary?
    public var agentPlan: [AgentPlanItem]?
    public var prs: [TaskPRDetail]
    public var branchUnavailable: Bool?
    public static let maxPRs = TaskPRFollow.perWorker + 1
    public init(taskID: UUID, steps: [AgentStep] = [], stepSummary: AgentStepSummary? = nil, agentPlan: [AgentPlanItem]? = nil,
                prs: [TaskPRDetail] = []) {
        self.taskID = taskID; self.steps = steps; self.stepSummary = stepSummary; self.agentPlan = agentPlan; self.prs = prs
    }
}

public enum TaskMergeOutcome: Codable, Sendable, Equatable {
    case merged
    case refused(String)
    case unconfirmed

    public static let mergedText = "머지됨"
    public static let failedText = "머지 실패"
    public static let unconfirmedText = "머지 확인 필요"
    public var line: String {
        switch self {
        case .merged: Self.mergedText
        case .refused(let reason): "\(Self.failedText) · \(reason)"
        case .unconfirmed: Self.unconfirmedText
        }
    }
}

public struct TaskPRRead: Equatable, Sendable {
    public enum Check: Equatable, Sendable { case passed, failed, running, unreadable }
    public static let viewFields = "number,title,url,state,isDraft,headRefOid,headRefName,isCrossRepository,mergeStateStatus,statusCheckRollup,files,changedFiles,additions,deletions,commits,body"

    public struct MacJob: Equatable, Sendable {
        public let check: Check
        public let jobID: Int?
        public init(check: Check, jobID: Int?) { self.check = check; self.jobID = jobID }
    }

    public let repo: String
    public let number: Int
    public let title: String
    public let url: String
    public let state: String
    public let isDraft: Bool
    public let headSHA: String
    public let headRefName: String
    public let isCrossRepository: Bool
    public let mergeState: String
    public let checks: [Check]
    public let files: [TaskPRFile]
    public let fileCount: Int
    public var additions: Int?
    public var deletions: Int?
    public var commitCount: Int?
    public var review: String?
    public var macJob: MacJob?

    public init(repo: String, number: Int, title: String, url: String, state: String, isDraft: Bool, headSHA: String, headRefName: String,
                isCrossRepository: Bool, mergeState: String = "CLEAN", checks: [Check], files: [TaskPRFile], fileCount: Int) {
        self.repo = repo.lowercased(); self.number = number; self.title = title; self.url = url; self.state = state; self.isDraft = isDraft
        self.headSHA = headSHA; self.headRefName = headRefName; self.isCrossRepository = isCrossRepository; self.mergeState = mergeState
        self.checks = checks
        self.files = files; self.fileCount = fileCount
    }

    public static func macJob(_ rollup: [Any]) -> MacJob? {
        var best: (rank: Int, job: MacJob)?
        for (index, item) in rollup.enumerated() {
            guard let entry = item as? [String: Any], entry["__typename"] as? String == "CheckRun", entry["name"] as? String == "mac" else { continue }
            let jobID = (entry["detailsUrl"] as? String).flatMap(jobID(detailsURL:))
            let rank = jobID ?? index - rollup.count
            if best.map({ rank > $0.rank }) ?? true { best = (rank, MacJob(check: check(entry), jobID: jobID)) }
        }
        return best?.job
    }

    static func jobID(detailsURL: String) -> Int? {
        guard let url = URL(string: detailsURL), url.host?.lowercased() == "github.com" else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "job" else { return nil }
        return Int(parts[parts.count - 1])
    }

    public static let passingConclusions: Set<String> = ["SUCCESS", "NEUTRAL", "SKIPPED"]

    public static func check(_ item: Any) -> Check {
        guard let entry = item as? [String: Any], let type = entry["__typename"] as? String else { return .unreadable }
        switch type {
        case "CheckRun":
            guard let status = entry["status"] as? String else { return .unreadable }
            guard status == "COMPLETED" else { return .running }
            guard let conclusion = entry["conclusion"] as? String, !conclusion.isEmpty else { return .unreadable }
            return passingConclusions.contains(conclusion) ? .passed : .failed
        case "StatusContext":
            switch entry["state"] as? String {
            case "SUCCESS"?: return .passed
            case "PENDING"?, "EXPECTED"?: return .running
            case "FAILURE"?, "ERROR"?: return .failed
            default: return .unreadable
            }
        default: return .unreadable
        }
    }

    public static func parse(_ output: String, repo: String, number: Int) -> TaskPRRead? {
        guard let start = output.firstIndex(of: "{"),
              let object = try? JSONSerialization.jsonObject(with: Data(output[start...].utf8)) as? [String: Any],
              let read = object["number"] as? Int, read == number, let title = object["title"] as? String,
              let url = object["url"] as? String, let state = object["state"] as? String, let isDraft = object["isDraft"] as? Bool,
              let head = object["headRefOid"] as? String, let headRefName = object["headRefName"] as? String,
              let cross = object["isCrossRepository"] as? Bool, let mergeState = object["mergeStateStatus"] as? String, let rollup = object["statusCheckRollup"] as? [Any],
              let rawFiles = object["files"] as? [Any], let fileCount = object["changedFiles"] as? Int else { return nil }
        var files: [TaskPRFile] = []
        for item in rawFiles {
            guard let file = item as? [String: Any], let path = file["path"] as? String, let added = file["additions"] as? Int,
                  let removed = file["deletions"] as? Int else { return nil }
            files.append(TaskPRFile(path: path, additions: added, deletions: removed))
        }
        var parsed = TaskPRRead(repo: repo, number: number, title: title, url: url, state: state, isDraft: isDraft, headSHA: head,
                                headRefName: headRefName, isCrossRepository: cross, mergeState: mergeState, checks: rollup.map(check), files: files,
                                fileCount: max(fileCount, files.count))
        parsed.additions = object["additions"] as? Int
        parsed.deletions = object["deletions"] as? Int
        parsed.commitCount = (object["commits"] as? [Any])?.count
        parsed.review = TaskPRReview.line(object["body"] as? String)
        parsed.macJob = macJob(rollup)
        return parsed
    }

    public var detail: TaskPRDetail {
        let shown: TaskPRDetail.State = switch state {
        case "OPEN": isDraft ? .draft : .open
        case "MERGED": .merged
        default: .closed
        }
        var detail = TaskPRDetail(repo: repo, number: number, title: title, url: url, state: shown, headSHA: headSHA,
                                  passed: checks.filter { $0 == .passed }.count, failed: checks.filter { $0 == .failed }.count,
                                  running: checks.filter { $0 == .running || $0 == .unreadable }.count, files: files, fileCount: fileCount,
                                  mergeBlock: TaskMergeRule.block(self, head: headSHA))
        detail.additions = additions
        detail.deletions = deletions
        detail.commitCount = commitCount
        detail.review = review
        return detail
    }

    public func lanes(failedLanes: [TaskCILane]?) -> (lanes: [TaskCILane], failed: Bool)? {
        guard repo == TaskCIRerunRule.repo, let macJob else { return nil }
        switch macJob.check {
        case .passed: return (TaskCILane.all(.passed), false)
        case .running: return (TaskCILane.all(.running), false)
        case .unreadable: return (TaskCILane.all(.unknown), false)
        case .failed: return (failedLanes ?? TaskCILane.all(.unknown), true)
        }
    }
}

public enum TaskMergeRule {
    public enum Reason {
        public static let notTaskPR = "이 작업의 PR 아님"
        public static let noTask = "코딩 작업 없음"
        public static let notOpen = "열린 PR 아님"
        public static let draft = "초안 PR"
        public static let headMoved = "PR 바뀜 · 다시 확인"
        public static let noChecks = "CI 없음"
        public static let checksFailed = "CI 실패"
        public static let checksRunning = "CI 도는 중"
        public static let checksUnreadable = "CI 확인 실패"
        public static let notClean = "GitHub 머지 조건 미충족"
        public static let unreadable = "Mac에서 확인"
        public static let ghMissing = "gh 없음"
    }

    public static func block(_ read: TaskPRRead, head: String?) -> String? {
        guard read.state == "OPEN" else { return Reason.notOpen }
        guard !read.isDraft else { return Reason.draft }
        guard let head, isSHA(head), read.headSHA == head else { return Reason.headMoved }
        guard !read.checks.isEmpty else { return Reason.noChecks }
        if read.checks.contains(.unreadable) { return Reason.checksUnreadable }
        if read.checks.contains(.failed) { return Reason.checksFailed }
        if read.checks.contains(.running) { return Reason.checksRunning }
        guard read.mergeState == "CLEAN" else { return Reason.notClean }
        return nil
    }

    public static func isSHA(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func isRepo(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9][a-z0-9._-]{0,99}/[a-z0-9._-]{1,100}$"#, options: .regularExpression) != nil
    }
}
