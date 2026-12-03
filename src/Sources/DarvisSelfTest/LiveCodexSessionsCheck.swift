import Foundation
import DarvisCore
import DarvisUI

extension SelfTest {
    @MainActor static func liveCodexSessionsCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-live-codex-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        let day = root.appendingPathComponent("sessions/2026/11/28")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        func line(_ row: [String: Any]) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self) }
        func meta(_ id: String, cwd: String, source: Any, padding: Int = 0) -> [String: Any] {
            ["type": "session_meta", "payload": ["id": id, "cwd": cwd, "source": source, "originator": "codex_cli_rs",
                                                 "base_instructions": ["text": String(repeating: "x", count: padding)]]]
        }
        func user(_ text: String) -> [String: Any] {
            ["type": "event_msg", "payload": ["type": "item_completed", "item": ["type": "UserMessage", "content": [["type": "text", "text": text]]]]]
        }
        func agent(_ text: String) -> [String: Any] {
            ["type": "event_msg", "payload": ["type": "item_completed", "item": ["type": "AgentMessage", "content": [["type": "Text", "text": text]]]]]
        }
        func turn(_ model: String, cwd: String) -> [String: Any] { ["type": "turn_context", "payload": ["model": model, "cwd": cwd]] }
        let started: [String: Any] = ["type": "event_msg", "payload": ["type": "task_started"]]
        let complete: [String: Any] = ["type": "event_msg", "payload": ["type": "task_complete"]]
        let command: [String: Any] = ["type": "event_msg", "payload": ["type": "item_completed",
                                                                       "item": ["type": "CommandExecution", "command": ["/bin/zsh", "-lc", "ls"]]]]
        func write(_ id: String, _ rows: [[String: Any]], minutesAgo: Double = 0) throws -> URL {
            let url = day.appendingPathComponent("rollout-2026-11-28T23-14-49-\(id).jsonl")
            let lines = try rows.map { row -> String in
                guard row["type"] as? String == "session_meta", let payload = row["payload"] as? [String: Any] else { return try line(row) }
                let fields = try ["id", "cwd", "source", "base_instructions"].map { "\"\($0)\":" + String(decoding: try JSONSerialization.data(
                    withJSONObject: payload[$0] ?? NSNull(), options: .fragmentsAllowed), as: UTF8.self) }
                return #"{"type":"session_meta","payload":{"# + fields.joined(separator: ",") + "}}"
            }
            try Data(lines.joined(separator: "\n").utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-minutesAgo * 60)], ofItemAtPath: url.path)
            return url
        }
        let key = ["sk-proj-", "ABCDEFGHIJKLMNOPQRSTUVWXYZ", "0123456789abcdefghij"].joined()
        let busyID = "01a22282-3993-7873-8386-4f35f7c15c43", namedID = "01a22282-3993-7873-8386-4f35f7c15c44"
        let oldID = "01a22282-3993-7873-8386-4f35f7c15c45", subID = "01a22282-3993-7873-8386-4f35f7c15c46"
        let ownID = "01a22282-3993-7873-8386-4f35f7c15c47", goneID = "01a22282-3993-7873-8386-4f35f7c15c48"
        let busy = try write(busyID, [meta(busyID, cwd: "/Users/x/Projects/Dash", source: "cli", padding: 40_000),
                                      started, turn("gpt-6.1-sol", cwd: "/Users/x/Projects/Dash"),
                                      user("빌드 깨진 거 고쳐줘 OPENAI_API_KEY=\(key)\n둘째 줄"), command, agent("빌드 로그부터 볼게요.")])
        let named = try write(namedID, [meta(namedID, cwd: "/Users/x/Projects/one", source: "exec"), started,
                                        turn("gpt-6-astra", cwd: "/Users/x/Projects/one"), user("리뷰해줘"), agent("깨끗해요."), complete], minutesAgo: 2)
        let old = try write(oldID, [meta(oldID, cwd: "/Users/x/Projects/two", source: "cli"), started, user("어제 일"), complete], minutesAgo: 60)
        let sub = try write(subID, [meta(subID, cwd: "/Users/x/Projects/Dash", source: ["subagent": ["thread_spawn": [:]]]), started])
        let own = try write(ownID, [meta(ownID, cwd: "/Users/x/Projects/Darvis", source: "vscode"), started])
        _ = try write(goneID, [meta(goneID, cwd: "/Users/x/Projects/gone", source: "cli"), started])

        let head = LiveCodexSessions.readHead(of: busy)
        try require(head?.cwd == "/Users/x/Projects/Dash" && head?.source == "cli" && head?.subagent == false, "busy head: \(String(describing: head))")
        try require(head?.firstPrompt?.hasPrefix("빌드 깨진 거 고쳐줘") == true, "the first prompt is found after a long first line")
        let short = LiveCodexSessions.readHead(of: busy, headBytes: 20_000)
        try require(short?.cwd == "/Users/x/Projects/Dash" && short?.source == "cli", "a first line longer than the read is read by pattern (\(String(describing: short)))")
        try require(LiveCodexSessions.readHead(of: sub)?.subagent == true, "a subagent rollout is marked")
        try require(LiveCodexSessions.threadID(of: busy) == busyID, "the thread id comes from the file name")
        try require(LiveCodexSessions.isRolloutPath(busy.path) && !LiveCodexSessions.isRolloutPath("/Users/x/.codex/history.jsonl")
                    && !LiveCodexSessions.isRolloutPath("/tmp/rollout-2026-11-28T23-14-49-\(busyID).jsonl"),
                    "only sessions/YYYY/MM/DD/rollout-…-<id>.jsonl counts")
        print("PASS LC-1 a rollout's head: folder, source, subagent, first prompt")

        let index = root.appendingPathComponent("session_index.jsonl")
        try Data([try line(["id": namedID, "thread_name": "PR 리뷰"]), try line(["id": oldID, "thread_name": "옛 이름"])]
            .joined(separator: "\n").utf8).write(to: index)
        let names = LiveCodexSessions.threadNames(index: index)
        try require(names[namedID] == "PR 리뷰", "Codex's thread names are read")
        let open: [LiveCodexSessions.OpenRollout] = [(201, busy), (202, named), (203, old), (201, sub), (204, own), (205, busy)]
        let live = LiveCodexSessions.read(open: open, threadNames: names, now: now)
        try require(live.map(\.sessionID) == [busyID, ownID, namedID] || live.map(\.sessionID) == [ownID, busyID, namedID],
                    "working first, then the one that just finished; the long-idle one, the subagent and doubles left out (\(live.map(\.name)))")
        let busySession = live.first { $0.sessionID == busyID }
        try require(busySession?.busy == true && busySession?.model == "gpt-6.1-sol" && busySession?.source == "cli", "a running turn, its model")
        try require(busySession?.name.hasPrefix("빌드 깨진 거 고쳐줘") == true && busySession?.name.contains(key) == false
                    && busySession?.name.contains("둘째") == false, "the title is the first prompt's first line with the key cut (\(busySession?.name ?? ""))")
        let namedSession = live.first { $0.sessionID == namedID }
        try require(namedSession?.name == "PR 리뷰" && namedSession?.busy == false && namedSession?.model == "gpt-6-astra", "a named finished session")
        let longID = "01a22282-3993-7873-8386-4f35f7c15c49", noise = String(repeating: "빌드 로그 한 줄 ", count: 400)
        let long = try write(longID, [meta(longID, cwd: "/Users/x/Projects/Dash", source: "exec"), turn("gpt-6.1-sol", cwd: "/Users/x/Projects/Dash"),
                                      started, user("긴 빌드 돌려줘")] + Array(repeating: agent(noise), count: 400))
        let longSession = LiveCodexSessions.read(open: [(206, long)], now: now).first
        try require(longSession?.busy == true && longSession?.model == "gpt-6.1-sol",
                    "a turn longer than the tail read still shows working with its model (\(String(describing: longSession)))")
        let password = ["Sample", "Pass42"].joined(), curlID = "01a22282-3993-7873-8386-4f35f7c15c4a"
        let curl = try write(curlID, [meta(curlID, cwd: "/Users/x/Projects/Dash", source: "cli"), started,
                                      user("Check curl -u alice:\(password) https://example.invalid")])
        let curlSession = LiveCodexSessions.read(open: [(207, curl)], now: now).first
        try require(curlSession?.name.hasPrefix("Check curl") == true && curlSession?.name.contains(password) == false,
                    "a curl -u password is cut from the title (\(curlSession?.name ?? ""))")
        let quotedTitle = LiveCodexSessions.titleText("curl -u \"alice: \(password) x\" https://example.invalid")
        try require(!quotedTitle.contains(password), "a quoted curl -u password with a space is cut (\(quotedTitle))")
        print("PASS LC-2 live sessions: title, model, state; nothing stale or doubled")

        var ownTask = TaskRecord(kind: .codex, title: "Darvis 작업", prompt: "x", target: "Codex", status: .completed)
        ownTask.threadID = ownID
        let inbox = [AgentInbox.Session(agent: .codex, sessionID: busyID, cwd: "/Users/x/Projects/Dash", state: .blocked, message: nil,
                                        lastSeen: now, stateSince: now)]
        let gone = AgentInbox.Session(agent: .codex, sessionID: goneID, cwd: "/Users/x/Projects/gone", state: .done, message: nil,
                                      lastSeen: now, stateSince: now)
        let rows = RunningSessions.rows(tasks: [ownTask], claude: [], codex: live, inbox: inbox + [gone], now: now)
        try require(rows.count == 2, "two outside Codex rows (\(rows.map(\.title)))")
        guard let busyRow = rows.first(where: { $0.id == "codex:\(busyID)" }) else { throw CheckError.failed("busy Codex row missing") }
        try require(busyRow.state == .approval && rows.first?.id == busyRow.id, "the inbox's blocked state lights the row, first")
        try require(busyRow.agent == .codex && busyRow.isOutside && !busyRow.canAdopt && busyRow.modelName == "gpt-6.1-sol"
                    && busyRow.place == "Dash · 터미널", "an outside Codex row: model, place, no 이어받기 (\(busyRow))")
        try require(RunningSessions.steer(for: busyRow, in: [ownTask]) == .none, "nothing is typed into an outside Codex session")
        try require(!rows.contains { $0.title == "Darvis 작업" || $0.id == "codex:\(ownID)" }, "Darvis's own thread is not an outside row")
        try require(!rows.contains { $0.id.hasSuffix(goneID) }, "a session whose process is gone has no row")
        try require(rows.first { $0.id == "codex:\(namedID)" }?.state == .finished, "a session whose turn ended shows as finished")
        print("PASS LC-3 rows: an outside Codex row per live session, no doubles, nothing gone")

        guard let excerpt = LiveCodexSessions.excerpt(of: busy) else { throw CheckError.failed("excerpt missing") }
        try require(excerpt.contains("사용자: 빌드 깨진 거 고쳐줘") && excerpt.hasSuffix("Codex: 빌드 로그부터 볼게요."), "said words in order (\(excerpt))")
        try require(!excerpt.contains(key) && !excerpt.contains("/bin/zsh") && !excerpt.contains("base_instructions"),
                    "no key, no commands, no instructions")
        guard let prompt = RunningSessions.askPrompt(question: "지금 어디까지 했어?", row: busyRow, excerpt: excerpt) else {
            throw CheckError.failed("ask prompt missing")
        }
        try require(prompt.contains("gpt-6.1-sol") && prompt.contains("Codex: 빌드 로그") && !prompt.contains(key), "the ask carries the session")
        print("PASS LC-4 대화하기 reads the rollout's last words with secrets cut")

        let handle = try FileHandle(forReadingFrom: named)
        defer { try? handle.close() }
        let held = LiveCodexSessions.openRollouts(of: getpid())
        try require(held.contains { $0.resolvingSymlinksInPath().path == named.path }, "a held rollout is found among the process's files (\(held))")
        try require(!LiveCodexSessions.openRollouts().contains { $0.pid == getpid() }, "a process not named codex is never a Codex session")
        print("PASS LC-5 the open rollouts of a live process")
        print("LIVE_CODEX_SESSIONS_CHECK_OK")
    }
}
