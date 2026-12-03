import Foundation
import Darwin
import DarvisCore
import DarvisHost

private final class LateSaveTries: @unchecked Sendable {
    private let lock = NSLock()
    private var tries = 0
    func next() -> Int { lock.withLock { defer { tries += 1 }; return tries } }
    var count: Int { lock.withLock { tries } }
    private var failed: String?
    var failure: String? { lock.withLock { failed } }

    func save(_ text: String, to file: URL) {
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".editor-\(UUID().uuidString.prefix(8))")
        do {
            try Data(text.utf8).write(to: temporary)
            guard rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            lock.withLock { if failed == nil { failed = "\(file.lastPathComponent): \(error)" } }
        }
    }
}

private final class OpenHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var failed: String?
    var failure: String? { lock.withLock { failed } }

    func open(_ file: URL) {
        lock.withLock {
            guard fd < 0 else { return }
            fd = Darwin.open(file.path, O_RDWR)
            if fd < 0 { failed = "open \(file.lastPathComponent): errno \(errno)" }
        }
    }

    func write(_ text: String) {
        lock.withLock {
            guard fd >= 0 else { return }
            defer { close(fd); fd = -1 }
            let bytes = Array(text.utf8)
            guard ftruncate(fd, 0) == 0, pwrite(fd, bytes, bytes.count, 0) == bytes.count, fsync(fd) == 0 else {
                failed = "write: errno \(errno)"
                return
            }
        }
    }
}

private final class InboxSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var last: AgentInbox.Snapshot?
    func set(_ snapshot: AgentInbox.Snapshot) { lock.withLock { last = snapshot } }
    var snapshot: AgentInbox.Snapshot? { lock.withLock { last } }
}

