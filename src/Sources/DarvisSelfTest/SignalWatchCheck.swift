import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func signalWatchCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-signal-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        func failed(_ kind: TaskKind, _ error: String?, prompt: String = "p", ago: TimeInterval = 600) -> TaskRecord {
            TaskRecord(kind: kind, title: "t", prompt: prompt, target: "Mac", status: .failed, error: error,
                       createdAt: now.addingTimeInterval(-ago - 60), updatedAt: now.addingTimeInterval(-ago))
        }
        func watch(_ name: String, tasks: [TaskRecord], board: SignalFakeBoard, traces: URL? = nil, passphrase: String? = "right",
                   enabled: Bool = true) -> SignalWatch {
            SignalWatch(store: SignalWatchStore(directory: root.appendingPathComponent(name)), tasks: { tasks }, traces: { traces },
                        board: .client(board.client(passphrase)), enabled: { enabled }, now: { now })
        }

        let a = failed(.codex, "app-server exited with code 137 at /Users/alex/Projects/a/main.swift:12")
        let b = failed(.codex, "app-server exited with code 9 at /Users/alex/Projects/b/other.swift:340", ago: 1200)
        let board1 = SignalFakeBoard()
        let first = await watch("s1", tasks: [a, b], board: board1).pass()
        let posts = board1.posts
        try check(posts.count == 1, "two same-kind failures file exactly one card (\(first), \(board1.paths))")
        let body = posts.first?.body ?? ""
        let signal = body.components(separatedBy: "\n").filter { $0.hasPrefix("signal: ") }
        try check(signal.count == 1 && signal[0].range(of: #"^signal: darvis-task:[0-9a-f]{12}$"#, options: .regularExpression) != nil,
                  "one signal: darvis-task:<12 hex> line (\(signal))")
        try check(body.contains("작업 2개") && body.contains(a.id.uuidString) && body.contains(b.id.uuidString), "the body has count 2 and both task ids")
        try check(posts.first?.goal == "darvis" && posts.first?.title.contains("codex") == true, "a darvis card titled by the task kind")
        print("PASS SW-1 two failures differing in a number and a path file one card")

        let board2 = SignalFakeBoard()
        _ = await watch("s2", tasks: [a], board: board2).pass()
        try check(board2.posts.isEmpty, "one failed task files nothing")
        print("PASS SW-2 one failure files nothing")

        let line = signal.first ?? ""
        let board3 = SignalFakeBoard(cards: [["id": "darvis.t-old", "title": "old", "status": "done", "body": "x\n\(line)"]])
        let three = await watch("s3", tasks: [a, b], board: board3).pass()
        try check(board3.posts.isEmpty && three == .done(filed: [], skipped: [], known: [String(line.dropFirst(8))]),
                  "a board card with the line (status done) means filed, with empty local state (\(three))")
        let restart = SignalFakeBoard()
        _ = await watch("s1", tasks: [a, b], board: restart).pass()
        try check(restart.count == 0, "a fresh watcher on the same state folder sends nothing again (\(restart.paths))")
        print("PASS SW-3 board line and local state each stop a second card")

        let board4 = SignalFakeBoard()
        let ok = TaskRecord(kind: .codex, title: "t", prompt: "p", target: "Mac", status: .completed)
        let four = await watch("s4", tasks: [ok], board: board4).pass()
        try check(board4.count == 0 && four == .nothing, "no failure and traces off make zero board requests (\(four))")
        print("PASS SW-4 a healthy store makes zero board requests")

        let board5 = SignalFakeBoard()
        _ = await watch("s5", tasks: [failed(.codex, "boom 1", ago: 25 * 3600), failed(.codex, "boom 2", ago: 30 * 3600), failed(.codex, "boom 3")],
                        board: board5).pass()
        try check(board5.count == 0, "failures older than 24 h do not count")
        print("PASS SW-5 failures older than 24 h do not count")

        let traceFolder = root.appendingPathComponent("traces")
        try FileManager.default.createDirectory(at: traceFolder, withIntermediateDirectories: true)
        TraceRecorder.shared.configure(directory: traceFolder, enabled: true)
        for task in [UUID(), UUID()] {
            TraceRecorder.shared.record(TraceEvent(seq: 1, trace: task, kind: .cancel, source: "selftest"))
            TraceRecorder.shared.record(TraceEvent(seq: 2, trace: task, kind: .toolCall, source: "selftest", name: "Bash"))
        }
        TraceRecorder.shared.flush()
        TraceRecorder.shared.configure(directory: nil, enabled: nil)
        let board6 = SignalFakeBoard()
        _ = await watch("s6", tasks: [], board: board6, traces: traceFolder).pass()
        try check(board6.posts.count == 1 && board6.posts[0].body.contains("signal: darvis-trace:tool-after-stop"),
                  "two traces breaking one rule file one darvis-trace card (\(board6.posts.map(\.body)))")
        let board6off = SignalFakeBoard()
        _ = await watch("s6off", tasks: [], board: board6off, traces: nil).pass()
        try check(board6off.count == 0, "traces off: no trace card")
        print("PASS SW-6 a trace rule broken by two tasks files one card; traces off files none")

        let secretPrompt = "내 비밀 계획을 정리해줘"
        let s1 = failed(.claude, "auth failed with sk-ant-api03-abcdefghijklmnop0123 for /Users/alex/secret/plan.md", prompt: secretPrompt)
        let s2 = failed(.claude, "auth failed with ghp_ABCDEFGHIJKLMNOPqrstuvwx1234 for /Users/alex/other/x.md", prompt: secretPrompt)
        let board7 = SignalFakeBoard()
        let seven = await watch("s7", tasks: [s1, s2], board: board7).pass()
        let sent = board7.posts.map { $0.title + "\n" + $0.body }.joined(separator: "\n")
        for leak in [secretPrompt, "sk-ant", "ghp_", "/Users/alex", "plan.md"] {
            try check(!sent.contains(leak), "no sent card holds \(leak)")
        }
        try check(board7.posts.count == 1 || { if case .done(_, let skipped, _) = seven { return skipped.count == 1 }; return false }(),
                  "the group is sent cleaned or skipped (\(seven))")
        print("PASS SW-7 no prompt, key or path leaves the Mac")

        let down = SignalFakeBoard(failReads: true)
        let eight = await watch("s8", tasks: [a, b], board: down).pass()
        try check(down.posts.isEmpty && eight == .stopped(filed: []), "a failed board read files nothing (\(eight))")
        let noLogin = SignalFakeBoard()
        let eightB = await watch("s8", tasks: [a, b], board: noLogin, passphrase: nil).pass()
        try check(noLogin.posts.isEmpty && noLogin.paths.allSatisfy({ $0 != "/api/session" }) && eightB == .stopped(filed: []),
                  "no saved passphrase: no login, no card (\(eightB), \(noLogin.paths))")
        let back = SignalFakeBoard()
        _ = await watch("s8", tasks: [a, b], board: back).pass()
        try check(back.posts.count == 1, "the next pass with a working board files the card")
        print("PASS SW-8 board or login errors file nothing; the next good pass files it")

        let board9 = SignalFakeBoard()
        let nine = await watch("s9", tasks: [a, b], board: board9, traces: traceFolder, enabled: false).pass()
        try check(board9.count == 0 && nine == .off, "the switch off makes zero board requests (\(nine))")
        print("PASS SW-9 the Settings switch off makes zero board requests")

        let boardR1 = SignalFakeBoard()
        let r1a = failed(.codex, "Codex 끊김 · 결과 확인 실패 (마지막 로그: failed to load /Users/alex/Work/(Alpha)/config.toml)")
        let r1b = failed(.codex, "Codex 끊김 · 결과 확인 실패 (마지막 로그: failed to load /Users/alex/Work/(Beta)/config.toml)")
        _ = await watch("r1", tasks: [r1a, r1b], board: boardR1).pass()
        try check(boardR1.posts.count == 1 && !boardR1.posts[0].body.contains("Alpha"), "failures differing only in a bracketed folder file one card (\(boardR1.posts.map(\.body)))")
        print("PASS SW-R1 a path with brackets normalizes away")

        let oldFolder = root.appendingPathComponent("old-traces")
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        TraceRecorder.shared.configure(directory: oldFolder, enabled: true)
        for task in [UUID(), UUID()] {
            TraceRecorder.shared.record(TraceEvent(time: now.addingTimeInterval(-25 * 3600), trace: task, kind: .cancel, source: "selftest"))
            TraceRecorder.shared.record(TraceEvent(time: now.addingTimeInterval(-25 * 3600 + 1), trace: task, kind: .toolCall, source: "selftest", name: "Bash"))
            TraceRecorder.shared.record(TraceEvent(time: now, trace: task, kind: .status, source: "selftest", status: "unknown"))
        }
        TraceRecorder.shared.flush()
        TraceRecorder.shared.configure(directory: nil, enabled: nil)
        let boardR2 = SignalFakeBoard()
        _ = await watch("r2", tasks: [], board: boardR2, traces: oldFolder).pass()
        try check(boardR2.posts.isEmpty, "a violation older than 24 h in a freshly written trace files nothing (\(boardR2.posts.map(\.body)))")
        print("PASS SW-R2 a violation counts by its own time")

        let boardR3 = SignalFakeBoard()
        let keys = DasksPassphraseStore.memory("right")
        let r3 = SignalWatch(store: SignalWatchStore(directory: root.appendingPathComponent("r3")), tasks: { [a, b] }, traces: { nil },
                             board: .client(boardR3.client(store: keys)), enabled: { true }, now: { now })
        _ = await r3.pass()
        try check(boardR3.posts.count == 1, "the first card is filed while logged in")
        _ = keys.delete()
        let c = failed(.claude, "rate limit 1"), d = failed(.claude, "rate limit 2")
        let r3b = SignalWatch(store: SignalWatchStore(directory: root.appendingPathComponent("r3")), tasks: { [a, b, c, d] }, traces: { nil },
                              board: .client(boardR3.client(store: keys)), enabled: { true }, now: { now })
        let after = await r3b.pass()
        try check(boardR3.posts.count == 1 && after == .stopped(filed: []), "after logging out no card is filed (\(after))")
        print("PASS SW-R3 no saved passphrase, no card")

        try check(SignalGroups.normalize("code 137 at /a/b.swift:1") == SignalGroups.normalize("code 9 at /c/d.swift:20"), "numbers and paths normalize together")
        try check(SignalGroups.normalize(nil) == "(오류 문구 없음)", "no error text has its own line")
        try check(SignalGroups.digest("codex\nx") == SignalGroups.digest("codex\nx") && SignalGroups.digest("codex\nx") != SignalGroups.digest("claude\nx"), "stable digest")
        print("SIGNAL_WATCH_CHECK_OK")
    }

    private static func check(_ ok: Bool, _ label: String) throws {
        if !ok { throw CheckError.failed("signal watch: \(label)") }
    }
}

