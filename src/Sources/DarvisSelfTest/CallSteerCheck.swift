import Foundation
import DarvisCore
import DarvisHost

@MainActor
func callSteerCheck() async throws {
    try require(CallSteerMessage.method == "turn/steer", "a live correction uses turn/steer")

    let pool = CallJobRegistry()
    let weather = pool.add(text: "서울 날씨 알려줘")
    try require(weather.source == .userVoice && pool.steerPlan(for: weather.id) == .turnSteer,
                "a running research line can be steered on the live turn")
    let news = pool.add(text: "부산 뉴스 알려줘", source: .userVoice)
    try require(news.state == .queued && pool.steerPlan(for: news.id) == .held,
                "a second research line waits and is not steered into the running turn")
    let button = pool.add(text: "로그인 버튼 고쳐 줘")
    try require(pool.steerPlan(for: button.id) == .coding, "a coding correction stays in the coding lane")

    let thread = UUID()
    pool.bind(id: weather.id, taskID: thread, requestID: UUID())
    let done = TaskRecord(
        id: thread, kind: .conversation, title: "날씨", prompt: "서울 날씨", target: "Darvis",
        status: .completed, result: "맑아요."
    )
    try require(pool.apply(done), "the research line finishes")
    try require(pool.steerPlan(for: weather.id) == .followUp(thread), "a finished line continues its thread")
    pool.reopen(weather.id)
    try require(pool.job(weather.id)?.id == weather.id && pool.job(weather.id)?.state == .running,
                "reopen keeps the same job and marks it running")

    var queue = CallJobQueue()
    queue.insert(CallJobInput(text: "done", source: .job))
    queue.insert(CallJobInput(text: "서울", source: .userVoice))
    queue.insert(CallJobInput(text: "멈춰", source: .stop))
    try require(queue.items.map(\.text) == ["멈춰", "서울", "done"], "stop and user speech jump ahead of a job line")
    let inbox = CallJobInput(text: "받은 편지", source: .inbox)
    queue.insert(inbox)
    try require(inbox.source == .inbox && !inbox.preempt && queue.items.last?.text == "받은 편지",
                "an inbox line waits at the back")

    try require(CallJobBurst.coalesce(["서울", "날씨", "알려"]) == ["서울 날씨 알려"],
                "short pieces that arrive together become one line")
    try require(CallJobBurst.coalesce(["서울 날씨 알려줘"]) == ["서울 날씨 알려줘"],
                "a single short line is not held")
    try require(CallJobBurst.coalesce(["서울 날씨 알려줘.", "비 와?"]) == ["서울 날씨 알려줘.", "비 와?"],
                "a sentence that already ended stays separate")
    try require(SpokenApprovalAnswer.hear("두 번째", actionClass: .send) == .needsTap,
                "voice option 2 on a send card asks for a tap")
    try require(!SpokenApprovalGate.acceptsOnSilence(), "silence never confirms a send or a merge")
    try await callSteerInFlightServerCheck()
}

