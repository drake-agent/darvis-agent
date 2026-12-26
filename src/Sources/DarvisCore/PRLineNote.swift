import Foundation

public enum PRLineNote {
    public enum Side: String, Sendable, Equatable, Codable {
        case new
        case old
        public var githubSide: String { self == .new ? "RIGHT" : "LEFT" }
    }

    public struct Line: Sendable, Equatable {
        public let target: TaskPRFollow.Target
        public let path: String
        public let line: Int
        public let side: Side
        public var head: String?
        public init(target: TaskPRFollow.Target, path: String, line: Int, side: Side, head: String? = nil) {
            self.target = target; self.path = path; self.line = line; self.side = side; self.head = head
        }
        public var anchor: String { "`\(path):\(line)` (\(side.rawValue))" }
    }

    public enum Resolution: Sendable, Equatable {
        case line(Line)
        case unresolved(TaskPRFollow.Target, String)
    }

    public struct PageRead: Codable, Sendable, Equatable {
        public var url: String?
        public var row: [String]?
        public var pointer: String?
        public var pointed: Bool?
        public var paths: [String]?
        public var head: String?
        public var changed: Bool?
        public var error: String?
        public init(url: String?, row: [String]? = nil, pointer: String? = nil, pointed: Bool? = nil, paths: [String]? = nil,
                    head: String? = nil, changed: Bool? = nil, error: String? = nil) {
            self.url = url; self.row = row; self.pointer = pointer; self.pointed = pointed; self.paths = paths
            self.head = head; self.changed = changed; self.error = error
        }
    }

    public static let noLine = "가리킨 줄 못 찾음 · 줄 위에 커서를 두고 다시"
    public static let unknownFile = "가리킨 줄의 파일 못 찾음 · 안 보냄"
    public static let rangeRefused = "여러 줄 선택 · 한 줄만 가리키기"
    public static let badPath = "파일 이름에 쓸 수 없는 글자 · 안 보냄"
    public static let noWorker = "이 PR 맡은 에이전트 없음"
    public static let sharedWorkers = "같은 PR 에이전트 둘 · 보낼 곳 못 정함"
    public static let notSent = "안 보냄 · 다시 누르기"
    public static let pageChanged = "읽는 동안 페이지가 바뀜 · 다시 가리키기"
    public static let postUnknown = "코멘트가 올라갔는지 모름 · PR에서 확인"

    public static func diffPage(_ raw: String) -> (target: TaskPRFollow.Target, fragment: String?)? {
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let pieces = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard pieces.count >= 5, pieces[2] == "pull", ["files", "changes"].contains(pieces[4]),
              let number = Int(pieces[3]), number > 0, pieces[3].count <= 9, pieces[3].allSatisfy(\.isASCII),
              validOwner(pieces[0]), validRepo(pieces[1]) else { return nil }
        guard pieces.count == 5 else { return nil }
        return (TaskPRFollow.Target(repo: "\(pieces[0])/\(pieces[1])", number: number), url.fragment.flatMap { $0.isEmpty ? nil : $0 })
    }

