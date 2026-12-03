import Foundation
import DarvisCore

public enum WorkHistoryCollector {
    public static let window: TimeInterval = 90 * 24 * 3600
    public static let maxMessages = 600
    public static let maxCharacters = 120_000
    public static let maxMessageLength = 1_500

    public static let claudeFolder = CodingAgent.claude.transcriptFolder
    public static let codexFolder = CodingAgent.codex.transcriptFolder

    enum Line: Equatable {
        case ignore
        case drop(WorkHistoryDrop)
        case message(String, Date, String?)
    }

    static let emailPattern = try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    static let queryURLPattern = try! NSRegularExpression(pattern: #"https?://[^\s?#]+\?[^\s]+"#)

    static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    enum PhoneForm { case international, separated, bareUS }

    static let phonePatterns: [(NSRegularExpression, PhoneForm)] = ([
        (#"(?<![\d+])\+\d[\d\s().-]*\d(?!\d)"#, .international),
        (#"(?<!\d)\(?\d{3}\)?[\s.-]\d{3}[\s.-]\d{4}(?!\d)"#, .separated),
        (#"(?<!\d)\(\d{3}\)\d{3}-\d{4}(?!\d)"#, .separated),
        (#"(?<!\d)0\d{1,2}[\s.-]\d{3,4}[\s.-]\d{4}(?!\d)"#, .separated),
        (#"(?<!\d)01[016789][\s.-]?\d{3,4}[\s.-]?\d{4}(?!\d)"#, .separated),
        (#"(?<!\d)[2-9]\d{2}[2-9]\d{6}(?!\d)"#, .bareUS)
    ] as [(String, PhoneForm)]).map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    static let datePattern = try! NSRegularExpression(pattern: #"^\+?(?:19|20)\d{2}[-.](?:0[1-9]|1[0-2])[-.](?:0[1-9]|[12]\d|3[01])$"#)
    static let stampPattern = try! NSRegularExpression(pattern: #"^(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{2}$"#)

    static func containsPhone(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        let ns = text as NSString
        for (expression, form) in phonePatterns {
            for match in expression.matches(in: text, range: range) {
                let found = ns.substring(with: match.range)
                guard !matches(datePattern, found) else { continue }
                switch form {
                case .international:
                    let digits = found.filter(\.isNumber).count
                    let separated = found.dropFirst().contains { !$0.isNumber }
                    if digits >= (separated ? 8 : 10) { return true }
                case .separated:
                    return true
                case .bareUS:
                    if !matches(stampPattern, found) { return true }
                }
            }
        }
        return false
    }

    public static func textRule(_ text: String) -> WorkHistoryDrop? {
        if text.isEmpty || text.hasPrefix("<") || text.hasPrefix("Caveat:") || text.hasPrefix("[Request interrupted") { return .meta }
        if text.count > maxMessageLength { return .paste }
        if MemorySuggestionGuard.carriesCredential(text) { return .credential }
        if matches(emailPattern, text) || containsPhone(text) || matches(queryURLPattern, text) { return .personal }
        return nil
    }

    static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static let plain = ISO8601DateFormatter()

    static func date(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        return fractional.date(from: string) ?? plain.date(from: string)
    }

    static func blockText(_ content: Any?) -> (text: String, toolResult: Bool)? {
        if let string = content as? String { return (string, false) }
        guard let blocks = content as? [Any] else { return nil }
        var parts: [String] = []
        var toolResult = false
        for case let block as [String: Any] in blocks {
            switch block["type"] as? String {
            case "text", "input_text": if let text = block["text"] as? String { parts.append(text) }
            case "tool_result": toolResult = true
            default: break
            }
        }
        return (parts.joined(separator: "\n"), toolResult)
    }

    static func claudeLine(_ object: [String: Any]) -> Line {
        guard object["type"] as? String == "user" else { return .ignore }
        if object["toolUseResult"] != nil { return .drop(.toolOutput) }
        let message = object["message"] as? [String: Any]
        guard let (raw, toolResult) = blockText(message?["content"]) else { return .drop(.meta) }
        if toolResult || object["sourceToolUseID"] != nil || object["sourceToolAssistantUUID"] != nil { return .drop(.toolOutput) }
        if object["isCompactSummary"] as? Bool == true || object["isVisibleInTranscriptOnly"] as? Bool == true { return .drop(.summary) }
        if object["isMeta"] as? Bool == true || object["isSidechain"] as? Bool == true
            || object["queueTranscriptOnly"] as? Bool == true || object["turnCompanion"] as? Bool == true { return .drop(.meta) }
        if let origin = object["origin"] as? [String: Any], let kind = origin["kind"] as? String, kind != "human" { return .drop(.automated) }
        if let turn = object["turnOrigin"] as? String, turn != "human" { return .drop(.automated) }
        if object["promptSource"] as? String == "system" { return .drop(.automated) }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rule = textRule(text) { return .drop(rule) }
        guard let date = date(object["timestamp"]) else { return .drop(.meta) }
        return .message(text, date, object["cwd"] as? String)
    }

    static func codexSession(_ payload: [String: Any]) -> (automated: Bool, cwd: String?) {
        let source = payload["source"]
        let automated: Bool
        if let name = source as? String { automated = name == "exec" }
        else if let object = source as? [String: Any] { automated = object["subagent"] != nil }
        else { automated = false }
        return (automated, payload["cwd"] as? String)
    }

    static func codexLine(_ object: [String: Any], automated: Bool, cwd: String?) -> Line {
        guard object["type"] as? String == "event_msg", let payload = object["payload"] as? [String: Any] else { return .ignore }
        let raw: String
        switch payload["type"] as? String {
        case "item_completed":
            guard let item = payload["item"] as? [String: Any], item["type"] as? String == "UserMessage",
                  let (text, _) = blockText(item["content"]) else { return .ignore }
            raw = text
        case "user_message":
            guard let text = payload["message"] as? String else { return .ignore }
            raw = text
        default:
            return .ignore
        }
        if automated { return .drop(.automated) }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rule = textRule(text) { return .drop(rule) }
        guard let date = date(object["timestamp"]) else { return .drop(.meta) }
        return .message(text, date, cwd)
    }

    static func projectName(_ cwd: String?, home: URL) -> String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        var components = URL(fileURLWithPath: cwd).standardizedFileURL.pathComponents
        if let marker = components.lastIndex(where: { [".claude", ".codex", ".worktrees"].contains($0) }), marker > 0 {
            components = Array(components[..<marker])
        }
        let path = NSString.path(withComponents: components)
        let isHome = path == home.standardizedFileURL.path || (components.count == 3 && components[1] == "Users")
        guard !isHome, path != "/", let name = components.last, !name.hasPrefix(".") else { return nil }
        return name
    }

    public static let maxLineBytes = 64 * 1024
    static let headBytes = 4 * 1024
    static let chunkBytes = 1 << 20

    enum Visit { case next, stopFile }

    static func realRoot(home: URL, relative: String) -> URL? {
        var current = home
        for component in relative.split(separator: "/") {
            current = current.appendingPathComponent(String(component))
            var status = stat()
            guard lstat(current.path, &status) == 0, (status.st_mode & S_IFMT) == S_IFDIR else { return nil }
        }
        guard let resolved = realpath(current.path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    static func openUnder(_ url: URL, root: URL) -> FileHandle? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        var status = stat()
        guard fcntl(descriptor, F_GETPATH, &buffer) != -1, fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG,
              String(cString: buffer).hasPrefix(root.path + "/") else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func forEachLineReversed(_ handle: FileHandle, isCancelled: () -> Bool,
                                    _ body: (_ line: Data, _ oversized: Bool) -> Visit) throws {
        guard var position = try? handle.seekToEnd() else { return }
        var tail = Data()
        var tailOversized = false
        func emit(_ line: Data, _ oversized: Bool) -> Visit {
            if line.isEmpty { return .next }
            let big = oversized || line.count > maxLineBytes
            return body(big ? Data(line.prefix(headBytes)) : line, big)
        }
        while position > 0 {
            if isCancelled() { throw Cancelled() }
            let length = min(UInt64(chunkBytes), position)
            position -= length
            try handle.seek(toOffset: position)
            guard let chunk = try handle.read(upToCount: Int(length)), !chunk.isEmpty else { return }
            var lines: [Data] = []
            var firstNewline: Int?
            chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                var end = raw.count
                var index = raw.count - 1
                while index >= 0 {
                    if base.load(fromByteOffset: index, as: UInt8.self) == 10 {
                        lines.append(Data(bytes: base + index + 1, count: end - index - 1))
                        firstNewline = index
                        end = index
                    }
                    index -= 1
                }
            }
            guard let first = firstNewline else {
                var joined = chunk
                joined.append(tail)
                if joined.count > maxLineBytes { tail = Data(joined.prefix(headBytes)); tailOversized = true } else { tail = joined }
                continue
            }
            var newest = lines.removeFirst()
            let oversized = tailOversized || newest.count + tail.count > maxLineBytes
            if !oversized || newest.count < headBytes { newest.append(tail) }
            if emit(newest, oversized) == .stopFile { return }
            for line in lines where emit(line, false) == .stopFile { return }
            tail = Data(chunk.prefix(first))
            tailOversized = tail.count > maxLineBytes
            if tailOversized { tail = Data(tail.prefix(headBytes)) }
        }
        _ = emit(tail, tailOversized)
    }

    static func object(_ line: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: line) as? [String: Any]
    }

    static let claudeMarker = Data(#""type":"user""#.utf8)
    static let toolResultMarker = Data(#""toolUseResult""#.utf8)
    static let codexMarkers = [Data("UserMessage".utf8), Data("user_message".utf8)]
    static let sessionSource = try! NSRegularExpression(pattern: #""source":\s*(?:"([^"]*)"|(\{\s*"subagent"))"#)
    static let sessionCwd = try! NSRegularExpression(pattern: #""cwd":\s*"((?:[^"\\]|\\.)*)""#)

    static func codexHead(_ handle: FileHandle) -> (automated: Bool, cwd: String?) {
        guard (try? handle.seek(toOffset: 0)) != nil, let head = try? handle.read(upToCount: maxLineBytes), !head.isEmpty else { return (false, nil) }
        if let newline = head.firstIndex(of: 10), let object = object(Data(head[..<newline])),
           object["type"] as? String == "session_meta", let payload = object["payload"] as? [String: Any] {
            return codexSession(payload)
        }
        let text = String(decoding: head.prefix(headBytes * 4), as: UTF8.self)
        guard text.contains(#""session_meta""#) else { return (false, nil) }
        let range = NSRange(text.startIndex..., in: text)
        let ns = text as NSString
        var automated = false
        if let match = sessionSource.firstMatch(in: text, range: range) {
            if match.range(at: 2).location != NSNotFound { automated = true }
            else if match.range(at: 1).location != NSNotFound { automated = ns.substring(with: match.range(at: 1)) == "exec" }
        }
        let cwd = sessionCwd.firstMatch(in: text, range: range).map { ns.substring(with: $0.range(at: 1)) }
        return (automated, cwd)
    }

    struct Source {
        let url: URL
        let tool: WorkHistoryTool
        let modified: Date
        let root: URL
    }

    static func files(in root: URL, depth: Int, prefix: String?, since: Date, tool: WorkHistoryTool) -> [Source] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var result: [Source] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink != false { enumerator.skipDescendants(); continue }
            let level = enumerator.level
            guard level <= depth else { enumerator.skipDescendants(); continue }
            guard level == depth, url.pathExtension == "jsonl", prefix.map({ url.lastPathComponent.hasPrefix($0) }) ?? true else { continue }
            guard values?.isRegularFile == true, let modified = values?.contentModificationDate, modified >= since else { continue }
            result.append(Source(url: url, tool: tool, modified: modified, root: root))
        }
        return result
    }

    public struct Cancelled: Error {}

    struct Reservoir {
        private(set) var taken: [WorkHistoryMessage] = []
        private(set) var characters = 0
        private var seen: [String: Date] = [:]
        private(set) var duplicates = 0
        private(set) var overCap = 0

        var isFull: Bool { overCap > 0 }
        var oldest: Date? { taken.last?.date }

        mutating func insert(_ message: WorkHistoryMessage) -> Bool {
            let key = message.text.lowercased()
            let isNew = seen[key] == nil
            if let existing = seen[key] {
                duplicates += 1
                guard message.date > existing else { return false }
                if let index = taken.firstIndex(where: { $0.text.lowercased() == key }) {
                    characters -= taken[index].text.count
                    taken.remove(at: index)
                }
            }
            seen[key] = message.date
            var low = 0, high = taken.count
            while low < high {
                let middle = (low + high) / 2
                if taken[middle].date >= message.date { low = middle + 1 } else { high = middle }
            }
            taken.insert(message, at: low)
            characters += message.text.count
            while taken.count > maxMessages || characters > maxCharacters {
                characters -= taken.removeLast().text.count
                overCap += 1
            }
            return isNew
        }
    }

    struct StatsCounter {
        var hours = Array(repeating: 0, count: 24)
        var messages: [WorkHistoryTool: Int] = [:]
        var projects: [String: Int] = [:]
        var sessions: [WorkHistoryTool: Int] = [:]
        let calendar = Calendar.current

        mutating func add(_ message: WorkHistoryMessage) {
            hours[calendar.component(.hour, from: message.date)] += 1
            messages[message.tool, default: 0] += 1
            if let project = message.project { projects[project, default: 0] += 1 }
        }

        var stats: WorkHistoryStats {
            var stats = WorkHistoryStats()
            stats.hours = hours
            stats.messages = messages
            stats.sessions = sessions
            stats.projects = projects.map { WorkHistoryProjectCount(name: $0.key, count: $0.value) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
            return stats
        }
    }

    static func read(_ source: Source, home: URL, since: Date, now: Date, reservoir: inout Reservoir, counter: inout StatsCounter,
                     dropped: inout [WorkHistoryDrop: Int], candidates: inout Int, isCancelled: () -> Bool) throws {
        guard let handle = openUnder(source.url, root: source.root) else { return }
        defer { try? handle.close() }
        var added = 0
        func take(_ line: Line) -> Visit {
            switch line {
            case .ignore: return .next
            case .drop(let reason): candidates += 1; dropped[reason, default: 0] += 1; return .next
            case .message(let text, let date, let cwd):
                candidates += 1
                guard date >= since, date <= now.addingTimeInterval(300) else { dropped[.old, default: 0] += 1; return .next }
                if reservoir.isFull, let oldest = reservoir.oldest, date < oldest {
                    dropped[.overCap, default: 0] += 1
                    return .stopFile
                }
                let message = WorkHistoryMessage(text: text, date: date, tool: source.tool, project: projectName(cwd, home: home))
                if reservoir.insert(message) { counter.add(message); added += 1 }
                return .next
            }
        }
        switch source.tool {
        case .claude:
            try forEachLineReversed(handle, isCancelled: isCancelled) { line, oversized in
                guard line.range(of: claudeMarker) != nil else { return .next }
                if line.range(of: toolResultMarker) != nil { return take(.drop(.toolOutput)) }
                if oversized { return take(.drop(.oversized)) }
                return object(line).map { take(claudeLine($0)) } ?? .next
            }
        case .codex:
            let session = codexHead(handle)
            try forEachLineReversed(handle, isCancelled: isCancelled) { line, oversized in
                guard codexMarkers.contains(where: { line.range(of: $0) != nil }) else { return .next }
                if oversized { return take(.drop(.oversized)) }
                return object(line).map { take(codexLine($0, automated: session.automated, cwd: session.cwd)) } ?? .next
            }
        }
        if added > 0 { counter.sessions[source.tool, default: 0] += 1 }
    }

    public static func collect(home: URL, now: Date = Date(), progress: (Int) -> Void = { _ in },
                               isCancelled: () -> Bool = { false }) throws -> WorkHistorySample {
        let since = now.addingTimeInterval(-window)
        var sources: [Source] = []
        if let root = realRoot(home: home, relative: claudeFolder) {
            sources += files(in: root, depth: 2, prefix: nil, since: since, tool: .claude)
        }
        if let root = realRoot(home: home, relative: codexFolder) {
            sources += files(in: root, depth: 4, prefix: "rollout-", since: since, tool: .codex)
        }
        sources.sort { $0.modified > $1.modified }
        var reservoir = Reservoir()
        var counter = StatsCounter()
        var dropped: [WorkHistoryDrop: Int] = [:]
        var candidates = 0
        for source in sources {
            if isCancelled() { throw Cancelled() }
            if reservoir.isFull, let oldest = reservoir.oldest, source.modified < oldest { break }
            try read(source, home: home, since: since, now: now, reservoir: &reservoir, counter: &counter,
                     dropped: &dropped, candidates: &candidates, isCancelled: isCancelled)
            progress(reservoir.taken.count)
        }
        if reservoir.duplicates > 0 { dropped[.duplicate] = reservoir.duplicates }
        if reservoir.overCap > 0 { dropped[.overCap, default: 0] += reservoir.overCap }
        progress(reservoir.taken.count)
        return WorkHistorySample(messages: reservoir.taken, stats: counter.stats, dropped: dropped, candidates: candidates)
    }
}
