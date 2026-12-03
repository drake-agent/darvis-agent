import Foundation
import Darwin
import DarvisHost

func sessionReaderPoolCheck() async throws {
    setbuf(stdout, nil)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-session-readers-\(UUID())", isDirectory: true)
    let markers = root.appendingPathComponent("markers", isDirectory: true)
    try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    func script(_ name: String, _ body: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(body.replacingOccurrences(of: "MARKERS", with: markers.path).utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    let claude = try script("fake-claude", sessionReaderClaudeFake)
    let codex = try script("fake-codex", sessionReaderCodexFake)
    let luna = try script("fake-luna", sessionReaderLunaFake)
    let count = max(8, 2 * ProcessInfo.processInfo.activeProcessorCount)
    Thread.detachNewThread {
        sleep(90)
        let started = ((try? FileManager.default.contentsOfDirectory(atPath: markers.path)) ?? []).filter { $0.hasPrefix("started-") }.count
        print("session-readers: FAIL: not done within 90 s (\(started) of \(count) children started; the probe or the sessions never finished)")
        fflush(stdout)
        try? FileManager.default.removeItem(at: root)
        exit(1)
    }

    let runs = Task { () -> [String?] in
        await withTaskGroup(of: String?.self) { group in
            for index in 0..<count {
                switch index % 3 {
                case 0: group.addTask { await runClaudeSession(claude, project: root) }
                case 1: group.addTask { await runCodexSession(codex, project: root) }
                default: group.addTask { await runConversationServer(luna, logs: root) }
                }
            }
            var outcomes: [String?] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }
    }
    let probe: (started: Int, failure: String?, delay: Duration?) = await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            var started = 0
            let deadline = Date().addingTimeInterval(6)
            while true {
                started = ((try? FileManager.default.contentsOfDirectory(atPath: markers.path)) ?? []).filter { $0.hasPrefix("started-") }.count
                if started >= count || Date() >= deadline { break }
                usleep(50_000)
            }
            let t0 = ContinuousClock.now
            let stamp = ProbeStamp()
            let ran = DispatchSemaphore(value: 0)
            Task.detached { stamp.set(ContinuousClock.now); ran.signal() }
            guard ran.wait(timeout: .now() + 10) == .success, let t1 = stamp.get() else {
                continuation.resume(returning: (started, "a detached task did not run within 10 s", nil)); return
            }
            let delay = t1 - t0
            continuation.resume(returning: (started, delay < .milliseconds(500) ? nil : "a detached task waited \(delay) for a thread", delay))
        }
    }
    var failures: [String] = []
    if probe.started >= count, probe.failure == nil {
        print("session-readers: probe PASS: a detached task started after \(probe.delay.map { "\($0)" } ?? "?") with \(count) silent sessions live")
    } else {
        let line = "session-readers: probe FAIL: \(probe.started) of \(count) children started; \(probe.failure ?? "probe ok after \(probe.delay.map { "\($0)" } ?? "?")")"
        print(line); failures.append(line)
    }
    let outcomes = await runs.value
    let bad = outcomes.compactMap { $0 }
    if outcomes.count == count, bad.isEmpty {
        print("session-readers: sessions PASS: \(count) of \(count) sessions ended normally (\((count + 2) / 3) Claude, \((count + 1) / 3) Codex, \(count / 3) conversation server)")
    } else {
        let line = "session-readers: sessions FAIL: \(bad.count) of \(outcomes.count) did not end normally: \(bad.prefix(5).joined(separator: "; "))"
        print(line); failures.append(line)
    }
    fflush(stdout)
    guard failures.isEmpty else { throw CheckError.failed(failures.joined(separator: "\n")) }
    print("SESSION_READERS_OK")
}

private func runClaudeSession(_ executable: URL, project: URL) async -> String? {
    let (events, sink) = AsyncStream.makeStream(of: String?.self)
    let session = ClaudeSession(executable: executable, project: project, prompt: "probe", sessionID: UUID().uuidString.lowercased(),
                                resume: false, timeout: .seconds(90), logDirectory: project) { event in
        switch event {
        case .completed(let text): sink.yield(text == "FINAL probe" ? nil : "claude completed with \(text.prefix(80))"); sink.finish()
        case .failed(let why): sink.yield("claude failed: \(why)"); sink.finish()
        case .cancelled: sink.yield("claude cancelled"); sink.finish()
        default: break
        }
    }
    await session.start()
    for await outcome in events { return outcome }
    return "claude never finished"
}

