import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum LiveClaudeSessions {
    public static let finishedWindow: TimeInterval = 10 * 60
    public static let fileLimit = 400

    public struct Session: Equatable, Sendable, Identifiable {
        public var pid: Int32
        public var sessionID: String
        public var cwd: String
        public var name: String
        public var busy: Bool
        public var since: Date
        public var entrypoint: String?
        public var model: String?
        public var procStart: String?
        public var id: String { sessionID }
        public var folderName: String { (cwd as NSString).lastPathComponent }

        public init(pid: Int32, sessionID: String, cwd: String, name: String, busy: Bool, since: Date, entrypoint: String? = nil,
                    model: String? = nil, procStart: String? = nil) {
            self.pid = pid; self.sessionID = sessionID; self.cwd = cwd; self.name = name; self.busy = busy; self.since = since
            self.entrypoint = entrypoint; self.model = model; self.procStart = procStart
        }
    }

    public static func parse(_ data: Data) -> (session: Session, procStart: String?)? {
        guard data.count <= 64_000, let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (row["pid"] as? NSNumber)?.int32Value, pid > 1,
              let id = row["sessionId"] as? String, UUID(uuidString: id) != nil,
              let cwd = row["cwd"] as? String, cwd.hasPrefix("/"), cwd.utf8.count <= 4096 else { return nil }
        let status = row["status"] as? String
        let stamp = (row["statusUpdatedAt"] as? NSNumber) ?? (row["updatedAt"] as? NSNumber) ?? (row["startedAt"] as? NSNumber)
        let since = stamp.map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? .distantPast
        var name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { name = (cwd as NSString).lastPathComponent }
        name = String(name.split(whereSeparator: \.isNewline).first ?? "").prefix(80).description
        return (Session(pid: pid, sessionID: id, cwd: cwd, name: name, busy: status == "busy", since: since,
                        entrypoint: row["entrypoint"] as? String, procStart: row["procStart"] as? String), row["procStart"] as? String)
    }

    public static func isCurrent(_ session: Session, now: Date) -> Bool {
        session.busy || now.timeIntervalSince(session.since) <= finishedWindow
    }

    public static func read(directory: URL, now: Date = Date(),
                            isAlive: (Int32, String?) -> Bool = processAlive,
                            model: (Session) -> String? = { _ in nil }) -> [Session] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return [] }
        let dated = files.filter { $0.pathExtension == "json" }.compactMap { url -> (URL, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }
        var byID: [String: Session] = [:]
        for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).prefix(fileLimit) {
            guard let data = try? Data(contentsOf: url), let parsed = parse(data), isCurrent(parsed.session, now: now),
                  isAlive(parsed.session.pid, parsed.procStart) else { continue }
            if let seen = byID[parsed.session.sessionID], seen.since >= parsed.session.since { continue }
            byID[parsed.session.sessionID] = parsed.session
        }
        for (id, session) in byID { byID[id]?.model = model(session) }
        return byID.values.sorted { a, b in
            if a.busy != b.busy { return a.busy }
            return a.since > b.since
        }
    }

    public static func defaultDirectory(home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> URL {
        home.appendingPathComponent(".claude/sessions", isDirectory: true)
    }

    public static func processAlive(_ pid: Int32, procStart: String?) -> Bool {
        guard pid > 1, kill(pid, 0) == 0 || errno == EPERM else { return false }
        guard let procStart, let written = parseProcStart(procStart) else { return true }
        guard let started = startTime(of: pid) else { return false }
        return abs(started.timeIntervalSince(written)) <= 2
    }

    public static func processAliveStrict(_ pid: Int32, procStart: String?) -> Bool {
        guard pid > 1, let procStart, let written = parseProcStart(procStart),
              kill(pid, 0) == 0 || errno == EPERM, let started = startTime(of: pid) else { return false }
        return abs(started.timeIntervalSince(written)) <= 2
    }

    private static let procStartLock = NSLock()
    private static let procStartFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter
    }()

    public static func parseProcStart(_ text: String) -> Date? {
        let words = text.split(separator: " ").joined(separator: " ")
        return procStartLock.withLock {
            procStartFormatter.timeZone = .current
            return procStartFormatter.date(from: words)
        }
    }

    static func startTime(of pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }

    public static func transcript(sessionID: String, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> URL? {
        guard UUID(uuidString: sessionID) != nil else { return nil }
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return nil }
        for folder in folders {
            let file = folder.appendingPathComponent("\(sessionID).jsonl")
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        return nil
    }

    public static func excerpt(of file: URL, limit: Int = 1_500, tailBytes: Int = 512 * 1024) -> String? {
        var lines: [String] = []
        for row in tailRows(of: file, tailBytes: tailBytes) {
            guard let type = row["type"] as? String, type == "user" || type == "assistant",
                  row["isMeta"] as? Bool != true, let message = row["message"] as? [String: Any] else { continue }
            let text = SecretText.scrub(SecretText.scrubCommand(SecretText.cutUserPasswords(spokenText(message["content"])))).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let short = text.count > 400 ? String(text.prefix(400)) + "…" : text
            lines.append("\(type == "user" ? "사용자" : "Claude"): \(short.replacingOccurrences(of: "\n", with: " "))") // copy:prompt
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

    public static func lastModel(of file: URL, tailBytes: Int = 128 * 1024) -> String? {
        for row in tailRows(of: file, tailBytes: tailBytes).reversed() {
            guard row["type"] as? String == "assistant", let message = row["message"] as? [String: Any],
                  let model = message["model"] as? String, !model.hasPrefix("<"), !model.isEmpty, model.utf8.count <= 100 else { continue }
            return model
        }
        return nil
    }

    static func tailRows(of file: URL, tailBytes: Int) -> [[String: Any]] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return [] }
        let start = end > UInt64(tailBytes) ? end - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.read(upToCount: tailBytes) else { return [] }
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data = data[data.index(after: newline)...] }
        return data.split(separator: 0x0A).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }

    static func spokenText(_ content: Any?) -> String {
        if let text = content as? String {
            return text.hasPrefix("<") ? "" : text
        }
        guard let blocks = content as? [[String: Any]] else { return "" }
        return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .filter { !$0.hasPrefix("<") }.joined(separator: " ")
    }
}