    static func validOwner(_ name: String) -> Bool {
        name.count <= 39 && name.range(of: #"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$"#, options: .regularExpression) != nil
    }

    static func validRepo(_ name: String) -> Bool {
        name.count <= 100 && name != "." && name != ".." && name.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    public enum Anchor: Equatable, Sendable {
        case one(hash: String, side: Side, line: Int)
        case range
    }

    public static func anchor(_ raw: String) -> Anchor? {
        let text = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        let single = #"^diff-([0-9a-f]{64})([LR])([0-9]{1,7})$"#
        if text.range(of: #"^diff-[0-9a-f]{64}[LR][0-9]{1,7}-[LR][0-9]{1,7}$"#, options: .regularExpression) != nil { return .range }
        guard let regex = try? NSRegularExpression(pattern: single),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let hash = Range(match.range(at: 1), in: text), let side = Range(match.range(at: 2), in: text),
              let digits = Range(match.range(at: 3), in: text), let line = Int(text[digits]), line > 0 else { return nil }
        return .one(hash: String(text[hash]), side: text[side] == "R" ? .new : .old, line: line)
    }

    public static func pathHash(_ path: String) -> String {
        Data(path.utf8).sha256Hex
    }

    static func usablePath(_ path: String) -> Bool {
        !path.isEmpty && path.utf8.count <= 1_000 && !path.contains("`") && !TerminalText.hasUnsafeCharacters(path)
            && !path.contains(where: { $0.isNewline })
    }

    public static func resolve(_ read: PageRead, extraPaths: [String] = []) -> Resolution? {
        guard let url = read.url, let page = diffPage(url) else { return nil }
        let target = page.target
        let rowAnchors = (read.row ?? []).compactMap(anchor)
        var chosen: Anchor?
        if let pointer = read.pointer.flatMap(anchor) {
            chosen = pointer
        } else if read.pointed == true {
            return .unresolved(target, noLine)
        } else if !rowAnchors.isEmpty {
            chosen = pick(rowAnchors)
            if chosen == nil { return .unresolved(target, noLine) }
        } else if let fragment = page.fragment {
            chosen = anchor(fragment)
        }
        guard let chosen else { return .unresolved(target, noLine) }
        guard case .one(let hash, let side, let line) = chosen else { return .unresolved(target, rangeRefused) }
        var seen: Set<String> = []
        let matches = ((read.paths ?? []) + extraPaths).filter { seen.insert($0).inserted && pathHash($0) == hash }
        guard matches.count == 1, let path = matches.first else { return .unresolved(target, unknownFile) }
        guard usablePath(path) else { return .unresolved(target, badPath) }
        return .line(Line(target: target, path: path, line: line, side: side))
    }

    static func pick(_ anchors: [Anchor]) -> Anchor? {
        var unique: [Anchor] = []
        for item in anchors where !unique.contains(item) { unique.append(item) }
        if unique.count == 1 { return unique[0] }
        guard unique.count == 2, case .one(let h1, let s1, _) = unique[0], case .one(let h2, let s2, _) = unique[1],
              h1 == h2, s1 != s2 else { return nil }
        return unique.first { if case .one(_, .new, _) = $0 { true } else { false } }
    }

    public static func needsPaths(_ resolution: Resolution?) -> Bool {
        if case .unresolved(_, let reason)? = resolution { return reason == unknownFile }
        return false
    }

    public static func words(_ transcript: String) -> String? {
        var text = transcript
        for marker in PointingMarkers.markers(in: transcript).reversed() { text.removeSubrange(marker.range) }
        let line = TerminalText.oneLine(text)
        return line.isEmpty ? nil : line
    }

    public static func note(_ line: Line, words: String) -> String {
        let head = "\(line.anchor) — "
        let tail = " · \(line.target.label)"
        var body = TerminalText.oneLine(words)
        let room = SteerNote.maxBytes - head.utf8.count - tail.utf8.count
        if body.utf8.count > room {
            while body.utf8.count > max(room - 3, 0) { body.removeLast() }
            body += "…"
        }
        return head + body + tail
    }

    public enum Route: Sendable, Equatable {
        case worker(UUID, afterDone: Bool)
        case none
        case shared
    }

    public static func route(_ target: TaskPRFollow.Target, follows: [TaskPRFollow.Follow], tasks: [TaskRecord]) -> Route {
        var owners: [String] = []
        for follow in follows where follow.target == target && !owners.contains(follow.worker) { owners.append(follow.worker) }
        guard owners.count <= 1 else { return .shared }
        guard let owner = owners.first, let task = TaskPRFollow.latest(worker: owner, in: tasks) else { return .none }
        if task.canSteer { return .worker(task.id, afterDone: false) }
        if task.canSteerAfter { return .worker(task.id, afterDone: true) }
        return .none
    }

    public static func viewArguments(_ target: TaskPRFollow.Target) -> [String] {
        ["pr", "view", "--repo", target.repo, "--json", "headRefOid,files", "--", String(target.number)]
    }

    public static func parseView(_ output: String) -> (head: String, paths: [String])? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let head = object["headRefOid"] as? String, head.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) != nil else { return nil }
        let paths = (object["files"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
        return (head, paths)
    }

    public static func commentArguments(_ line: Line, body: String, head: String) -> [String] {
        ["api", "--method", "POST", "repos/\(line.target.repo)/pulls/\(line.target.number)/comments",
         "-f", "body=\(body)", "-f", "commit_id=\(head)", "-f", "path=\(line.path)",
         "-F", "line=\(line.line)", "-f", "side=\(line.side.githubSide)"]
    }

    public static func commentable(_ words: String) -> Bool {
        !SecretText.Strict.trips(words) && !TerminalText.hasUnsafeCharacters(words)
    }

    public static let secretRefused = "비밀정보처럼 보이는 말 · 코멘트 안 함"
}
