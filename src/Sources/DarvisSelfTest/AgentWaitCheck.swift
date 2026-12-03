import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func agentWaitsCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-agent-waits-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await waitFireCases(root: root)
        try await waitRestartCases(root: root)
        try await waitReviewCases(root: root)
        try await waitOnceCases(root: root)
        try await waitStoreCases(root: root)
        try await waitThreadCases(root: root)
        try await waitAnsweredCases(root: root)
        print("AGENT WAITS OK")
    }

    static let waitPR = "https://github.com/example-org/darvis/pull/12"

    static func waitFixture(_ name: String) throws -> PRState {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/agent-waits/\(name).json")
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let state = PRState.parse(view: text, inline: "[]") else { throw CheckError.failed("fixture \(name) does not parse") }
        return state
    }

    final class FakeWaitHost: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [TaskRecord] = []
        private var reads: [String: PRState] = [:]
        private var sent: [(task: UUID, text: String, requestID: UUID)] = []
        private var lines: [String] = []
        private var returns: [AgentPRReturnRecord] = []
        private var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var duringRead: (() -> Void)?
        var failFollowUp: Error?

        func add(_ record: TaskRecord) { lock.withLock { records.append(record) } }
        func set(_ id: UUID, _ status: TaskStatus) {
            lock.withLock { if let index = records.firstIndex(where: { $0.id == id }) { records[index].status = status } }
        }
        func pr(_ state: PRState?) { lock.withLock { reads["example-org/darvis#12"] = state } }
        var followUps: [(task: UUID, text: String, requestID: UUID)] { lock.withLock { sent } }
        var notes: [String] { lock.withLock { lines } }
        var delivered: [AgentPRReturnRecord] {
            get { lock.withLock { returns } }
            set { lock.withLock { returns = newValue } }
        }
        var tasks: [TaskRecord] { lock.withLock { records } }

        @discardableResult
        func codex(_ title: String, thread: String, status: TaskStatus = .completed, kind: TaskKind = .codex, parent: UUID? = nil) -> TaskRecord {
            lock.withLock {
                clock = clock.addingTimeInterval(1)
                var record = TaskRecord(kind: kind, title: title, prompt: "\(title) 해 줘", target: "Mac", projectPath: "/tmp/darvis",
                                        status: status, createdAt: clock, updatedAt: clock, threadID: thread)
                record.parentTaskID = parent
                records.append(record)
                return record
            }
        }

        var host: AgentWaitHost {
            AgentWaitHost(tasks: { [self] in tasks }, followUp: { [self] id, text, requestID in
                let parent = try lock.withLock { () throws -> TaskRecord in
                    if let error = failFollowUp { failFollowUp = nil; throw error }
                    guard let parent = records.first(where: { $0.id == id }) else { throw DarvisError.missingTask }
                    guard parent.canFollowUp, CodexTaskThreads.isLatest(id, in: records, kind: parent.kind) else {
                        throw DarvisError.followUpRefused("더 최근 작업 있음 또는 아직 진행 중 · 최신 작업 고르기")
                    }
                    sent.append((id, text, requestID))
                    return parent
                }
                return codex("이어서", thread: parent.threadID ?? "", status: .running, parent: id).id
            }, readPR: { [self] repo, number in
                let hook = lock.withLock { () -> (() -> Void)? in let hook = duringRead; duringRead = nil; return hook }
                hook?()
                return lock.withLock { reads["\(repo)#\(number)"] }
            },
               notify: { [self] line in lock.withLock { lines.append(line) } }, delivered: { [self] in delivered })
        }
    }

    struct WaitRig {
        let store: AgentWaitStore
        let watch: AgentWaitWatch
        let host: FakeWaitHost
        let clock: RoutineClock
        let directory: URL
    }

    static func waitRig(_ root: URL, _ name: String, host: FakeWaitHost = FakeWaitHost(), clock: RoutineClock? = nil,
                        writer: AgentWaitStore.Writer? = nil) async -> WaitRig {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let clock = clock ?? RoutineClock(at("2026-11-11T09:00:00+09:00"), zone: seoul)
        let store = AgentWaitStore(directory: directory, writer: writer)
        let watch = AgentWaitWatch(store: store, host: host.host, now: { clock.now })
        await watch.launch()
        return WaitRig(store: store, watch: watch, host: host, clock: clock, directory: directory)
    }

    static func ciWait(_ rig: WaitRig, thread: TaskRecord, request: String = "CI 결과 보고 고쳐") async -> String {
        await rig.watch.awaitEvent(AgentWaitRequest(thread: thread.id.uuidString, event: "ci_finished", target: waitPR, request: request, hours: 0))
    }

    static func waits(_ rig: WaitRig) async -> [AgentWait] { await rig.store.state().waits }

    static func waitFireCases(root: URL) async throws {
        do {
            let rig = await waitRig(root, "w1")
            let task = rig.host.codex("CI 고치기", thread: "th-w1")
            rig.host.pr(try waitFixture("pending"))
            let line = await ciWait(rig, thread: task)
            let stored1 = await waits(rig)
            try require(line.contains("#") && stored1.count == 1, "W1 await_event stores one open wait: \(line)")
            await rig.watch.tick(readPRs: true)
            let stored2 = await waits(rig)
            try require(rig.host.followUps.isEmpty && stored2.first?.state == .open, "W1 pending CI does not wake")
            rig.host.pr(try waitFixture("complete"))
            await rig.watch.tick(readPRs: true)
            let sent = rig.host.followUps
            let wait = try need((await waits(rig)).first)
            try require(sent.count == 1 && sent[0].task == task.id, "W1 all-complete CI wakes the thread's latest task once")
            let lines = sent[0].text.components(separatedBy: "\n")
            try require(lines[0].hasPrefix("[Darvis 기다림 #\(wait.id)]") && lines[0].contains("example-org/darvis PR #12")
                        && lines[0].contains("aaaaaaa") && lines[0].contains("통과 3") && lines[0].contains("실패 1")
                        && lines.dropFirst().joined(separator: "\n") == "CI 결과 보고 고쳐", "W1 note: facts line, then the request: \(sent[0].text)")
            try require(wait.state == .fired && wait.followUpTaskID != nil
                        && wait.followUpTaskID == rig.host.tasks.last?.id, "W1 wait is fired with the child id")
        }
        do {
            let rig = await waitRig(root, "w1-twin")
            let task = rig.host.codex("CI 고치기", thread: "th-w1t")
            rig.host.pr(try waitFixture("pending"))
            _ = await ciWait(rig, thread: task)
            let id = try need((await waits(rig)).first?.id)
            let closed = await rig.watch.closeWait(id)
            let stored3 = await waits(rig)
            try require(stored3.first?.state == .closed, "W2 close_wait closes the wait: \(closed)")
            rig.host.pr(try waitFixture("complete"))
            await rig.watch.tick(readPRs: true)
            let stored4 = await waits(rig)
            try require(rig.host.followUps.isEmpty && stored4.first?.state == .closed, "W1 twin / W2 a closed wait never wakes")
        }
        do {
            let rig = await waitRig(root, "w2-expired")
            let task = rig.host.codex("CI 고치기", thread: "th-w2")
            rig.host.pr(try waitFixture("pending"))
            _ = await rig.watch.awaitEvent(AgentWaitRequest(thread: task.id.uuidString, event: "ci_finished", target: waitPR, request: "고쳐", hours: 1))
            rig.clock.advance(2 * 3600)
            rig.host.pr(try waitFixture("complete"))
            await rig.watch.tick(readPRs: true)
            await rig.watch.tick(readPRs: true)
            let stored5 = await waits(rig)
            try require(rig.host.followUps.isEmpty && stored5.first?.state == .expired, "W2 an expired wait never wakes and is stored expired")
            try require(rig.host.notes.count == 1 && rig.host.notes[0].hasPrefix("기다림 끝남:"), "W2 expiry gives one notch line: \(rig.host.notes)")
        }
    }

    static func waitRestartCases(root: URL) async throws {
        let host = FakeWaitHost()
        let clock = RoutineClock(at("2026-11-11T09:00:00+09:00"), zone: seoul)
        let task = host.codex("CI 고치기", thread: "th-w3")
        host.pr(try waitFixture("pending"))
        var before: [AgentWait] = []
        do {
            let rig = await waitRig(root, "w3", host: host, clock: clock)
            _ = await ciWait(rig, thread: task)
            _ = await rig.watch.awaitEvent(AgentWaitRequest(thread: task.id.uuidString, event: "review_posted", target: waitPR, request: "리뷰 반영해", hours: 0))
            await rig.watch.tick(readPRs: true)
            before = await waits(rig)
        }
        let rig = await waitRig(root, "w3", host: host, clock: clock)
        let after = await waits(rig)
        try require(after.count == 2 && after == before && after.allSatisfy { $0.state == .open }, "W3 the open waits come back after a reopen")
        host.pr(try waitFixture("complete"))
        await rig.watch.tick(readPRs: true)
        await rig.watch.tick(readPRs: true)
        try require(host.followUps.count == 1 && host.followUps[0].text.contains("CI"), "W3 the event after the reopen fires once")
    }

    static func waitReviewCases(root: URL) async throws {
        let rig = await waitRig(root, "w4")
        let task = rig.host.codex("리뷰 반영", thread: "th-w4")
        rig.host.pr(try waitFixture("pending"))
        _ = await rig.watch.awaitEvent(AgentWaitRequest(thread: task.id.uuidString, event: "review_posted", target: waitPR, request: "리뷰 반영해", hours: 0))
        await rig.watch.tick(readPRs: true)
        await rig.watch.tick(readPRs: true)
        try require(rig.host.followUps.isEmpty, "W4 a comment present at creation does not wake")
        rig.host.pr(try waitFixture("review-self"))
        await rig.watch.tick(readPRs: true)
        try require(rig.host.followUps.isEmpty, "W4 a new comment by the PR author does not wake")
        rig.host.pr(try waitFixture("review-new"))
        await rig.watch.tick(readPRs: true)
        let sent = rig.host.followUps
        try require(sent.count == 1 && sent[0].text.contains("bob") && !sent[0].text.contains("확인 부탁"),
                    "W4 a review by someone else (no text) after creation wakes once, facts only: \(sent.map(\.text))")
    }

    static func waitOnceCases(root: URL) async throws {
        do {
            let rig = await waitRig(root, "w5")
            let task = rig.host.codex("CI 고치기", thread: "th-w5")
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            await rig.watch.tick(readPRs: true)
            if let child = rig.host.tasks.last, child.id != task.id { rig.host.set(child.id, .completed) }
            await rig.watch.tick(readPRs: true)
            try require(rig.host.followUps.count == 1, "W5 two ticks and a re-poll after firing send one follow-up")
        }
        do {
            let rig = await waitRig(root, "w7")
            let task = rig.host.codex("CI 고치기", thread: "th-w7", status: .running)
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            await rig.watch.tick(readPRs: false)
            let stored6 = await waits(rig)
            try require(rig.host.followUps.isEmpty && stored6.first?.state == .open, "W7 no wake while the thread's latest task runs")
            rig.host.set(task.id, .completed)
            await rig.watch.tick(readPRs: false)
            try require(rig.host.followUps.count == 1, "W7 one wake once the task ends")
        }
        do {
            let rig = await waitRig(root, "w9")
            let own = rig.host.codex("화면 고치기", thread: "th-w9a")
            let other = rig.host.codex("API 정리", thread: "th-w9b", status: .running)
            let line = await rig.watch.awaitEvent(AgentWaitRequest(thread: own.id.uuidString, event: "task_finished", target: other.id.uuidString,
                                                                   request: "API 바뀐 것 반영해", hours: 0))
            await rig.watch.tick(readPRs: false)
            try require(rig.host.followUps.isEmpty, "W9 no wake while the other thread runs: \(line)")
            rig.host.set(other.id, .completed)
            await rig.watch.tick(readPRs: false)
            let sent = rig.host.followUps
            try require(sent.count == 1 && sent[0].task == own.id && sent[0].text.contains("API 정리") && sent[0].text.contains("완료"),
                        "W9 the other thread ending wakes this one, with its title and status: \(sent.map(\.text))")
        }
    }

    static func waitStoreCases(root: URL) async throws {
        do {
            let switcher = WaitWriteSwitch()
            let rig = await waitRig(root, "w6", writer: switcher.writer)
            let task = rig.host.codex("CI 고치기", thread: "th-w6")
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            switcher.fail = true
            await rig.watch.tick(readPRs: true)
            let stored7 = await waits(rig)
            try require(rig.host.followUps.isEmpty && stored7.first?.state == .open, "W6 a failed fired write sends nothing and the wait stays open")
        }
        do {
            let host = FakeWaitHost()
            let task = host.codex("CI 고치기", thread: "th-w6b")
            host.pr(try waitFixture("pending"))
            do {
                let rig = await waitRig(root, "w6b", host: host)
                _ = await ciWait(rig, thread: task)
                try await rig.store.apply { state in
                    state.waits[0].state = .fired
                    state.waits[0].endedAt = Date()
                }
            }
            let rig = await waitRig(root, "w6b", host: host)
            host.pr(try waitFixture("complete"))
            await rig.watch.tick(readPRs: true)
            let wait = try need((await waits(rig)).first)
            try require(host.followUps.isEmpty && wait.state == .fired && wait.failure == AgentWaits.shutdownFailure,
                        "W6 a fired wait with no child after a reopen is not re-sent and carries \(AgentWaits.shutdownFailure)")
            try require(host.notes.count == 1, "W6 the crash case gives one notch line: \(host.notes)")
        }
        do {
            let directory = root.appendingPathComponent("w8", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("waits.json")
            let junk = Data("{ not json".utf8)
            try junk.write(to: file)
            let rig = await waitRig(root, "w8")
            let task = rig.host.codex("CI 고치기", thread: "th-w8")
            let line = await ciWait(rig, thread: task)
            let stored8 = await waits(rig)
            try require(stored8.isEmpty && (try Data(contentsOf: file)) == junk && line == AgentWaitStoreError.damaged.errorDescription,
                        "W8 a damaged waits.json opens empty, stays unchanged and refuses await_event: \(line)")
        }
        do {
            let rig = await waitRig(root, "w8-cap")
            let task = rig.host.codex("CI 고치기", thread: "th-w8c")
            for number in 1...AgentWaits.maxOpen {
                _ = await rig.watch.awaitEvent(AgentWaitRequest(thread: task.id.uuidString, event: "ci_finished",
                                                                target: "example-org/darvis#\(number)", request: "고쳐", hours: 0))
            }
            let line = await rig.watch.awaitEvent(AgentWaitRequest(thread: task.id.uuidString, event: "ci_finished",
                                                                   target: "example-org/darvis#99", request: "고쳐", hours: 0))
            let open = (await waits(rig)).filter { $0.state == .open }.count
            try require(open == AgentWaits.maxOpen && line == AgentWaits.fullLine, "W8 the 21st open wait is refused: \(line)")
        }
    }

    final class WaitFiredWriteHook: @unchecked Sendable {
        private let lock = NSLock()
        private var hook: (() -> Void)?
        var onFired: (() -> Void)? { get { lock.withLock { hook } } set { lock.withLock { hook = newValue } } }
        lazy var writer: AgentWaitStore.Writer = { [unowned self] data, url in
            try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
            guard String(decoding: data, as: UTF8.self).contains("\"fired\"") else { return }
            let run = self.lock.withLock { () -> (() -> Void)? in let run = self.hook; self.hook = nil; return run }
            run?()
        }
    }

    final class WaitWriteSwitch: @unchecked Sendable {
        private let lock = NSLock()
        private var failing = false
        var fail: Bool { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
        lazy var writer: AgentWaitStore.Writer = { [unowned self] data, url in
            if self.fail { throw CocoaError(.fileWriteOutOfSpace) }
            try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
        }
    }

    static let waitHead = "aaaaaaa1b2c3d4e5f60718293a4b5c6d7e8f9012"

    static func waitReturn(_ worker: String, _ events: [AgentPREvent], at: Date, state: AgentPRReturnRecord.State = .sent) -> AgentPRReturnRecord {
        AgentPRReturnRecord(id: AgentPRReturnRecord.newID(), agentPane: worker, agentName: "일꾼", repo: "example-org/darvis", branch: "fix", // copy:fixture
                            number: 12, url: waitPR, events: events, text: "PR 알림", createdAt: at, state: state) // copy:fixture
    }

    static func waitFailed(_ name: String, head: String = waitHead) -> AgentPREvent {
        .checkFailed(name: name, conclusion: "FAILURE", runID: "9", key: "12|\(head)|\(name)")
    }

    static func waitComment(_ id: String) -> AgentPREvent { .comment(author: "carol", body: "고쳐 주세요", key: id) } // copy:fixture

    static func reviewTwo() throws -> PRState {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/agent-waits/pending.json")
        guard var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw CheckError.failed("pending") }
        var comments = object["comments"] as? [[String: Any]] ?? []
        for id in ["c1", "c2"] { comments.append(["id": id, "author": ["login": "carol"], "body": "고쳐 주세요"]) } // copy:fixture
        object["comments"] = comments
        let text = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        guard let state = PRState.parse(view: text, inline: "[]") else { throw CheckError.failed("review two does not parse") }
        return state
    }

    static func waitAnsweredCases(root: URL) async throws {
        do {
            let switcher = WaitWriteSwitch()
            let rig = await waitRig(root, "b3-ci", writer: switcher.writer)
            let task = rig.host.codex("CI 고치기", thread: "th-b3", status: .running)
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            rig.clock.advance(60)
            rig.host.delivered = [waitReturn("thread:th-b3", [waitFailed("test")], at: rig.clock.now)]
            await rig.watch.tick(readPRs: true)
            let seen = try need((await waits(rig)).first)
            try require(seen.state == .open && seen.seen?.head == waitHead, "B3-3 the wait saw H red while W runs and stays open")
            rig.host.set(task.id, .completed)
            switcher.fail = true
            await rig.watch.tick(readPRs: false)
            let failed = try need((await waits(rig)).first)
            try require(failed.state == .open && rig.host.followUps.isEmpty && rig.host.notes.isEmpty,
                        "B3-3 a failed close write sends nothing, shows nothing and leaves the wait open")
            switcher.fail = false
            await rig.watch.tick(readPRs: false)
            await rig.watch.tick(readPRs: true)
            let wait = try need((await waits(rig)).first)
            try require(wait.state == .closed && wait.endedAt != nil && rig.host.followUps.isEmpty,
                        "B3-3 after W's turn ends the wait is closed with 0 follow-ups (\(rig.host.followUps.count))")
            try require(rig.host.notes.count == 1 && rig.host.notes[0].contains("구독"), "B3-3 one notch line says 구독 answered it: \(rig.host.notes)")
        }
        let late = Date.distantFuture
        for (name, record) in [("before", waitReturn("thread:th-b3x", [waitFailed("test")], at: .distantPast)),
                               ("other", waitReturn("thread:someone", [waitFailed("test")], at: late)),
                               ("oldhead", waitReturn("thread:th-b3x", [waitFailed("test", head: "0000000")], at: late)),
                               ("refused", waitReturn("thread:th-b3x", [waitFailed("test")], at: late, state: .refused("보내기 실패")))] { // copy:fixture
            let rig = await waitRig(root, "b3-\(name)")
            let task = rig.host.codex("CI 고치기", thread: "th-b3x")
            rig.host.pr(try waitFixture("complete"))
            rig.host.delivered = [record]
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            let wait = try need((await waits(rig)).first)
            try require(wait.state == .fired && rig.host.followUps.count == 1, "B3-3 a \(name) return does not answer the wait: it fires once")
        }
        do {
            let rig = await waitRig(root, "b3-queued")
            let task = rig.host.codex("CI 고치기", thread: "th-b3q")
            rig.host.pr(try waitFixture("complete"))
            var record = waitReturn("thread:th-b3q", [waitFailed("test")], at: .distantPast)
            record.sentAt = late
            rig.host.delivered = [record]
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            let wait = try need((await waits(rig)).first)
            try require(wait.state == .closed && rig.host.followUps.isEmpty, "B3-3 a return held before the wait and sent after it answers the wait")
        }
        for both in [true, false] {
            let rig = await waitRig(root, "b3-review-\(both)")
            let task = rig.host.codex("리뷰 반영", thread: "th-b3r", status: .running)
            rig.host.pr(try waitFixture("pending"))
            _ = await rig.watch.awaitEvent(AgentWaitRequest(thread: task.id.uuidString, event: "review_posted", target: waitPR, request: "리뷰 반영해", hours: 0))
            await rig.watch.tick(readPRs: true)
            rig.clock.advance(60)
            rig.host.pr(try reviewTwo())
            rig.host.delivered = [waitReturn("thread:th-b3r", [waitComment("c1")] + (both ? [waitComment("c2")] : []), at: rig.clock.now)]
            await rig.watch.tick(readPRs: true)
            rig.host.set(task.id, .completed)
            await rig.watch.tick(readPRs: false)
            let wait = try need((await waits(rig)).first)
            let expected = both ? 0 : 1
            try require(rig.host.followUps.count == expected && wait.state == (both ? .closed : .fired),
                        "B3-4 review wait with \(both ? "c1 and c2" : "only c1") sent: \(expected) follow-ups (\(rig.host.followUps.count))")
        }
        for (name, fixture, records) in [("green", "newhead-complete", [waitReturn("thread:th-b3g", [waitFailed("test")], at: late)]),
                                         ("none", "complete", [AgentPRReturnRecord]())] {
            let rig = await waitRig(root, "b3-\(name)")
            let task = rig.host.codex("CI 고치기", thread: "th-b3g")
            rig.host.pr(try waitFixture(fixture))
            rig.host.delivered = records
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            try require(rig.host.followUps.count == 1, "B3-5 \(name) CI fires once as today (\(rig.host.followUps.count))")
        }
    }

    static func waitThreadCases(root: URL) async throws {
        do {
            let rig = await waitRig(root, "w10-claude")
            let claude = rig.host.codex("Claude 작업", thread: "th-claude", kind: .claude)
            let line = await rig.watch.awaitEvent(AgentWaitRequest(thread: claude.id.uuidString, event: "ci_finished", target: waitPR, request: "고쳐", hours: 0))
            let stored9 = await waits(rig)
            try require(stored9.isEmpty && line.contains("Codex"), "W10 await_event on a Claude Code thread is refused and stores nothing: \(line)")
        }
        do {
            let rig = await waitRig(root, "w10-dup")
            let task = rig.host.codex("CI 고치기", thread: "th-dup")
            _ = await ciWait(rig, thread: task)
            let again = await ciWait(rig, thread: task)
            let all = await waits(rig)
            try require(all.count == 1 && again.contains(all[0].id) && again.contains("이미"), "W10 a second identical await_event returns the existing wait: \(again)")
        }
        do {
            let rig = await waitRig(root, "w10-head")
            let task = rig.host.codex("CI 고치기", thread: "th-head", status: .running)
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            rig.host.pr(try waitFixture("newhead-pending"))
            await rig.watch.tick(readPRs: true)
            rig.host.set(task.id, .completed)
            await rig.watch.tick(readPRs: true)
            let stored10 = await waits(rig)
            try require(rig.host.followUps.isEmpty && stored10.first?.state == .open, "W10 a new head keeps the wait open for that head")
            rig.host.pr(try waitFixture("newhead-complete"))
            await rig.watch.tick(readPRs: true)
            let sent = rig.host.followUps
            try require(sent.count == 1 && sent[0].text.contains("bbbbbbb") && sent[0].text.contains("통과 3") && sent[0].text.contains("기타 1"),
                        "W10 the new head's finished CI wakes once with its own SHA and counts: \(sent.map(\.text))")
        }
        do {
            let rig = await waitRig(root, "w10-steer-b")
            let task = rig.host.codex("CI 고치기", thread: "th-steer-b", status: .running)
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            let host = rig.host
            host.set(task.id, .completed)
            var child: TaskRecord?
            host.duringRead = { child = host.codex("새 지시", thread: "th-steer-b", status: .running, parent: task.id) }
            await rig.watch.tick(readPRs: false)
            let stored1 = await waits(rig)
            try require(host.followUps.isEmpty && stored1.first?.state == .open, "W10 a follow-up started during the send-time read keeps the wait open (review R2)")
            if let child { host.set(child.id, .completed) }
            await rig.watch.tick(readPRs: false)
            try require(host.followUps.count == 1 && host.followUps[0].task == child?.id, "W10 then it wakes on that newer task once (review R2)")
        }
        do {
            let hook = WaitFiredWriteHook()
            let rig = await waitRig(root, "w10-steer-fired", writer: hook.writer)
            let task = rig.host.codex("CI 고치기", thread: "th-steer-f", status: .running)
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            let host = rig.host
            host.set(task.id, .completed)
            var child: TaskRecord?
            hook.onFired = { child = host.codex("새 지시", thread: "th-steer-f", status: .running, parent: task.id) }
            await rig.watch.tick(readPRs: false)
            let wait = try need((await waits(rig)).first)
            try require(child != nil && host.followUps.isEmpty && host.notes.isEmpty && wait.state == .open && wait.endedAt == nil
                        && wait.seen != nil && wait.failure == nil && wait.followUpTaskID == nil,
                        "W10 a follow-up started during the fired write puts the wait back to open, no notch line: \(wait.state) \(host.notes)")
            if let child { host.set(child.id, .completed) }
            await rig.watch.tick(readPRs: false)
            await rig.watch.tick(readPRs: false)
            let after = try need((await waits(rig)).first)
            try require(host.followUps.count == 1 && host.followUps[0].task == child?.id && after.state == .fired && after.followUpTaskID != nil,
                        "W10 then it wakes once, on that newer task: \(host.followUps.map(\.task))")
        }
        do {
            let rig = await waitRig(root, "w10-transport")
            let task = rig.host.codex("CI 고치기", thread: "th-transport", status: .running)
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            rig.host.set(task.id, .completed)
            rig.host.failFollowUp = DarvisError.transport("연결 끊김")
            await rig.watch.tick(readPRs: false)
            await rig.watch.tick(readPRs: false)
            let wait = try need((await waits(rig)).first)
            try require(rig.host.followUps.isEmpty && wait.state == .fired && wait.failure == "연결 끊김" && rig.host.notes.count == 1,
                        "W10 another follow-up failure keeps the wait fired with the failure and one notch line: \(wait.state) \(rig.host.notes)")
        }
        do {
            let rig = await waitRig(root, "w10-push")
            let task = rig.host.codex("CI 고치기", thread: "th-push", status: .running)
            rig.host.pr(try waitFixture("complete"))
            _ = await ciWait(rig, thread: task)
            await rig.watch.tick(readPRs: true)
            rig.host.pr(try waitFixture("newhead-pending"))
            rig.host.set(task.id, .completed)
            await rig.watch.tick(readPRs: false)
            let stored = await waits(rig)
            try require(rig.host.followUps.isEmpty && stored.first?.state == .open, "W10 a push seen only at send time keeps the wait open (review R1)")
            rig.host.pr(try waitFixture("newhead-complete"))
            await rig.watch.tick(readPRs: true)
            await rig.watch.tick(readPRs: false)
            try require(rig.host.followUps.count == 1 && rig.host.followUps[0].text.contains("bbbbbbb"), "W10 then the next read of the new head's result wakes once (review R1)")
        }
    }
}