extension SelfTest {
    static func agentInboxCheck() async throws {
        let root = URL(fileURLWithPath: "/tmp/dvinbox-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        try await inboxReceiverCase(support: support)
        try inboxDecayCase()
        try await inboxRestartCase(root: root)
        try inboxInstallerCase(root: root)
        try inboxRepairCase(root: root)
        try inboxLateSaveCase(root: root)
        try inboxInPlaceWriteCase(root: root)
        try await inboxSenderCase(root: root)
        print("DARVIS_AGENT_HOOK_IN_PLACE_WRITE_OK: a write through a handle opened before the swap survives in the backups")
        print("DARVIS_AGENT_HOOK_LATE_SAVE_OK: a save inside the replace window is kept and edited, every displaced save is a backup")
        print("DARVIS_AGENT_HOOK_REPAIR_OK: removed hook back, late Codex connected, 4th removal in an hour stops, refused file waits, off writes nothing")
        print("DARVIS_AGENT_INBOX_OK: token, limits, stale decay, restart, installer keeps foreign hooks, sender exit 0")
    }

    private static func inboxEvent(_ id: String = "sess-1", state: AgentInbox.State = .waiting) -> AgentInbox.Event {
        AgentInbox.Event(agent: .claude, sessionID: id, cwd: "/tmp/project", state: state, message: "허용할까요?", hook: "Notification") // copy:fixture
    }

    private static func inboxReceiverCase(support: URL) async throws {
        let store = AgentInboxStore(file: AgentInboxStore.defaultFile(support: support))
        let seen = InboxSeen()
        let server = AgentInboxServer(support: support, store: store) { seen.set($0) }
        let endpoint = try server.start()
        defer { server.stop() }
        var info = stat()
        let file = AgentInbox.endpointURL(support: support).path
        try require(lstat(file, &info) == 0 && (info.st_mode & 0o777) == 0o600
                    && stat((file as NSString).deletingLastPathComponent, &info) == 0 && (info.st_mode & 0o777) == 0o700,
                    "the address file is 0600 in a 0700 folder")
        try require(AgentInbox.readEndpoint(AgentInbox.endpointURL(support: support)) == endpoint && endpoint.token.count == 64,
                    "the address file holds the port and a 64-hex token")
        try require(lstat(support.appendingPathComponent("agent-inbox/token").path, &info) == 0 && (info.st_mode & 0o777) == 0o600,
                    "the token file is 0600")

        let bodyData = try JSONEncoder().encode(inboxEvent())
        try require(AgentInbox.post(body: bodyData, to: endpoint, token: nil) == .refused(401), "no token: 401")
        try require(AgentInbox.post(body: bodyData, to: endpoint, token: String(repeating: "0", count: 64)) == .refused(401), "wrong token: 401")
        try require(AgentInbox.post(body: bodyData, to: endpoint, token: String(endpoint.token.dropLast())) == .refused(401), "short token: 401")
        try require(AgentInbox.post(body: bodyData, to: endpoint, token: endpoint.token, path: "/other") == .refused(404), "other path: 404")
        let big = Data(#"{"agent":"claude","sessionID":"s","cwd":"/tmp","state":"waiting","message":""#.utf8)
            + Data(repeating: 0x61, count: AgentInbox.maxBodyBytes) + Data(#""}"#.utf8)
        try require(AgentInbox.post(body: big, to: endpoint, token: endpoint.token) == .refused(413), "over 16 KB: 413")
        try require(AgentInbox.post(body: Data("not json".utf8), to: endpoint, token: endpoint.token) == .refused(400), "not JSON: 400")
        let badID = #"{"agent":"claude","sessionID":"../../etc","cwd":"/tmp","state":"waiting"}"#
        try require(AgentInbox.post(body: Data(badID.utf8), to: endpoint, token: endpoint.token) == .refused(400), "bad session id: 400")
        let relative = #"{"agent":"claude","sessionID":"s1","cwd":"tmp","state":"waiting"}"#
        try require(AgentInbox.post(body: Data(relative.utf8), to: endpoint, token: endpoint.token) == .refused(400), "relative cwd: 400")
        let badState = #"{"agent":"claude","sessionID":"s1","cwd":"/tmp","state":"exploded"}"#
        try require(AgentInbox.post(body: Data(badState.utf8), to: endpoint, token: endpoint.token) == .refused(400), "unknown state: 400")
        try require(await store.snapshot.sessions.isEmpty, "nothing refused was stored")

        try require(rawStatus(port: endpoint.port, request: "POST \(AgentInbox.eventPath) HTTP/1.1\r\nOrigin: http://evil.example\r\n\(AgentInbox.tokenHeader): \(endpoint.token)\r\nContent-Length: \(bodyData.count)\r\n\r\n", body: bodyData) == 403,
                    "a request with Origin: 403")
        try require(rawStatus(port: endpoint.port, request: "GET \(AgentInbox.eventPath) HTTP/1.1\r\n\(AgentInbox.tokenHeader): \(endpoint.token)\r\n\r\n", body: Data()) == 405,
                    "GET: 405")

        let extra = #"{"agent":"claude","sessionID":"sess-1","cwd":"/tmp/project","state":"waiting","message":"a\u0007b","future":{"x":1}}"#
        try require(AgentInbox.post(body: Data(extra.utf8), to: endpoint, token: endpoint.token) == .accepted, "unknown fields are ignored: accepted")
        let stored = await store.snapshot.sessions
        try require(stored.count == 1 && stored[0].state == .waiting && stored[0].message == "a b", "the event is stored, control characters gone")
        try require(seen.snapshot?.sessions.count == 1, "the app hears the new snapshot")

        let slow = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(slow) }
        _ = connectLoopback(slow, port: endpoint.port)
        _ = "POST /v1".withCString { send(slow, $0, strlen($0), 0) }
        try require(AgentInbox.post(inboxEvent("sess-2", state: .working), to: endpoint) == .accepted, "a stalled client does not block another")

        server.stop()
        try require(!FileManager.default.fileExists(atPath: file), "stop removes the address file")
        try require(AgentInbox.post(inboxEvent(), to: endpoint) == .unreachable, "after stop the port is closed")
    }

    private static func connectLoopback(_ fd: Int32, port: UInt16) -> Bool {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    private static func rawStatus(port: UInt16, request: String, body: Data) -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var limit = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        guard connectLoopback(fd, port: port) else { return nil }
        var data = Data(request.utf8)
        data.append(body)
        _ = data.withUnsafeBytes { send(fd, $0.baseAddress!, $0.count, 0) }
        var buffer = [UInt8](repeating: 0, count: 128)
        let got = recv(fd, &buffer, buffer.count, 0)
        guard got > 12 else { return nil }
        return Int(String(decoding: buffer[9..<12], as: UTF8.self))
    }

    private static func inboxDecayCase() throws {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        var snapshot = AgentInbox.Snapshot()
        snapshot = snapshot.applying(inboxEvent("a", state: .waiting), now: start)
        snapshot = snapshot.applying(inboxEvent("b", state: .working), now: start)
        snapshot = snapshot.applying(inboxEvent("c", state: .done), now: start)
        snapshot = snapshot.applying(inboxEvent("d", state: .blocked), now: start.addingTimeInterval(60))
        let early = snapshot.summary(now: start.addingTimeInterval(29 * 60))
        try require(early.total == 4 && early.waiting.map(\.sessionID) == ["d", "a"], "before 30 min: 4 sessions, the approval first: \(early.waiting.map(\.sessionID))")
        try require(early.line == "세션 4개 중 2개 답 기다리는 중", "the notch line: \(early.line ?? "nil")") // copy:fixture
        let late = snapshot.summary(now: start.addingTimeInterval(30 * 60 + 30))
        try require(late.total == 2 && late.waiting.map(\.sessionID) == ["d"], "past 30 min a quiet waiting/working session no longer counts; done stays")
        let later = snapshot.summary(now: start.addingTimeInterval(32 * 60))
        try require(later.waiting.isEmpty && later.line == nil && later.total == 1, "every explicit state decays; no line")
        let woken = snapshot.applying(inboxEvent("a", state: .working), now: start.addingTimeInterval(40 * 60))
        try require(woken.sessions.first { $0.sessionID == "a" }?.message == nil, "working clears the waiting text")
        try require(!snapshot.applying(inboxEvent("a", state: .ended), now: start).sessions.contains { $0.sessionID == "a" }, "ended removes")
        try require(snapshot.pruned(now: start.addingTimeInterval(25 * 3600)).sessions.isEmpty, "a day of silence forgets")
        let dayOld = AgentInbox.Snapshot().applying(inboxEvent("old", state: .done), now: start)
            .applying(inboxEvent("new", state: .waiting), now: start.addingTimeInterval(24 * 3600 - 60))
        try require(dayOld.summary(now: start.addingTimeInterval(24 * 3600 + 60)).line == "세션 1개 중 1개 답 기다리는 중", // copy:fixture
                    "a day-old done session is not counted")
        var many = AgentInbox.Snapshot()
        for index in 0..<120 { many = many.applying(inboxEvent("s\(index)"), now: start.addingTimeInterval(Double(index))) }
        try require(many.sessions.count == 100 && !many.sessions.contains { $0.sessionID == "s0" }, "at most 100, oldest out")

        func claude(_ hook: String, _ extra: String = "") -> AgentInbox.Event? {
            AgentInbox.claudeEvent(Data(#"{"session_id":"abc-1","cwd":"/tmp/p","hook_event_name":"\#(hook)"\#(extra)}"#.utf8))
        }
        try require(claude("Notification", ##","notification_type":"permission_prompt","message":"Claude needs your permission""##)?.state == .blocked, "permission prompt → blocked")
        try require(claude("Notification", ##","notification_type":"idle_prompt","message":"waiting""##)?.state == .waiting, "idle prompt → waiting")
        try require(claude("PermissionRequest", ##","tool_name":"Bash""##)?.state == .blocked, "PermissionRequest → blocked")
        try require(claude("Stop")?.state == .done && claude("UserPromptSubmit")?.state == .working && claude("SessionEnd")?.state == .ended, "stop, prompt, end")
        try require(claude("PreCompact") == nil, "hooks the inbox does not follow are dropped")
        try require(AgentInbox.claudeEvent(Data(#"{"session_id":"a b","cwd":"/tmp","hook_event_name":"Stop"}"#.utf8)) == nil, "a bad id is dropped")
        let codex = AgentInbox.codexEvent(Data(#"{"type":"agent-turn-complete","thread-id":"019a-ff","cwd":"/tmp/q","last-assistant-message":"끝"}"#.utf8)) // copy:fixture
        try require(codex?.state == .done && codex?.agent == .codex && codex?.sessionID == "019a-ff", "codex turn complete → done")
    }

    private static func inboxRestartCase(root: URL) async throws {
        let file = root.appendingPathComponent("restart/agent-inbox/sessions.json")
        let first = AgentInboxStore(file: file)
        let at = Date(timeIntervalSince1970: 2_000_000_000)
        await first.apply(inboxEvent("keep", state: .blocked), now: at)
        await first.apply(inboxEvent("two", state: .working), now: at)
        await first.flush()
        let before = await first.snapshot
        let second = AgentInboxStore(file: file)
        try require(await second.snapshot == before, "a new store (a restart) reads the same sessions")
        var info = stat()
        try require(stat(file.path, &info) == 0 && (info.st_mode & 0o777) == 0o600, "sessions.json is 0600")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).filter { $0.contains(".tmp-") }
        try require(leftovers.isEmpty, "no temporary files left: \(leftovers)")
        try Data("{broken".utf8).write(to: file)
        try require(await AgentInboxStore(file: file).snapshot.sessions.isEmpty, "a broken file starts empty, no crash")
        try await inboxCoalesceCase(root: root)
    }

    private static func inboxCoalesceCase(root: URL) async throws {
        let file = root.appendingPathComponent("coalesce/agent-inbox/sessions.json")
        let store = AgentInboxStore(file: file, saveDelay: .seconds(3600))
        let at = Date(timeIntervalSince1970: 2_000_000_000)
        for index in 0..<40 {
            await store.apply(inboxEvent("burst-\(index % 5)", state: index.isMultiple(of: 2) ? .working : .done), now: at.addingTimeInterval(Double(index)))
        }
        try require(await store.saveCount == 0 && !FileManager.default.fileExists(atPath: file.path), "a burst is not written per hook")
        await store.flush()
        try require(await store.saveCount == 1, "the burst is written once: \(await store.saveCount)")
        try require(await AgentInboxStore(file: file).snapshot == store.snapshot, "the written file holds the last state")
        await store.flush()
        try require(await store.saveCount == 1, "a flush with nothing waiting writes nothing")
        let last = await store.snapshot
        await store.apply(inboxEvent("burst-4", state: .done), now: at.addingTimeInterval(39))
        if await store.snapshot == last {
            await store.flush()
            try require(await store.saveCount == 1, "an event that changes nothing writes nothing")
        }
        await store.close()
        await store.apply(inboxEvent("late", state: .done), now: at.addingTimeInterval(50))
        try require(await AgentInboxStore(file: file).snapshot.sessions.contains { $0.sessionID == "late" }, "after close a late hook is written at once")

        let timed = root.appendingPathComponent("coalesce-timer/agent-inbox/sessions.json")
        let quick = AgentInboxStore(file: timed, saveDelay: .milliseconds(50))
        await quick.apply(inboxEvent("timer", state: .working), now: at)
        var waited = 0
        while await quick.saveCount == 0, waited < 100 { try await Task.sleep(for: .milliseconds(50)); waited += 1 }
        try require(await quick.saveCount == 1, "a pending save is written after the delay")
    }

    private static func inboxInstallerCase(root: URL) throws {
        let home = root.appendingPathComponent("home", isDirectory: true)
        let claude = home.appendingPathComponent(".claude/settings.json")
        let codex = home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hook = root.appendingPathComponent("app/Contents/MacOS/darvis-agent-hook")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: hook)
        chmod(hook.path, 0o755)
        let settings = """
        {"model":"opus","permissions":{"allow":["Bash(ls:*)"]},
         "hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/other-stop","timeout":9}]}],
                  "PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"guard.sh"}]}]}}
        """
        try Data(settings.utf8).write(to: claude)
        let toml = "model = \"gpt-6.1-sol\"\nnotify = [\"/opt/Other App/notify\", \"turn-ended\"] # keep\n\n[desktop]\nfoo = 1\n"
        try Data(toml.utf8).write(to: codex)
        let installer = AgentHookInstaller(claudeSettings: claude, codexConfig: codex,
                                           backups: root.appendingPathComponent("support/agent-inbox/backups"), hookPath: hook.path)
        try installer.install()
        try installer.install()
        let installed = try JSONSerialization.jsonObject(with: Data(contentsOf: claude)) as! [String: Any]
        let hooks = installed["hooks"] as! [String: Any]
        func ours(_ event: String) -> Int {
            ((hooks[event] as? [[String: Any]]) ?? []).flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
                .filter { ($0["command"] as? String)?.contains("darvis-agent-hook") == true }.count
        }
        try require(AgentHookInstaller.claudeEvents.allSatisfy { ours($0) == 1 }, "each followed event has exactly one Darvis hook (installed twice)")
        let stop = hooks["Stop"] as! [[String: Any]]
        try require((stop.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String == "/usr/local/bin/other-stop" && stop.count == 2,
                    "the foreign Stop hook stays first")
        try require((hooks["PreToolUse"] as? [[String: Any]])?.count == 1 && installed["model"] as? String == "opus", "other events and keys stay")
        let chained = try String(contentsOf: codex, encoding: .utf8)
        try require(chained == "model = \"gpt-6.1-sol\"\nnotify = [\"\(hook.path)\", \"--agent\", \"codex\", \"--then\", \"/opt/Other App/notify\", \"turn-ended\"]\n\n[desktop]\nfoo = 1\n",
                    "codex notify chains the other program in place; other lines byte for byte: \(chained)")
        try require(installer.status() == .init(claude: true, codex: true), "status reads both installed")

        try installer.uninstall()
        let removed = try JSONSerialization.jsonObject(with: Data(contentsOf: claude)) as! NSDictionary
        let original = try JSONSerialization.jsonObject(with: Data(settings.utf8)) as! NSDictionary
        try require(removed.isEqual(to: original as! [AnyHashable: Any]), "uninstall gives back the same settings")
        try require(try String(contentsOf: codex, encoding: .utf8) == "model = \"gpt-6.1-sol\"\nnotify = [\"/opt/Other App/notify\", \"turn-ended\"]\n\n[desktop]\nfoo = 1\n",
                    "uninstall puts the other notify back (its trailing comment aside)")
        try require(installer.status() == .init(claude: false, codex: false), "status reads both removed")
        let untouched = try Data(contentsOf: claude)
        try installer.uninstall()
        try require(try Data(contentsOf: claude) == untouched, "uninstall with nothing of Darvis's leaves the bytes alone")

        let plain = "[desktop]\nfoo = 1\n"
        try Data(plain.utf8).write(to: codex)
        try installer.install()
        try require(try String(contentsOf: codex, encoding: .utf8) == "notify = [\"\(hook.path)\", \"--agent\", \"codex\"]\n" + plain, "a lone notify goes on top")
        try installer.uninstall()
        try require(try String(contentsOf: codex, encoding: .utf8) == plain, "removed to the same bytes")

        let multi = "notify = [\n  \"x\",\n]\n"
        try Data(multi.utf8).write(to: codex)
        try Data("{ not json".utf8).write(to: claude)
        try require((try? installer.install()) == nil, "unreadable settings refuse the install")
        try require(try String(contentsOf: claude, encoding: .utf8) == "{ not json" && (try String(contentsOf: codex, encoding: .utf8)) == multi,
                    "unreadable files are left alone")
        try Data(settings.utf8).write(to: claude)
        try require((try? installer.install()) == nil, "a multi-line notify refuses")
        try require(try String(contentsOf: codex, encoding: .utf8) == multi, "the multi-line notify is left alone")
        let backups = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("support/agent-inbox/backups").path)
        try require(backups.contains { $0.hasPrefix("claude-settings.json-") } && backups.contains { $0.hasPrefix("codex-config.toml-") },
                    "both files were backed up before a change: \(backups)")
        let missing = AgentHookInstaller(claudeSettings: claude, codexConfig: codex, backups: root, hookPath: "/nope/darvis-agent-hook")
        try require((try? missing.install()) == nil, "no sender: refused")

        let mention = #"{"hooks":{"PreToolUse":[{"matcher":"","hooks":[{"type":"command","command":"python3 /opt/check.py --exclude darvis-agent-hook"}]}]}}"#
        let kept = try AgentHookInstaller.claudeSettings(installing: nil, into: Data(mention.utf8))
        try require(kept == Data(mention.utf8), "a foreign hook mentioning darvis-agent-hook survives removal")
        let withOurs = try AgentHookInstaller.claudeSettings(installing: hook.path, into: Data(mention.utf8))
        let cleaned = try AgentHookInstaller.claudeSettings(installing: nil, into: withOurs)
        let cleanedHooks = (try JSONSerialization.jsonObject(with: cleaned) as? [String: Any])?["hooks"] as? [String: Any]
        try require(cleanedHooks?.keys.sorted() == ["PreToolUse"], "install then remove keeps only the foreign PreToolUse")
        for (label, text) in [("quoted key", "\"notify\" = [\"/usr/bin/true\"]\n"),
                              ("literal-quoted key", "'notify' = [\"/usr/bin/true\"]\n"),
                              ("notify in a table", "[profiles.x]\nnotify = [\"/usr/bin/true\"]\n")] {
            try require((try? AgentHookInstaller.codexConfig(installing: hook.path, into: text)) == nil, "\(label): refused, not doubled")
        }
        let quote = String(repeating: "\"", count: 3)
        let instructions = "developer_instructions = \(quote)\nnotify = [\"example\"]\n[not-a-table]\n\(quote)\nnotify = [\"/usr/bin/true\"]\n"
        let read = try AgentHookInstaller.codexConfig(installing: hook.path, into: instructions)
        try require(read == "developer_instructions = \(quote)\nnotify = [\"example\"]\n[not-a-table]\n\(quote)\nnotify = [\"\(hook.path)\", \"--agent\", \"codex\", \"--then\", \"/usr/bin/true\"]\n",
                    "text inside a multi-line string is skipped; the real notify is chained: \(read)")
        try require(try AgentHookInstaller.codexConfig(installing: nil, into: read) == instructions, "and removed to the same bytes")
        let printer = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"'/usr/bin/printf' '%s\\n' '/opt/darvis-agent-hook' --agent claude 2>/dev/null || true"}]}]}}"#
        try require(try AgentHookInstaller.claudeSettings(installing: nil, into: Data(printer.utf8)) == Data(printer.utf8), "a printf of the path is foreign")
        let real = "notify = [\"\(hook.path)\", \"--agent\", \"codex\", \"--then\", \"/usr/bin/true\"]"
        for text in ["developer_instructions = \(quote)\nWrite \\\(quote) in examples\nnotify = [\"example\"]\n\(quote)\nnotify = [\"/usr/bin/true\"]\n",
                     "# Use \(quote) for developer instructions\nnotify = [\"/usr/bin/true\"]\n",
                     "developer_instructions = 'Use \(quote) for blocks'\nnotify = [\"/usr/bin/true\"]\n"] {
            let out = try AgentHookInstaller.codexConfig(installing: hook.path, into: text)
            try require(out == text.replacingOccurrences(of: "\n\(quote)\nnotify = [\"/usr/bin/true\"]", with: "\n\(quote)\n\(real)")
                            .replacingOccurrences(of: "\nnotify = [\"/usr/bin/true\"]", with: "\n\(real)"),
                        "the real notify is the one chained: \(out)")
        }
    }

    static func inboxRepairCase(root: URL) throws {
        let fm = FileManager.default
        let home = root.appendingPathComponent("repair-home", isDirectory: true)
        let claude = home.appendingPathComponent(".claude/settings.json")
        let codexFolder = home.appendingPathComponent(".codex", isDirectory: true)
        let codex = codexFolder.appendingPathComponent("config.toml")
        let backups = root.appendingPathComponent("repair-support/agent-inbox/backups", isDirectory: true)
        try fm.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hook = root.appendingPathComponent("repair-app/Contents/MacOS/darvis-agent-hook")
        try fm.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: hook)
        chmod(hook.path, 0o755)
        let installer = AgentHookInstaller(claudeSettings: claude, codexConfig: codex, backups: backups, hookPath: hook.path)
        let foreign = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/other-stop","timeout":9}]}]}}"#
        try Data(foreign.utf8).write(to: claude)
        try installer.install()
        func backupCount() -> Int { ((try? fm.contentsOfDirectory(atPath: backups.path)) ?? []).count }
        func foreignStop() throws -> Bool {
            let root = try JSONSerialization.jsonObject(with: Data(contentsOf: claude)) as? [String: Any]
            let stop = (root?["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]]
            return (stop?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String == "/usr/local/bin/other-stop"
        }
        func dropDarvis() throws {
            try AgentHookInstaller.claudeSettings(installing: nil, into: Data(contentsOf: claude)).write(to: claude)
        }
        var now: TimeInterval = 1_000
        var on = true
        let repair = AgentHookRepair(installer: installer, clock: { now }, isOn: { on })

        try dropDarvis()
        try require(installer.status().claude == false, "the hook is gone after the rewrite")
        let before = backupCount()
        let first = repair.check()
        try require(first[.claude] == .repaired && installer.status().claude, "one check puts the hook back: \(first)")
        try require(try foreignStop(), "the foreign Stop hook is unchanged")
        try require(backupCount() == before + 1, "a backup was added before the repair")
        var partial = try JSONSerialization.jsonObject(with: Data(contentsOf: claude)) as! [String: Any]
        var partialHooks = partial["hooks"] as! [String: Any]
        partialHooks.removeValue(forKey: "SessionEnd")
        partial["hooks"] = partialHooks
        try JSONSerialization.data(withJSONObject: partial).write(to: claude)
        try require(installer.status().claude == false, "a partly removed hook reads as 끊김")
        now += 30
        try require(repair.check()[.claude] == .repaired && installer.status().claude, "a partly removed hook is repaired")

        try require(!fm.fileExists(atPath: codex.path), "no Codex config before its folder exists")
        now += 30
        try require(repair.check()[.codex] == .absent && !fm.fileExists(atPath: codex.path), "no Codex folder: nothing written")
        try fm.createDirectory(at: codexFolder, withIntermediateDirectories: true)
        now += 30
        try require(repair.check()[.codex] == .repaired, "the next check connects the late Codex")
        try require(AgentHookInstaller.codexHasHook(try String(contentsOf: codex, encoding: .utf8)), "Codex config has Darvis's notify")

        now += 30
        try dropDarvis()
        try require(repair.check()[.claude] == .repaired, "third repair in the hour")
        now += 30
        try dropDarvis()
        let stopped = repair.check()
        try require(stopped[.claude] == .stopped && installer.status().claude == false, "the 4th removal is left alone: \(stopped)")
        try require(repair.failure?.contains("Claude Code") == true, "failure names the agent: \(repair.failure ?? "nil")")
        try require(stopped[.codex] == .fine, "Codex keeps its own count")
        let aside = home.appendingPathComponent(".claude-aside", isDirectory: true)
        try fm.moveItem(at: claude.deletingLastPathComponent(), to: aside)
        now += 30
        try require(repair.check()[.claude] == .stopped && repair.failure?.contains("Claude Code") == true,
                    "a stop and its reason hold while the folder is away")
        try fm.moveItem(at: aside, to: claude.deletingLastPathComponent())
        now += 30
        try require(repair.check()[.claude] == .stopped && installer.status().claude == false && repair.failure?.contains("Claude Code") == true,
                    "and after it is back")
        now += 7_200
        try require(repair.check()[.claude] == .stopped && installer.status().claude == false, "a later clock does not restart repairs")
        let fresh = AgentHookRepair(installer: installer, clock: { now }, isOn: { on })
        try require(fresh.check()[.claude] == .repaired && fresh.failure == nil, "off then on (a new repair state) repairs again")
        let edge = AgentHookRepair(installer: installer, clock: { now }, isOn: { on })
        for _ in 0..<3 {
            try dropDarvis()
            try require(edge.check()[.claude] == .repaired, "three repairs within the hour")
        }
        now += AgentHookRepair.window
        try dropDarvis()
        try require(edge.check()[.claude] == .repaired, "an hour later the window has room again")

        let refusing = AgentHookRepair(installer: installer, clock: { now }, isOn: { on })
        try Data("{ not json".utf8).write(to: claude)
        let bad = try Data(contentsOf: claude)
        let refusedBackups = backupCount()
        try require(refusing.check()[.claude] == .refused && refusing.failure != nil, "a file that does not parse sets failure")
        try require(try Data(contentsOf: claude) == bad, "its bytes are unchanged")
        now += 30
        try require(refusing.check()[.claude] == .waiting, "no retry while size and mtime stay")
        try require(try Data(contentsOf: claude) == bad && backupCount() == refusedBackups, "nothing written while waiting")
        try Data(foreign.utf8).write(to: claude)
        now += 30
        try require(refusing.check()[.claude] == .repaired && installer.status().claude && refusing.failure == nil,
                    "after a valid rewrite the next check repairs it")

        on = false
        try dropDarvis()
        let offBytes = try Data(contentsOf: claude)
        let offBackups = backupCount()
        let off = AgentHookRepair(installer: installer, clock: { now }, isOn: { on })
        for _ in 0..<3 {
            now += 30
            try require(off.check().isEmpty && refusing.check().isEmpty, "off: the check does nothing")
        }
        try require(try Data(contentsOf: claude) == offBytes && backupCount() == offBackups, "off: no write, no backup")
    }

    static func inboxLateSaveCase(root: URL) throws {
        let fm = FileManager.default
        let home = root.appendingPathComponent("late-home", isDirectory: true)
        let claude = home.appendingPathComponent(".claude/settings.json")
        let codex = home.appendingPathComponent(".codex/config.toml")
        let backups = root.appendingPathComponent("late-support/agent-inbox/backups", isDirectory: true)
        try fm.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hook = root.appendingPathComponent("late-app/Contents/MacOS/darvis-agent-hook")
        try fm.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: hook)
        chmod(hook.path, 0o755)
        var installer = AgentHookInstaller(claudeSettings: claude, codexConfig: codex, backups: backups, hookPath: hook.path)
        func backedUp() -> [Data] {
            ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []).compactMap { try? Data(contentsOf: $0) }
        }
        func model(_ file: URL) -> String? {
            ((try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any])?["model"] as? String
        }

        try Data(#"{"model":"opus"}"#.utf8).write(to: claude)
        let claudeTries = LateSaveTries()
        installer.beforeReplace = { file in if claudeTries.next() == 0 { claudeTries.save(#"{"model":"sonnet"}"#, to: file) } }
        try installer.install(.claude)
        try require(claudeTries.failure == nil, "the editor's save: \(claudeTries.failure ?? "")")
        try require(model(claude) == "sonnet", "the late save stays: model is \(model(claude) ?? "missing")")
        try require(installer.status().claude, "Darvis's hook is on every followed event after the retry")
        try require(backedUp().contains(Data(#"{"model":"sonnet"}"#.utf8)), "the displaced late save is a backup")

        try fm.removeItem(at: claude)
        let createTries = LateSaveTries()
        installer.beforeReplace = { file in if createTries.next() == 0 { createTries.save(#"{"model":"haiku"}"#, to: file) } }
        try installer.install(.claude)
        try require(createTries.failure == nil && createTries.count == 2, "one created file, then a clean try: \(createTries.failure ?? "\(createTries.count) tries")")
        try require(model(claude) == "haiku" && installer.status().claude, "a file created inside the window is kept and edited")

        let leftover = claude.deletingLastPathComponent().appendingPathComponent(".settings.json.tmp-DEADBEEF")
        try Data(#"{"model":"crashed"}"#.utf8).write(to: leftover)
        installer.beforeReplace = nil
        try AgentHookInstaller.claudeSettings(installing: nil, into: Data(contentsOf: claude)).write(to: claude)
        try installer.install(.claude)
        try require(!fm.fileExists(atPath: leftover.path) && backedUp().contains(Data(#"{"model":"crashed"}"#.utf8)),
                    "the next change moves a stopped change's temporary file into the backups")

        try Data("model = \"gpt-6.1-sol\"\n".utf8).write(to: codex)
        let codexSaves = (1...3).map { "model = \"late-\($0)\"\n# save \($0)\n" }
        for index in 0..<20 {
            try Data("older \(index)\n".utf8).write(to: backups.appendingPathComponent("codex-config.toml-20991231-2359\(String(format: "%02d", index))-0000.bak"))
        }
        let codexTries = LateSaveTries()
        installer.beforeReplace = { file in
            let index = codexTries.next()
            if index < codexSaves.count { codexTries.save(codexSaves[index], to: file) }
        }
        var reason = ""
        do { try installer.install(.codex) } catch { reason = error.localizedDescription }
        try require(codexTries.failure == nil, "the program's saves: \(codexTries.failure ?? "")")
        try require(reason == "설정 파일이 계속 바뀜 · 잠시 뒤 다시", "install(.codex) throws the usual reason: \(reason)")
        try require(codexTries.count == 3, "three tries: \(codexTries.count)")
        try require(try Data(contentsOf: codex) == Data(codexSaves[2].utf8), "the Codex config holds the last save's exact bytes")
        let kept = backedUp()
        try require(codexSaves.allSatisfy { kept.contains(Data($0.utf8)) }, "each displaced save is a backup file")
        installer.beforeReplace = nil
    }

    static func inboxInPlaceWriteCase(root: URL) throws {
        let fm = FileManager.default
        let home = root.appendingPathComponent("inplace-home", isDirectory: true)
        let claude = home.appendingPathComponent(".claude/settings.json")
        let codex = home.appendingPathComponent(".codex/config.toml")
        let backups = root.appendingPathComponent("inplace-support/agent-inbox/backups", isDirectory: true)
        try fm.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: codex.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hook = root.appendingPathComponent("inplace-app/Contents/MacOS/darvis-agent-hook")
        try fm.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: hook)
        chmod(hook.path, 0o755)
        var installer = AgentHookInstaller(claudeSettings: claude, codexConfig: codex, backups: backups, hookPath: hook.path)
        func kept(_ bytes: String, at target: URL) -> Bool {
            let files = ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []) + [target]
            return files.contains { (try? Data(contentsOf: $0)) == Data(bytes.utf8) }
        }

        for (agent, target, before, late) in [(AgentHookInstaller.Agent.claude, claude, #"{"model":"opus"}"#, #"{"model":"sonnet"}"#),
                                              (.codex, codex, "model = \"gpt-6.1-sol\"\n", "model = \"gpt-6.2-sol\"\n")] {
            try Data(before.utf8).write(to: target)
            let prefix = agent == .claude ? "claude-settings.json-" : "codex-config.toml-"
            try fm.createDirectory(at: backups, withIntermediateDirectories: true)
            let history = (0..<20).map { "\(prefix)20000101-0000\(String(format: "%02d", $0))-0000.bak" }
            for name in history { try Data("older \(name)\n".utf8).write(to: backups.appendingPathComponent(name)) }
            let handle = OpenHandle()
            installer.beforeReplace = { file in handle.open(file) }
            installer.afterDisplacedRead = { _ in handle.write(late) }
            try installer.install(agent)
            try require(handle.failure == nil, "the script's handle: \(handle.failure ?? "")")
            try require(installer.status()[agent], "\(agent): Darvis's hook is in")
            try require(kept(late, at: target), "\(agent): the write through the open handle is a file in the backups or at the target")
            let left = Set(((try? fm.contentsOfDirectory(atPath: backups.path)) ?? []).filter { $0.hasPrefix(prefix) })
            try require(left.count == 20 && left.isSuperset(of: history.dropFirst()), "\(agent): one new backup, the 19 newest older ones stay: \(left.count)")
        }
        installer.beforeReplace = nil
        installer.afterDisplacedRead = nil
    }

    private static func inboxSenderCase(root: URL) async throws {
        let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let payload = Data(#"{"session_id":"sender-1","cwd":"/tmp","hook_event_name":"Notification","notification_type":"idle_prompt","message":"hi"}"#.utf8)
        func hook(_ arguments: [String], input: Data = Data()) -> (status: Int32, output: String, seconds: Double) {
            let started = Date()
            let command = ChildProcess.Command(executable: me, arguments: ["--as-agent-hook"] + arguments, environment: [:], input: input)
            let result = ChildProcess.spawnBlocking(command, timeout: 10)
            return (result.status, result.output, Date().timeIntervalSince(started))
        }
        let nowhere = root.appendingPathComponent("no/agent-inbox.json").path
        let down = hook(["--agent", "claude", "--endpoint", nowhere], input: payload)
        try require(down.status == 0 && down.output.isEmpty && down.seconds < 2, "no Darvis: exit 0, silent, fast (\(down))")
        let support = root.appendingPathComponent("sender", isDirectory: true)
        let dead = AgentInbox.Endpoint(port: 9, token: String(repeating: "a", count: 64), pid: 1)
        let deadFile = support.appendingPathComponent("dead.json")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONEncoder().encode(dead).write(to: deadFile)
        chmod(deadFile.path, 0o600)
        let crashed = hook(["--agent", "claude", "--endpoint", deadFile.path], input: payload)
        try require(crashed.status == 0 && crashed.output.isEmpty && crashed.seconds < 3, "stale address: exit 0, silent (\(crashed))")
        let hang = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(hang) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(hang, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(hang, 4)
        var bound = sockaddr_in(); var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(hang, $0, &length) } }
        let hangFile = support.appendingPathComponent("hang.json")
        try JSONEncoder().encode(AgentInbox.Endpoint(port: UInt16(bigEndian: bound.sin_port), token: dead.token, pid: 1)).write(to: hangFile)
        chmod(hangFile.path, 0o600)
        let slow = hook(["--agent", "claude", "--endpoint", hangFile.path], input: payload)
        try require(slow.status == 0 && slow.output.isEmpty && slow.seconds < 4, "a receiver that never answers: exit 0 within the alarm (\(slow))")
        chmod(hangFile.path, 0o644)
        try require(AgentInbox.readEndpoint(hangFile) == nil, "an address file readable by others is ignored")

        let store = AgentInboxStore(file: AgentInboxStore.defaultFile(support: support))
        let server = AgentInboxServer(support: support, store: store) { _ in }
        try server.start()
        defer { server.stop() }
        let live = AgentInbox.endpointURL(support: support).path
        let up = hook(["--agent", "claude", "--endpoint", live], input: payload)
        try require(up.status == 0 && up.output.isEmpty, "Darvis up: exit 0, silent")
        try require(await store.snapshot.sessions.first?.sessionID == "sender-1", "the hook's event reached the inbox")
        let marker = support.appendingPathComponent("chained.txt")
        let codexJSON = #"{"type":"agent-turn-complete","thread-id":"codex-9","cwd":"/tmp","last-assistant-message":"ok"}"#
        let codex = hook(["--agent", "codex", "--endpoint", live, "--then", "/bin/sh", "-c", "printf '%s' \"$1\" > '\(marker.path)'", "sh", codexJSON])
        try require(codex.status == 0, "codex notify exits 0")
        var chained = ""
        for _ in 0..<40 where chained.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            chained = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
        }
        try require(chained == codexJSON, "the chained notify program got the same JSON last: \(chained)")
        try require(await store.snapshot.sessions.contains { $0.sessionID == "codex-9" && $0.agent == .codex }, "the codex event reached the inbox")
    }
}
