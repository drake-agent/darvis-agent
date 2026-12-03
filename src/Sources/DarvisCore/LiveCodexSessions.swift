import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum LiveCodexSessions {
    public static let finishedWindow = LiveClaudeSessions.finishedWindow
    public static let headBytes = 512 * 1024
    public static let tailBytes = 128 * 1024

    public struct Session: Equatable, Sendable, Identifiable {
        public var pid: Int32
        public var sessionID: String
        public var cwd: String
        public var name: String
        public var busy: Bool
        public var since: Date
        public var source: String?
        public var model: String?
        public var rollout: URL
        public var id: String { sessionID }

        public init(pid: Int32, sessionID: String, cwd: String, name: String, busy: Bool, since: Date, source: String? = nil,
                    model: String? = nil, rollout: URL) {
            self.pid = pid; self.sessionID = sessionID; self.cwd = cwd; self.name = name; self.busy = busy; self.since = since
            self.source = source; self.model = model; self.rollout = rollout
        }
    }

    public struct Head: Equatable, Sendable {
        public var cwd: String?
        public var source: String?
        public var subagent: Bool
        public var firstPrompt: String?
    }

    public typealias OpenRollout = (pid: Int32, rollout: URL)

    public static func read(open: [OpenRollout], threadNames: [String: String] = [:], now: Date = Date(),
                            head: (URL) -> Head? = { readHead(of: $0) }) -> [Session] {
        var byID: [String: Session] = [:]
        for (pid, url) in open {
            guard let id = threadID(of: url), byID[id] == nil, let head = head(url), !head.subagent,
                  let since = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
            let tail = readTail(of: url, modified: since, now: now)
            guard let cwd = tail.cwd ?? head.cwd, cwd.hasPrefix("/"), cwd.utf8.count <= 4096 else { continue }
            let busy = tail.busy
            guard busy || now.timeIntervalSince(since) <= finishedWindow else { continue }
            let named = threadNames[id].map(oneLine) ?? ""
            let prompt = (head.firstPrompt ?? tail.firstPrompt).map(titleText) ?? ""
            let name = !named.isEmpty ? named : !prompt.isEmpty ? prompt : (cwd as NSString).lastPathComponent
            byID[id] = Session(pid: pid, sessionID: id, cwd: cwd, name: name, busy: busy, since: since, source: head.source,
                               model: tail.model, rollout: url)
        }
        return byID.values.sorted { a, b in
            if a.busy != b.busy { return a.busy }
            return a.since > b.since
        }
    }

    public static func threadID(of url: URL) -> String? {
        let name = url.lastPathComponent
        guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { return nil }
        let stem = name.dropLast(".jsonl".count)
        guard stem.count > 36 else { return nil }
        let id = String(stem.suffix(36))
        return UUID(uuidString: id) != nil ? id.lowercased() : nil
    }

    static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return String(first.trimmingCharacters(in: .whitespaces).prefix(80))
    }

    public static func readHead(of file: URL, headBytes: Int = headBytes) -> Head? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: headBytes), !data.isEmpty else { return nil }
        var head = Head(cwd: nil, source: nil, subagent: false, firstPrompt: nil)
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if let first = lines.first, let row = try? JSONSerialization.jsonObject(with: Data(first)) as? [String: Any],
           row["type"] as? String == "session_meta", let payload = row["payload"] as? [String: Any] {
            head.cwd = payload["cwd"] as? String
            if let source = payload["source"] as? String { head.source = source }
            else if let source = payload["source"] as? [String: Any] { head.subagent = source["subagent"] != nil }
        } else {
            let text = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
            guard text.contains(#""session_meta""#) else { return nil }
            let ns = text as NSString, range = NSRange(location: 0, length: ns.length)
            if let match = sourcePattern.firstMatch(in: text, range: range) {
                if match.range(at: 2).location != NSNotFound { head.subagent = true }
                else if match.range(at: 1).location != NSNotFound { head.source = ns.substring(with: match.range(at: 1)) }
            }
            head.cwd = cwdPattern.firstMatch(in: text, range: range).flatMap { match in
                (try? JSONSerialization.jsonObject(with: Data("\"\(ns.substring(with: match.range(at: 1)))\"".utf8),
                                                   options: .fragmentsAllowed)) as? String
            }
        }
        for line in lines.dropFirst() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if let prompt = userText(row) { head.firstPrompt = prompt; break }
        }
        return head
    }

    static let sourcePattern = try! NSRegularExpression(pattern: #""source":\s*(?:"([^"]*)"|(\{\s*"subagent"))"#)
    static let cwdPattern = try! NSRegularExpression(pattern: #""cwd":\s*"((?:[^"\\]|\\.)*)""#)

    public static func titleText(_ text: String) -> String {
        oneLine(SecretText.scrub(SecretText.scrubCommand(SecretText.cutUserPasswords(text))))
    }

    struct Tail { var model: String?; var cwd: String?; var busy = false; var firstPrompt: String? }

    static let markerWindows = [tailBytes, 1024 * 1024, 8 * 1024 * 1024]
    static let quietAfter: TimeInterval = 60
    static let markers = ["turn_context", "task_started", "task_complete", "turn_aborted"].map { Data("\"\($0)\"".utf8) }

    static func readTail(of file: URL, modified: Date, now: Date) -> Tail {
        var tail = Tail()
        var sawState = false
        for row in LiveClaudeSessions.tailRows(of: file, tailBytes: tailBytes) {
            if tail.firstPrompt == nil { tail.firstPrompt = userText(row) }
            if let state = apply(row, to: &tail) { tail.busy = state; sawState = true }
        }
        if tail.model == nil || !sawState {
            for window in markerWindows.dropFirst() {
                var found = Tail(), foundState: Bool?
                for line in tailLines(of: file, bytes: window) where markers.contains(where: { line.range(of: $0) != nil }) {
                    guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    if let state = apply(row, to: &found) { foundState = state }
                }
                if tail.model == nil { tail.model = found.model; tail.cwd = tail.cwd ?? found.cwd }
                if !sawState, let foundState { tail.busy = foundState; sawState = true }
                if tail.model != nil && sawState { break }
            }
        }
        if !sawState { tail.busy = now.timeIntervalSince(modified) <= quietAfter }
        return tail
    }

    private static func apply(_ row: [String: Any], to tail: inout Tail) -> Bool? {
        let payload = row["payload"] as? [String: Any]
        switch row["type"] as? String {
        case "turn_context":
            if let model = payload?["model"] as? String, !model.isEmpty, model.utf8.count <= 100 { tail.model = model }
            if let cwd = payload?["cwd"] as? String { tail.cwd = cwd }
        case "event_msg":
            switch payload?["type"] as? String {
            case "task_started": return true
            case "task_complete", "turn_aborted": return false
            default: break
            }
        default: break
        }
        return nil
    }

    static func tailLines(of file: URL, bytes: Int) -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return [] }
        let start = end > UInt64(bytes) ? end - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.read(upToCount: bytes) else { return [] }
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data = data[data.index(after: newline)...] }
        return data.split(separator: 0x0A).map { Data($0) }
    }

    static func userText(_ row: [String: Any]) -> String? {
        guard row["type"] as? String == "event_msg", let payload = row["payload"] as? [String: Any] else { return nil }
        let text: String?
        switch payload["type"] as? String {
        case "item_completed":
            guard let item = payload["item"] as? [String: Any], item["type"] as? String == "UserMessage" else { return nil }
            text = blockText(item["content"])
        case "user_message": text = payload["message"] as? String
        default: return nil
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
              !trimmed.hasPrefix("<") else { return nil }
        return trimmed
    }

    static func agentText(_ row: [String: Any]) -> String? {
        guard row["type"] as? String == "event_msg", let payload = row["payload"] as? [String: Any] else { return nil }
        let text: String?
        switch payload["type"] as? String {
        case "item_completed":
            guard let item = payload["item"] as? [String: Any], item["type"] as? String == "AgentMessage" else { return nil }
            text = blockText(item["content"])
        case "agent_message": text = payload["message"] as? String
        default: return nil
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func blockText(_ content: Any?) -> String? {
        if let text = content as? String { return text }
        guard let blocks = content as? [[String: Any]] else { return nil }
        let joined = blocks.compactMap { $0["text"] as? String }.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    public static func excerpt(of file: URL, limit: Int = 1_500, tailBytes: Int = 512 * 1024) -> String? {
        var lines: [String] = []
        for row in LiveClaudeSessions.tailRows(of: file, tailBytes: tailBytes) {
            let said: (who: String, text: String)
            if let text = userText(row) { said = ("사용자", text) } // copy:prompt
            else if let text = agentText(row) { said = ("Codex", text) }
            else { continue }
            let text = SecretText.scrub(SecretText.scrubCommand(SecretText.cutUserPasswords(said.text)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let short = text.count > 400 ? String(text.prefix(400)) + "…" : text
            lines.append("\(said.who): \(short.replacingOccurrences(of: "\n", with: " "))")
        }
        var kept: [String] = []
        var total = 0
        for line in lines.reversed() {
            total += line.count + 1
            if total > limit { break }
            kept.insert(line, at: 0)
        }
        guard !kept.isEmpty else { return nil }
        return SecretText.scrub(kept.joined(separator: "\n"))
    }

    public static func threadNames(index: URL, tailBytes: Int = 256 * 1024) -> [String: String] {
        var names: [String: String] = [:]
        for row in LiveClaudeSessions.tailRows(of: index, tailBytes: tailBytes) {
            guard let id = row["id"] as? String, let name = row["thread_name"] as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            names[id.lowercased()] = titleText(name)
        }
        return names
    }

    public static func codexHome(home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["CODEX_HOME"], custom.hasPrefix("/") { return URL(fileURLWithPath: custom, isDirectory: true) }
        return home.appendingPathComponent(".codex", isDirectory: true)
    }

    #if os(macOS)

    public static func openRollouts(excludingDescendantsOf owner: Int32 = getpid()) -> [OpenRollout] {
        var result: [OpenRollout] = []
        for pid in allPIDs() where pid > 1 && pid != owner && name(of: pid) == "codex" {
            guard !descends(pid, from: owner) else { continue }
            for url in openRollouts(of: pid) { result.append((pid, url)) }
        }
        return result
    }

    static func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let filled = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard filled > 0 else { return [] }
        return Array(pids.prefix(Int(filled)))
    }

    static func name(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    static func descends(_ pid: Int32, from owner: Int32) -> Bool {
        var current = pid
        for _ in 0..<16 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            let parent = Int32(bitPattern: info.pbi_ppid)
            if parent == owner { return true }
            guard parent > 1, parent != current else { return false }
            current = parent
        }
        return false
    }

    public static func openRollouts(of pid: Int32) -> [URL] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let used = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return [] }
        var urls: [URL] = []
        for fd in fds.prefix(Int(used) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard isRolloutPath(path), !urls.contains(where: { $0.path == path }) else { continue }
            urls.append(URL(fileURLWithPath: path))
        }
        return urls
    }
    #endif

    public static func isRolloutPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 5, threadID(of: URL(fileURLWithPath: path)) != nil else { return false }
        let folders = parts.suffix(5).dropLast()
        let numeric = folders.dropFirst().allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        return folders.first == "sessions" && numeric
    }
}