private func callSteerInFlightServerCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("call-steer-in-flight-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let log = root.appendingPathComponent("requests.log")
    let script = try heldTurnLuna(root: root, log: log)
    let server = CodexConversationServer(executable: script, logDirectory: root)
    var failures: [String] = []
    func row(_ label: String, _ body: () async throws -> Void) async {
        do {
            try await body()
        } catch {
            print("FAIL: call-steer-in-flight: \(label): \(error)")
            failures.append(label)
        }
        fflush(stdout)
    }
    func steers() -> [[String: Any]] {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { $0["method"] as? String == "turn/steer" }
    }
    func liveTurn(_ number: Int, record: UUID?) async throws -> Task<String, Error> {
        let accepted = HeldTurnFlag()
        let chain = UUID()
        let turn = Task {
            try await ConversationTurn.$id.withValue(record) {
                try await server.turn(chain: chain, prompt: "turn \(number)", history: [], effort: "low",
                                      onAccepted: { accepted.set() }, onDelta: { _ in })
            }
        }
        let deadline = Deadline(seconds: 20)
        while !accepted.isSet && !deadline.expired { try await Task.sleep(for: .milliseconds(10)) }
        guard accepted.isSet else { turn.cancel(); throw CheckError.failed("turn \(number) never went live in 20 s") }
        return turn
    }
    func release(_ number: Int, _ turn: Task<String, Error>) async throws {
        try Data().write(to: root.appendingPathComponent("release-\(number)"))
        _ = try await turn.value
    }

    let taskA = UUID(), taskB = UUID()
    do {
        let first = try await liveTurn(1, record: taskA)
        await row("S1") {
            let steered = await server.steerLiveTurn(text: "x", record: taskB)
            try require(!steered && steers().isEmpty,
                        "call-steer-in-flight: S1 a live turn for task A is not steered by a correction for task B")
        }
        await row("S2") {
            let steered = await server.steerLiveTurn(text: "서울 뉴스로", record: taskA)
            for _ in 0..<200 where steers().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            let sent = steers()
            let params = sent.first?["params"] as? [String: Any] ?? [:]
            let input = (params["input"] as? [[String: Any]])?.first
            try require(steered && sent.count == 1 && params["expectedTurnId"] as? String == "turn-1"
                        && input?["text"] as? String == "서울 뉴스로",
                        "call-steer-in-flight: S2 the live turn for task A is steered by a correction for task A")
        }
        try await release(1, first)
        let second = try await liveTurn(2, record: nil)
        await row("S3") {
            let before = steers().count
            let steered = await server.steerLiveTurn(text: "x", record: UUID())
            try require(!steered && steers().count == before,
                        "call-steer-in-flight: S3 a live turn with no task record is never steered")
        }
        try await release(2, second)
        await row("S3") {
            let before = steers().count
            let steered = await server.steerLiveTurn(text: "x", record: taskA)
            try require(!steered && steers().count == before,
                        "call-steer-in-flight: S3 no turn is steered after the turn ends")
        }
    } catch {
        await server.stop()
        throw error
    }
    await server.stop()
    if !failures.isEmpty { throw CheckError.failed("call-steer-in-flight: \(failures.joined(separator: ", ")) failed") }
}

private final class HeldTurnFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var isSet: Bool { lock.withLock { stored } }
    func set() { lock.withLock { stored = true } }
}

private func heldTurnLuna(root: URL, log: URL) throws -> URL {
    let script = root.appendingPathComponent("fake-luna-held-turn")
    let source = #"""
    #!/usr/bin/python3
    import json, os, sys, threading, time
    LOG = "LOGPATH"
    ROOT = "ROOTPATH"
    lock = threading.Lock()
    def record(value):
        with lock:
            with open(LOG, "a") as f: f.write(json.dumps(value, ensure_ascii=False) + "\n")
    def out(message):
        with lock: print(json.dumps(message, ensure_ascii=False), flush=True)
    def hold(thread, turn, number):
        while not os.path.exists(os.path.join(ROOT, "release-%d" % number)): time.sleep(0.02)
        for method in ("item/started", "item/completed"):
            out({"method": method, "params": {"threadId": thread, "turnId": turn, "item": {"type": "agentMessage", "id": "a-%d" % number, "text": "답변"}}})
        out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": turn, "status": "completed"}}})
    threads = 0
    turns = 0
    for line in sys.stdin:
        value = json.loads(line)
        method = value.get("method")
        if method is None: continue
        record(value)
        if method == "initialized": continue
        if method == "initialize": result = {}
        elif method == "config/read": result = {"config": {"mcp_servers": {}}}
        elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}]}]}
        elif method == "thread/start":
            threads += 1
            result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": "thread-%d" % threads}}
        elif method == "mcpServerStatus/list": result = {"data": []}
        elif method == "turn/start":
            turns += 1
            result = {"turn": {"id": "turn-%d" % turns}}
        elif method == "turn/steer": result = {"turnId": value["params"]["expectedTurnId"]}
        else: result = {}
        out({"id": value["id"], "result": result})
        if method == "turn/start":
            threading.Thread(target=hold, args=(value["params"]["threadId"], "turn-%d" % turns, turns), daemon=True).start()
    """#.replacingOccurrences(of: "LOGPATH", with: log.path).replacingOccurrences(of: "ROOTPATH", with: root.path)
    try Data(source.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    return script
}
