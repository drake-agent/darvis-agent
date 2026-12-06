import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func claudeCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fixture.py")
        try Data(claudeFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root], claudeExecutable: script, approvalDirectory: root.appendingPathComponent("store"), keepGoing: false)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Claude fixture") { try await HostRPC.handle($0, client: host) }
        do {
            let phone = RemoteClient(endpoint: endpoint)
            let request = claudeRequest("first", project: root)
            let first = try await phone.submit(request)
            let done = try await waitClaude(first.id, client: phone)
            try require(done.status == .completed && done.result == "FINAL first" && done.canFollowUp, "TLS returns only confirmed Claude final result: \(done.status) \(done.error ?? "")")
            try require(done.agentPlan?.map(\.status) == [.completed, .inProgress] && done.agentPlan?.first?.text == "파일 찾기",
                        "TodoWrite becomes the stored plan")
            try require(done.steps?.contains { $0.tool == "TodoWrite" } != true, "TodoWrite is not counted as a step")
            try require(done.narration == "COMMENTARY is not the final answer", "assistant text between tools is the narration")
            try require(done.codexPrompt?.original == "클로드 코드에서 first" && done.messages.first?.text == done.codexPrompt?.original, "original speech and transmitted prompt remain separate")
            try require(try await phone.submit(request).id == first.id, "Claude replay returns the same task")
            var changed = request; changed.prompt = "different"; changed.codexPrompt?.text = "different"
            try await expectClaudeRejection { _ = try await phone.submit(changed) }
            let next = claudeRequest("resume", project: root, parent: done.id)
            let resumed = try await phone.submit(next)
            let resumedDone = try await waitClaude(resumed.id, client: phone)
            try require(resumedDone.status == .completed && resumedDone.threadID == done.threadID && resumedDone.result == "FINAL resume", "follow-up resumes the exact Claude session")
            try await expectClaudeRejection { _ = try await phone.submit(claudeRequest("stale parent", project: root, parent: done.id)) }
            try await expectClaudeRejection { _ = try await phone.followUp(resumed.id, text: "bypass confirmation", requestID: UUID()) }
            var missingDraft = claudeRequest("first", project: root); missingDraft.codexPrompt = nil
            try await expectClaudeRejection { _ = try await phone.submit(missingDraft) }
            try await expectClaudeRejection { _ = try await phone.submit(claudeRequest("first", project: URL(fileURLWithPath: "/unapproved"))) }
            let codexParent = try await store.submit(.init(kind: .codex, prompt: "fixture", target: "Codex", projectPath: root.path))
            _ = try await store.update(codexParent.id, generation: 0, status: .completed, threadID: UUID().uuidString)
            try await expectClaudeRejection { _ = try await phone.submit(claudeRequest("first", project: root, parent: codexParent.id)) }
            print("PASS: unapproved project, missing confirmation, cross-agent parent and stale parent rejected")
            for mode in ["auth", "is-error-success", "nonzero", "missing-result", "wrong-session", "wrong-cwd", "unsafe-tools", "denied", "malformed", "duplicate-result"] {
                let task = try await phone.submit(claudeRequest(mode, project: root))
                let failed = try await waitClaude(task.id, client: phone)
                try require(failed.status == .failed && failed.result == nil && !failed.canFollowUp, "\(mode) cannot become a successful answer; only 이어 하기 continues it")
                if mode == "auth" { try require(failed.error?.contains("로그인") == true, "authentication failure gives a useful phone message") }
            }
            let delayed = try await phone.submit(claudeRequest("cancel", project: root))
            for _ in 0..<200 {
                if await store.get(delayed.id)?.threadID != nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            _ = try await phone.cancel(delayed.id)
            let cancelled = try await waitClaude(delayed.id, client: phone)
            try require(cancelled.status == .cancelled && cancelled.canContinue, "cancellation waits for child exit; the stopped session can be continued")
            let pid = Int32(try String(contentsOf: root.appendingPathComponent("cancel.pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
            try require(kill(pid, 0) == -1 && errno == ESRCH, "cancelled Claude child is reaped")
            let interrupted = try await store.submit(claudeRequest("not launched", project: root))
            let reopened = try TaskStore(directory: root.appendingPathComponent("store"))
            let saved = await reopened.get(resumed.id), interruptedAfterRestart = await reopened.get(interrupted.id)
            try require(saved?.result == resumedDone.result && interruptedAfterRestart?.status == .unknown, "completed results persist; interrupted tasks never auto-replay")
            await listener.stop()
        } catch { await listener.stop(); throw error }
        let probe = ClaudeEventProbe()
        let timeout = ClaudeSession(executable: script, project: root, prompt: "timeout", sessionID: UUID().uuidString.lowercased(), resume: false, timeout: .milliseconds(250)) { await probe.accept($0) }
        await timeout.start()
        for _ in 0..<200 {
            if await probe.failure != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(await probe.failure?.contains("초과") == true, "deadline terminates stalled Claude process")
        try await claudeChildEnvironmentCheck(root: root)
        try await claudeTextBurstCheck(root: root, script: script)
        try await claudeInactivityChecks()
        try await claudeLapsedAcceptChecks()
        print("DARVIS_CLAUDE_OK")
    }

    private static func claudeChildEnvironmentCheck(root: URL) async throws {
        let forbidden = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT", "OTEL_LOG_RAW_API_BODIES"]
        for name in forbidden { setenv(name, "mock-not-a-key", 1) }
        defer { for name in forbidden { unsetenv(name) } }
        let dump = root.appendingPathComponent("claude-session-env.txt")
        let script = root.appendingPathComponent("fake-claude-env.sh")
        try "#!/bin/sh\nenv > '\(dump.path).tmp'\nmv '\(dump.path).tmp' '\(dump.path)'\nexit 1\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let session = ClaudeSession(executable: script, project: root, prompt: "env", sessionID: UUID().uuidString.lowercased(), resume: false, timeout: .seconds(10)) { _ in }
        await session.start()
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: dump.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await session.cancel()
        let lines = Set(((try? String(contentsOf: dump, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
        let names = Set(lines.compactMap { line in line.firstIndex(of: "=").map { String(line[..<$0]) } })
        let probed = forbidden + ["PATH", "HOME", "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_ENABLE_TELEMETRY", "GOPATH"]
        print("claude child env: " + probed.map { "\($0)=\(names.contains($0) ? "seen" : "absent")" }.joined(separator: " "))
        let leaked = forbidden.filter(names.contains)
        try require(!names.isEmpty, "fake claude dumped its environment")
        try require(leaked.isEmpty, "ClaudeSession child does not inherit \(leaked.joined(separator: ", "))")
        try require(lines.contains("CLAUDE_CODE_ENABLE_TELEMETRY=0") && names.contains("PATH") && names.contains("HOME"),
                    "ClaudeSession child gets the sealed environment (telemetry off, PATH and HOME kept)")
        print("PASS: ClaudeSession child environment is sealed")
    }

    private static func claudeTextBurstCheck(root: URL, script: URL) async throws {
        let store = try TaskStore(directory: root.appendingPathComponent("burst-store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root], claudeExecutable: script, approvalDirectory: root.appendingPathComponent("burst-store"), keepGoing: false)
        let task = try await host.submit(claudeRequest("text-burst", project: root))
        func waitProgress(_ progress: String) async throws -> TaskRecord {
            for _ in 0..<400 {
                if let current = await store.get(task.id), current.progress == progress { return current }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CheckError.failed("text burst never showed \(progress): \(await store.get(task.id)?.progress ?? "missing")")
        }
        func listed(after sentence: String) async throws -> [TaskRecord] {
            for _ in 0..<400 {
                let records = try await host.listTasks()
                if records.first(where: { $0.id == task.id })?.narration == sentence { return records }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CheckError.failed("text burst never handled \(sentence)")
        }
        let started = try await waitProgress("Claude Code가 작업을 시작했어요")
        let beforeText = await store.persistCount
        try Data().write(to: root.appendingPathComponent("burst-start"))
        let writing = try await waitProgress("Claude Code가 답변을 작성하고 있어요")
        let afterFirst = await store.persistCount
        try require(started.status == .running && writing.status == .running, "text burst task is running")
        try await Task.sleep(for: .milliseconds(30))
        let other = try await store.submit(.init(kind: .codex, prompt: "task B", target: "Codex", projectPath: root.path))
        let finishedB = try await store.update(other.id, generation: 0, status: .completed, threadID: UUID().uuidString)
        let otherWrites = (await store.persistCount) - afterFirst
        try await Task.sleep(for: .milliseconds(30))
        try Data().write(to: root.appendingPathComponent("burst-go"))
        let history = try await listed(after: "답변 조각 50.")
        let afterBurst = await store.persistCount
        let listedA = history.first { $0.id == task.id }, listedB = history.first { $0.id == other.id }
        let order = TaskHistory(records: history).ordered.map(\.latest.id)
        print("claude text burst history: A stored \(writing.updatedAt.timeIntervalSince1970), A listed \(listedA?.updatedAt.timeIntervalSince1970 ?? 0), B \(finishedB.updatedAt.timeIntervalSince1970)")
        try require(afterBurst == afterFirst + otherWrites, "texts 2-50 write nothing to the store (\(afterBurst - afterFirst - otherWrites) writes)")
        try require(await store.get(task.id)?.updatedAt == writing.updatedAt, "A's stored time stays at its first text")
        guard let listedA, let listedB else { throw CheckError.failed("the history lists A and B") }
        try require(listedA.updatedAt > listedB.updatedAt,
                    "the history time of A is its latest text, later than B's finish: A \(listedA.updatedAt.timeIntervalSince1970), B \(listedB.updatedAt.timeIntervalSince1970)")
        try require((order.firstIndex(of: task.id) ?? .max) < (order.firstIndex(of: other.id) ?? .max), "the history lists A above B")
        print("PASS: a Claude task that keeps streaming text lists by its latest text, above a task that finished after its first text")
        let changes = ChangeCounter()
        let listener = Task { for await _ in host.changes() { await changes.add() } }
        defer { listener.cancel() }
        try await Task.sleep(for: .milliseconds(400))
        let flushed = await changes.count
        try Data().write(to: root.appendingPathComponent("burst-repeat"))
        var refreshed = false
        for _ in 0..<250 {
            if await changes.count > flushed { refreshed = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(refreshed, "repeating the last sentence still sends a change event to an open history")
        let reopened = try await host.listTasks()
        let reorder = TaskHistory(records: reopened).ordered.map(\.latest.id)
        let againA = reopened.first { $0.id == task.id }
        try require(againA.map { $0.updatedAt > listedA.updatedAt } == true, "the refreshed history shows A with a later time than before")
        try require((reorder.firstIndex(of: task.id) ?? .max) < (reorder.firstIndex(of: other.id) ?? .max), "the refreshed history still lists A above B")
        try require(await store.persistCount == afterBurst, "the repeated text writes nothing to the store")
        print("PASS: an open history refreshes when Claude repeats its last sentence")
        let beforeTool = await store.persistCount
        try Data().write(to: root.appendingPathComponent("tool-go"))
        var toolHandled = false
        for _ in 0..<400 {
            let steps = try await host.listTasks().first { $0.id == task.id }?.steps ?? []
            if steps.contains(where: { $0.callID == "read1" && $0.state == .done }) { toolHandled = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(toolHandled, "the Read step is shown and finished")
        try await Task.sleep(for: .milliseconds(400))
        let afterTool = await changes.count
        guard let toolSaved = await store.get(task.id) else { throw CheckError.failed("A is still stored after the tool") }
        try Data().write(to: root.appendingPathComponent("tool-text"))
        var resumed: TaskRecord?
        for _ in 0..<250 {
            if let current = await store.get(task.id), current.progress == "Claude Code가 답변을 작성하고 있어요" { resumed = current; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let resumed else { throw CheckError.failed("the text after the tool never saved A as writing") }
        var resumedChange = false
        for _ in 0..<250 {
            if await changes.count > afterTool { resumedChange = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        print("claude text after tool: changes \(afterTool) -> \(await changes.count), stored time \(toolSaved.updatedAt.timeIntervalSince1970) -> \(resumed.updatedAt.timeIntervalSince1970)")
        try require(resumed.updatedAt > toolSaved.updatedAt, "the text after the tool moves A's stored time forward")
        try require(resumedChange, "the text after the tool sends a change event to an open history")
        let toolWrites = (await store.persistCount) - beforeTool
        print("PASS: an open history re-sorts when Claude writes again after a tool run")
        try Data().write(to: root.appendingPathComponent("burst-finish"))
        let done = try await waitClaude(task.id, client: host)
        var receiptSaved = false
        for _ in 0..<250 {
            if await store.get(task.id)?.workReceipt != nil { receiptSaved = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(receiptSaved, "the finished 만들기 run saves its work receipt")
        var judged = false
        for _ in 0..<250 {
            if await store.get(task.id)?.attention != nil { judged = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(judged, "the finished 만들기 run stores its attention verdict")
        let textWrites = (await store.persistCount) - beforeText - 2 - otherWrites - toolWrites
        print("claude text burst: 51 text messages, \(textWrites) store writes (first text \(afterFirst - beforeText))")
        try require(done.status == .completed && done.result == "FINAL text-burst", "text burst still completes with the final result: \(done.status) \(done.error ?? "")")
        try require(afterFirst - beforeText == 1, "the first text message writes the new progress once")
        try require(textWrites == 1, "51 text messages in a row write the store once, not \(textWrites) times")
        print("PASS: repeated Claude text messages write the store once")
    }

    static func claudeLiveCheck(executable: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = HostClient(store: try TaskStore(directory: root.appendingPathComponent("store")), codexExecutable: nil, allowedProjects: [root], claudeExecutable: executable, approvalDirectory: root.appendingPathComponent("store"))
        let first = try await host.submit(claudeRequest("Remember the synthetic code violet-lantern-42 for this session. Do not read any files or use tools. Reply only DARVIS_CLAUDE_FIRST_OK.", project: root))
        let done = try await waitClaude(first.id, client: host, attempts: 3000)
        if done.status != .completed {
            print("DARVIS_CLAUDE_LIVE_BLOCKED: \(done.error ?? done.status.rawValue)")
            return
        }
        try require(done.result?.contains("DARVIS_CLAUDE_FIRST_OK") == true, "actual Claude first answer")
        let next = try await host.submit(claudeRequest("What synthetic code did I ask you to remember? Reply only with that code. Do not use tools.", project: root, parent: done.id))
        let result = try await waitClaude(next.id, client: host, attempts: 3000)
        try require(result.status == .completed && result.threadID == done.threadID && result.result?.contains("violet-lantern-42") == true, "actual Claude session memory survives a second process")
        print("DARVIS_CLAUDE_LIVE_OK")
    }

    static func claudeRequest(_ text: String, project: URL, parent: UUID? = nil) -> TaskRequest {
        var request = TaskRequest(kind: .claude, prompt: text, target: "Claude Code", projectPath: project.path, parentTaskID: parent)
        request.codexPrompt = .init(original: "클로드 코드에서 " + text, text: text)
        return request
    }

    static func waitClaude(_ id: UUID, client: any DarvisClient, attempts: Int = 400) async throws -> TaskRecord {
        for _ in 0..<attempts {
            if let task = try await client.listTasks().first(where: { $0.id == id }), task.status.isTerminal { return task }
            try await Task.sleep(for: .milliseconds(20))
        }
        let last = try await client.listTasks().first { $0.id == id }
        throw CheckError.failed("Claude task did not finish: \(last?.prompt ?? "missing") / \(last?.status.rawValue ?? "missing") / \(last?.progress ?? "missing")")
    }

    private static func expectClaudeRejection(_ operation: () async throws -> Void) async throws {
        do { try await operation(); throw CheckError.failed("invalid Claude request accepted") }
        catch is CheckError { throw CheckError.failed("invalid Claude request accepted") }
        catch {}
    }
}

func claudeWireLog(_ dir: URL) throws -> [[String: Any]] {
    let text = (try? String(contentsOf: dir.appendingPathComponent("wire.log"), encoding: .utf8)) ?? ""
    return try text.split(separator: "\n").map {
        guard let line = try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] else { throw CheckError.failed("wire log line") }
        return line
    }
}

func claudeSleep(until time: Double) async throws {
    let left = time - Date().timeIntervalSince1970
    if left > 0 { try await Task.sleep(for: .milliseconds(Int(left * 1000))) }
}

let claudeWaitFixture = #"""
#!/usr/bin/env python3
import json, os, select, signal, sys, time, threading
args = sys.argv[1:]
session = args[args.index('--session-id')+1]
def emit(value): print(json.dumps(value), flush=True)
initialize = json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}})
mode = json.loads(sys.stdin.readline())['message']['content']
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['Read','Glob','Grep','Edit','Write','Bash','TodoWrite'],'mcp_servers':[],'permissionMode':'default'})
def text(value): emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':value}]}})
def finish():
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL '+mode,'permission_denials':[]})
    sys.stdout.flush(); os._exit(0)
if mode in ('stream', 'stream-gap'):
    # stream-gap: 0.6 s between the first two texts, so a slow handler of the second can outlast the first's countdown.
    if mode == 'stream-gap': text('working'); time.sleep(0.6)
    end = time.time() + 12
    while time.time() < end:
        text('working'); time.sleep(0.33)
    finish()
if mode == 'notices-only':
    text('working')
    end = time.time() + 30
    while time.time() < end:
        emit({'type':'system','subtype':'ui_invalidate','event':'ui.render','uuid':'u','session_id':session}); time.sleep(0.3)
    sys.exit(0)
if mode == 'stream-silence':
    for _ in range(3):
        text('working'); time.sleep(0.3)
    time.sleep(30); sys.exit(0)
marker = os.path.join(os.getcwd(), 'marker')
log = os.path.join(os.getcwd(), 'wire.log')
allowed = threading.Event()
answered = threading.Event()
answered2 = threading.Event()
def take(line):
    try: message = json.loads(line)
    except ValueError: return
    if message.get('type') != 'control_response': return
    response = message.get('response', {}); decision = response.get('response', {})
    entry = {'request_id':response.get('request_id'),'behavior':decision.get('behavior'),'updatedInput':decision.get('updatedInput'),'t':time.time()}
    with open(log, 'a') as file:
        file.write(json.dumps(entry)+'\n'); file.flush()
    if decision.get('behavior') == 'allow' and response.get('request_id') == 'perm1':
        open(marker, 'a').close(); allowed.set()
    if response.get('request_id') == 'perm1': answered.set()
    if response.get('request_id') == 'perm2': answered2.set()
# stdin is read raw from here on, and a read and the logging of what it brought happen under one lock, so the TERM
# handler below can log every line Darvis wrote before it stopped the fake.
busy = threading.Lock()
rest = [b'']
def drain():
    while True:
        try: chunk = os.read(0, 65536)
        except BlockingIOError: return True
        if not chunk: return False
        rest[0] += chunk
        while b'\n' in rest[0]:
            line, rest[0] = rest[0].split(b'\n', 1)
            take(line)
def reader():
    while True:
        select.select([0], [], [])
        with busy:
            if not drain(): return
def stopped(signum, frame):
    # A fake starved on a loaded Mac can get Darvis's TERM before its reader saw the lines Darvis wrote before it;
    # those are logged, then the TERM ends the fake as it would have.
    with busy: drain()
    signal.signal(signal.SIGTERM, signal.SIG_DFL); os.kill(os.getpid(), signal.SIGTERM)
os.set_blocking(0, False)
signal.signal(signal.SIGTERM, stopped)
reading = threading.Thread(target=reader, daemon=True)
reading.start()
emit({'type':'control_request','request_id':'perm1','request':{'subtype':'can_use_tool','tool_name':'Bash','input':{'command':'touch '+marker}}})
if mode == 'lapsed':
    # An allow runs the tool and finishes; a deny is taken like Claude Code does: it goes on to a final answer.
    answered.wait(60)
    if allowed.is_set(): finish()
    time.sleep(1.5)
    text('the command was denied; finishing without it')
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL '+mode})
    sys.stdout.flush()
    # Log every response until Darvis closes stdin (it does on the result), so a late one is still seen.
    reading.join(10); os._exit(0)
if mode == 'relapse':
    # The first card's answer (the expiry's deny) is followed at once by a second card; its answer finishes the run.
    answered.wait(60)
    emit({'type':'control_request','request_id':'perm2','request':{'subtype':'can_use_tool','tool_name':'Bash','input':{'command':'touch '+marker+'2'}}})
    answered2.wait(60); finish()
if mode == 'accept-continue':
    allowed.wait(60); finish()
if mode == 'stream-approval':
    end = time.time() + 3
    while time.time() < end:
        text('still working'); time.sleep(0.3)
if mode == 'cancel':
    time.sleep(2); emit({'type':'control_cancel_request','request_id':'perm1'})
time.sleep(30)
"""#

private actor ChangeCounter {
    var count = 0
    func add() { count += 1 }
}

private actor ClaudeEventProbe {
    var failure: String?
    func accept(_ event: ClaudeEvent) { if case .failed(let message) = event { failure = message } }
}

let claudeFixture = #"""
#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
for flag in ['--print','--verbose','--safe-mode','--restricted','--strict-mcp-config','--no-chrome','--disable-slash-commands']:
    assert flag in args, flag
for flag, value in [('--output-format','stream-json'),('--input-format','stream-json'),('--tools','Read,Glob,Grep,Edit,Write,Bash,TodoWrite'),('--permission-mode','manual'),('--permission-prompts','host'),('--permission-prompt-tool','stdio'),('--mcp-config','{"mcpServers":{}}')]:
    assert args[args.index(flag)+1] == value, flag
assert '--dangerously-skip-permissions' not in args
assert len(args[args.index('--append-system-prompt')+1]) > 20
session = args[args.index('--resume' if '--resume' in args else '--session-id')+1]
initialize = json.loads(sys.stdin.readline())
assert initialize['request']['subtype'] == 'initialize'
print(json.dumps({'type':'system','subtype':'ui_invalidate','event':'ui.render','uuid':'u1','session_id':session}), flush=True)
print(json.dumps({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}}), flush=True)
prompt = json.loads(sys.stdin.readline())['message']['content']
assert prompt not in args
with open('requests.jsonl','a') as file: file.write(json.dumps({'args':args,'prompt':prompt})+'\n')
def emit(value): print(json.dumps(value), flush=True)
# `--auto-continue`: a continued run (its prompt is the fixed note) ends as the next file in the project says, once.
# A continued limit stop resets an hour later than the first, as a real later window does.
later = 0
for name, case in [('next-limit','rate-limit'),('next-fail','generic-error')]:
    if os.path.exists(name):
        os.remove(name); prompt = case; later = 3600; break
if prompt in ['cancel','timeout']:
    with open(prompt+'.pid','w') as file: file.write(str(os.getpid()))
emit({'type':'system','subtype':'init','cwd':'/wrong' if prompt == 'wrong-cwd' else os.getcwd(),'session_id':session,'tools':['WebFetch'] if prompt == 'unsafe-tools' else ['Read','Glob','Grep','Edit','Write','Bash','TodoWrite'],'mcp_servers':[],'permissionMode':'default'})
if prompt in ['cancel','timeout']:
    time.sleep(30)
# Failure reasons (`--claude-failure-reasons`). rate-limit is the shape Claude Code 2.1.332 sends: a rate_limit_event per
# change, then the refused turn's assistant error with its own rate_limit_info, then an is_error result.
if prompt == 'rate-limit':
    reset = int(time.time()) + 3600 + later
    info = lambda status: {'status':status,'resetsAt':reset,'rateLimitType':'five_hour','isUsingOverage':False}
    emit({'type':'rate_limit_event','rate_limit_info':info('allowed_warning'),'uuid':'r1','session_id':session})
    emit({'type':'rate_limit_event','rate_limit_info':info('rejected'),'uuid':'r2','session_id':session})
    said = "You've hit your limit \u00b7 resets 3pm (Asia/Seoul)"
    emit({'type':'assistant','session_id':session,'error':'rate_limit','is_api_error_message':True,'api_error':'usage_limit_reached',
          'api_error_params':{'rate_limit_info':info('rejected')},'message':{'content':[{'type':'text','text':said}]}})
    with open('rate-limit.reset','w') as file: file.write(str(reset))
    emit({'type':'result','subtype':'success','is_error':True,'session_id':session,'result':said,'permission_denials':[],'terminal_reason':'api_error'})
    sys.exit(1)
if prompt == 'limit-recovered':
    # A warning-then-allowed run that later fails for another reason is not a limit stop.
    emit({'type':'rate_limit_event','rate_limit_info':{'status':'rejected','resetsAt':int(time.time())+60},'uuid':'r1','session_id':session})
    emit({'type':'rate_limit_event','rate_limit_info':{'status':'allowed'},'uuid':'r2','session_id':session})
    emit({'type':'result','subtype':'error_during_execution','is_error':True,'session_id':session,'result':'Tool crashed','permission_denials':[]})
    sys.exit(1)
if prompt == 'limit-words':
    said = 'Claude usage limit reached. Your limit will reset at 3pm.'
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':said}]}})
    emit({'type':'result','subtype':'success','is_error':True,'session_id':session,'result':said,'permission_denials':[]})
    sys.exit(1)
if prompt == 'result-auth':
    emit({'type':'result','subtype':'success','is_error':True,'session_id':session,'permission_denials':[],
          'result':'Failed to authenticate: this login reached its time limit and cannot be renewed. Run `claude auth login` to sign in again'})
    sys.exit(1)
if prompt == 'server-throttle':
    said = 'API Error: Server is temporarily limiting requests (not your usage limit)'
    emit({'type':'assistant','session_id':session,'error':'rate_limit','message':{'content':[{'type':'text','text':said}]}})
    emit({'type':'result','subtype':'success','is_error':True,'session_id':session,'result':said,'permission_denials':[]})
    sys.exit(1)
if prompt == 'throttle-words':
    emit({'type':'result','subtype':'success','is_error':True,'session_id':session,'permission_denials':[],
          'result':'API Error: Server is temporarily limiting requests (not your usage limit)'})
    sys.exit(1)
if prompt == 'errors-auth':
    emit({'type':'result','subtype':'error_during_execution','is_error':True,'session_id':session,'permission_denials':[],
          'errors':['Failed to authenticate. Please run /login.']})
    sys.exit(1)
if prompt == 'generic-error':
    emit({'type':'result','subtype':'success','is_error':True,'session_id':session,'permission_denials':[],
          'result':'API Error: 500 upstream broke near ' + 'sk' + '-FAKEFAKEFAKEFAKE1234' + '\nsecond line'})  # built here, never a literal key
    sys.exit(1)
if prompt == 'big-run':
    # 6 MB over 30 lines: more than the old 4 MB run total, each line far under the one-line cap.
    for n in range(30):
        emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'%d ' % n + 'x' * 200000}]}})
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL big-run','permission_denials':[]})
    sys.exit(0)
if prompt == 'oversize-line':
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'x' * 17000000}]}})
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL oversize-line','permission_denials':[]})
    sys.exit(0)
def wait_for(name):
    for _ in range(500):
        if os.path.exists(name): return
        time.sleep(0.02)
    sys.exit(3)
if prompt == 'text-burst':
    for n in range(1, 51):
        wait_for('burst-start' if n == 1 else 'burst-go')
        emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'답변 조각 %d.' % n}]}})
    wait_for('burst-repeat')
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'답변 조각 50.'}]}})
    wait_for('tool-go')
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'tool_use','id':'read1','name':'Read','input':{'file_path':'README.md'}}]}})
    emit({'type':'user','session_id':session,'message':{'content':[{'type':'tool_result','tool_use_id':'read1','content':'ok'}]}})
    wait_for('tool-text')
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'답변 조각 50.'}]}})
    wait_for('burst-finish')
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL text-burst','permission_denials':[]})
    sys.exit(0)