private final class SignalFakeBoard: @unchecked Sendable {
    struct Post { let goal: String; let title: String; let body: String }
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private var live: String?
    private var cards: [[String: String]]
    private let failReads: Bool

    init(cards: [[String: String]] = [], failReads: Bool = false) { self.cards = cards; self.failReads = failReads }

    func handle(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        lock.withLock {
            log.append(r)
            func answer(_ code: Int, _ body: Data, _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
                (body, HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
            }
            switch (r.httpMethod ?? "GET", r.url?.path) {
            case ("GET", "/api/tasks"):
                if failReads { return answer(503, Data(#"{"error":"down"}"#.utf8)) }
                return answer(200, (try? JSONSerialization.data(withJSONObject: cards)) ?? Data("[]".utf8))
            case ("POST", "/api/session"):
                let body = (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any]) ?? [:]
                guard body["passphrase"] as? String == "right" else { return answer(401, Data(#"{"error":"wrong passphrase"}"#.utf8)) }
                live = "sid-1"
                return answer(200, Data(#"{"ok":true,"csrf":"csrf-sid-1"}"#.utf8), ["Set-Cookie": "dasks_session=sid-1; Path=/; HttpOnly"])
            case ("POST", "/api/tasks"):
                guard let live, r.value(forHTTPHeaderField: "Cookie") == "dasks_session=\(live)" else { return answer(401, Data(#"{"error":"login required"}"#.utf8)) }
                let body = (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let id = "darvis.t-signal-\(cards.count + 1)"
                cards.append(["id": id, "title": body["title"] as? String ?? "", "status": "todo", "body": body["body"] as? String ?? ""])
                return answer(201, Data(#"{"id":"\#(id)","status":"todo"}"#.utf8))
            default: return answer(404, Data(#"{"error":"not found"}"#.utf8))
            }
        }
    }

    var count: Int { lock.withLock { log.count } }
    var paths: [String] { lock.withLock { log.compactMap { $0.url?.path } } }
    var posts: [Post] {
        lock.withLock {
            log.filter { $0.httpMethod == "POST" && $0.url?.path == "/api/tasks" }.compactMap { r in
                guard let o = try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any] else { return nil }
                return Post(goal: o["goal"] as? String ?? "", title: o["title"] as? String ?? "", body: o["body"] as? String ?? "")
            }
        }
    }
    func client(_ passphrase: String?) -> @Sendable () -> DasksBoardClient { client(store: DasksPassphraseStore.memory(passphrase)) }
    func client(store: DasksPassphraseStore) -> @Sendable () -> DasksBoardClient {
        return { DasksBoardClient(board: URL(string: "http://board.test:4747")!, passphrases: store, transport: { r in self.handle(r) }) }
    }
}