private func runCodexSession(_ executable: URL, project: URL) async -> String? {
    let (events, sink) = AsyncStream.makeStream(of: String?.self)
    let session = CodexSession(executable: executable, project: project, prompt: "probe", inactivityTimeout: 90, logDirectory: project) { event in
        switch event {
        case .completed(let text): sink.yield(text == "FINAL probe" ? nil : "codex completed with \(text.prefix(80))"); sink.finish()
        case .failed(let why): sink.yield("codex failed: \(why)"); sink.finish()
        case .interrupted: sink.yield("codex interrupted"); sink.finish()
        default: break
        }
    }
    await session.start()
    for await outcome in events { return outcome }
    return "codex never finished"
}

private func runConversationServer(_ executable: URL, logs: URL) async -> String? {
    let server = CodexConversationServer(executable: executable, logDirectory: logs)
    let outcome: String?
    do {
        let answer = try await server.turn(chain: UUID(), prompt: "probe", history: [], effort: "low", onDelta: { _ in })
        outcome = answer.contains("FINAL probe") ? nil : "server answered \(answer.prefix(80))"
    } catch { outcome = "server turn failed: \(error)" }
    await server.stop()
    return outcome
}

private final class ProbeStamp: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ContinuousClock.Instant?
    func set(_ instant: ContinuousClock.Instant) { lock.withLock { value = instant } }
    func get() -> ContinuousClock.Instant? { lock.withLock { value } }
}

private let sessionReaderClaudeFake = #"""
#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
session = args[args.index('--session-id')+1]
initialize = json.loads(sys.stdin.readline())
print(json.dumps({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}}), flush=True)
prompt = json.loads(sys.stdin.readline())['message']['content']
print(json.dumps({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['Read'],'mcp_servers':[],'permissionMode':'default'}), flush=True)
open(os.path.join('MARKERS', 'started-claude-%d' % os.getpid()), 'w').close()
time.sleep(8)
print(json.dumps({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL '+prompt,'permission_denials':[]}), flush=True)
sys.exit(0)
"""#

private let sessionReaderCodexFake = #"""
#!/usr/bin/env python3
import json, os, sys, time
def out(message): print(json.dumps(message), flush=True)
for line in sys.stdin:
    value = json.loads(line)
    method = value.get('method')
    if method is None or method == 'initialized': continue
    if method == 'initialize': result = {}
    elif method == 'config/read': result = {'config': {'mcp_servers': {}}}
    elif method == 'thread/start': result = {'model': 'fake', 'thread': {'id': 'thread-1'}}
    elif method == 'turn/start': result = {'turn': {'id': 'turn-1'}}
    else: result = {}
    out({'id': value['id'], 'result': result})
    if method == 'turn/start':
        prompt = value['params']['input'][0]['text']
        open(os.path.join('MARKERS', 'started-codex-%d' % os.getpid()), 'w').close()
        time.sleep(8)
        out({'method': 'item/completed', 'params': {'threadId': 'thread-1', 'turnId': 'turn-1', 'item': {'type': 'agentMessage', 'id': 'm1', 'phase': 'final_answer', 'text': 'FINAL ' + prompt}}})
        out({'method': 'turn/completed', 'params': {'threadId': 'thread-1', 'turn': {'id': 'turn-1', 'status': 'completed'}}})
"""#

private let sessionReaderLunaFake = #"""
#!/usr/bin/env python3
import json, os, sys, time
def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
for line in sys.stdin:
    value = json.loads(line)
    method = value.get('method')
    if method is None or method == 'initialized': continue
    if method == 'initialize': result = {}
    elif method == 'config/read': result = {'config': {'mcp_servers': {}}}
    elif method == 'model/list': result = {'data': [{'id': 'gpt-6-luna', 'supportedReasoningEfforts': [{'reasoningEffort': 'low'}]}]}
    elif method == 'thread/start': result = {'model': value['params']['model'], 'modelProvider': 'openai', 'runtimeWorkspaceRoots': [], 'thread': {'id': 'thread-1'}}
    elif method == 'mcpServerStatus/list': result = {'data': []}
    elif method == 'turn/start': result = {'turn': {'id': 'turn-1'}}
    else: result = {}
    out({'id': value['id'], 'result': result})
    if method == 'turn/start':
        open(os.path.join('MARKERS', 'started-server-%d' % os.getpid()), 'w').close()
        time.sleep(8)
        for kind in ('item/started', 'item/completed'):
            out({'method': kind, 'params': {'threadId': 'thread-1', 'turnId': 'turn-1', 'item': {'type': 'agentMessage', 'id': 'a-1', 'text': 'FINAL probe'}}})
        out({'method': 'turn/completed', 'params': {'threadId': 'thread-1', 'turn': {'id': 'turn-1', 'status': 'completed'}}})
"""#