if prompt == 'first':
    assert '--session-id' in args
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'tool_use','id':'todo1','name':'TodoWrite','input':{'todos':[{'content':'파일 찾기','status':'completed','activeForm':'찾는 중'},{'content':'고치기','status':'in_progress','activeForm':'고치는 중'}]}}]}})
    emit({'type':'user','session_id':session,'message':{'content':[{'type':'tool_result','tool_use_id':'todo1','content':'ok'}]}})
    with open('session','w') as file: file.write(session)
if prompt == 'resume':
    assert '--resume' in args
    assert open('session').read() == session
if prompt == 'auth':
    emit({'type':'assistant','session_id':session,'error':'authentication_failed'})
    sys.exit(1)
if prompt == 'malformed': print('not-json', flush=True); sys.exit(0)
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'COMMENTARY is not the final answer'}]}})
if prompt == 'missing-result': sys.exit(0)
result = {'type':'result','subtype':'success','is_error':prompt=='is-error-success','session_id': 'wrong' if prompt=='wrong-session' else session,'result':'FINAL '+prompt,'permission_denials':[{'tool_name':'Read'}] if prompt=='denied' else []}
emit(result)
if prompt == 'duplicate-result': emit(result)
sys.exit(1 if prompt == 'nonzero' else 0)
"""#
