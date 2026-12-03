import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func codingStopCascadeCheck() async throws {
        setbuf(stdout, nil)
        let marker = "darvis-coding-stop-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(marker)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let traces = root.appendingPathComponent("traces", isDirectory: true)
        TraceRecorder.isolateForTesting(in: traces)
        TraceRecorder.shared.configure(directory: traces, enabled: false)
        defer {
            TraceRecorder.shared.configure(directory: nil, enabled: nil)
            try? FileManager.default.removeItem(at: root)
        }
        var recorded: [pid_t] = []
        do { try await stopCascadeCases(root: root, marker: marker, recorded: &recorded) }
        catch { await stopCascadeSweep(recorded, marker: marker); throw error }
        await stopCascadeSweep(recorded, marker: marker)
        print("DARVIS_CODING_STOP_CASCADE_OK")
    }

    private static func stopCascadeCases(root: URL, marker: String, recorded: inout [pid_t]) async throws {
        let claudeProject = root.appendingPathComponent("claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeProject, withIntermediateDirectories: true)
        let claude = try stopCascadeScript(root, name: "claude-fixture", body: stopCascadeClaudeFixture)
        let claudeStore = try TaskStore(directory: root.appendingPathComponent("claude-store"))
        let claudeHost = HostClient(store: claudeStore, codexExecutable: nil, allowedProjects: [claudeProject], claudeExecutable: claude,
                                    approvalDirectory: root.appendingPathComponent("claude-support"), keepGoing: false)
        var request = TaskRequest(kind: .claude, prompt: "dev server", target: "Claude Code", projectPath: claudeProject.path)
        request.codexPrompt = .init(original: "클로드 코드에서 dev server", text: "dev server")
        let claudeTask = try await claudeHost.submit(request)
        var failures: [String] = []
        do {
            try await stopCascadeCase("claude", host: claudeHost, store: claudeStore, task: claudeTask.id, project: claudeProject,
                                      marker: marker, recorded: &recorded)
        } catch { print("FAIL: \(error)"); failures.append("claude") }

        let codexProject = root.appendingPathComponent("codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexProject, withIntermediateDirectories: true)
        let codex = try stopCascadeScript(root, name: "codex-fixture", body: stopCascadeCodexFixture(late: false))
        let codexStore = try TaskStore(directory: root.appendingPathComponent("codex-store"))
        let codexHost = HostClient(store: codexStore, codexExecutable: codex, allowedProjects: [codexProject],
                                   approvalDirectory: root.appendingPathComponent("codex-support"))
        let codexTask = try await codexHost.submit(.init(kind: .codex, prompt: "dev server", projectPath: codexProject.path))
        do {
            try await stopCascadeCase("codex", host: codexHost, store: codexStore, task: codexTask.id, project: codexProject,
                                      marker: marker, recorded: &recorded)
        } catch { print("FAIL: \(error)"); failures.append("codex") }

        let lateProject = root.appendingPathComponent("codex-late", isDirectory: true)
        try FileManager.default.createDirectory(at: lateProject, withIntermediateDirectories: true)
        let late = try stopCascadeScript(root, name: "codex-late-fixture", body: stopCascadeCodexFixture(late: true))
        let lateStore = try TaskStore(directory: root.appendingPathComponent("codex-late-store"))
        let lateHost = HostClient(store: lateStore, codexExecutable: late, allowedProjects: [lateProject],
                                  approvalDirectory: root.appendingPathComponent("codex-late-support"))
        let lateTask = try await lateHost.submit(.init(kind: .codex, prompt: "dev server", projectPath: lateProject.path))
        do {
            try await stopCascadeCase("codex-late", host: lateHost, store: lateStore, task: lateTask.id, project: lateProject,
                                      marker: marker, recorded: &recorded, expect: .unknown, expectError: "멈추기 보냄 · 실행 종료 확인 실패")
        } catch { print("FAIL: \(error)"); failures.append("codex-late") }
        try require(failures.isEmpty, "Stop leaves nothing behind (failed: \(failures.joined(separator: ", ")))")
    }

    private static func stopCascadeCase(_ name: String, host: HostClient, store: TaskStore, task: UUID, project: URL,
                                        marker: String, recorded: inout [pid_t], expect: TaskStatus = .cancelled,
                                        expectError: String? = nil) async throws {
        let pids = project.appendingPathComponent("pids")
        try await waitUntil("\(name): the fake agent wrote its and its grandchild's pid", timeout: 20) {
            ((try? String(contentsOf: pids, encoding: .utf8)) ?? "").split(separator: " ").count == 2
        }
        let numbers = try String(contentsOf: pids, encoding: .utf8).split(separator: " ")
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        try require(numbers.count == 2, "\(name): two pids")
        let leader = numbers[0], grandchild = numbers[1]
        recorded += [leader, grandchild]
        let before = try await checkedProcessTable()
        print("\(name): ps before stop\n" + before.filter { $0.pid == leader || $0.pid == grandchild }.map(\.line).joined(separator: "\n"))
        let leaderRow = before.first { $0.pid == leader }
        try require(leaderRow?.pgid == leader && leader != getpgrp(), "\(name): the agent leads its own process group (pgid \(leaderRow?.pgid ?? -1), leader \(leader))")
        try require(before.contains { $0.pid == grandchild && $0.pgid == leader && $0.line.contains(marker) }, "\(name): the grandchild is in the agent's group")

        let stoppedAt = Date()
        _ = try await host.cancel(task)
        var status: TaskStatus?
        var stored: String?
        var seconds = Double.infinity
        while Date().timeIntervalSince(stoppedAt) < 10 {
            let record = await store.get(task)
            status = record?.status
            stored = record?.error
            let gone = [leader, grandchild].allSatisfy { kill($0, 0) == -1 && errno == ESRCH }
            if gone, status == expect { seconds = Date().timeIntervalSince(stoppedAt); break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let left = try await checkedProcessTable().filter { ($0.pid == leader || $0.pid == grandchild) && $0.line.contains(marker) }
        print("\(name): ps after stop (\(String(format: "%.2f", seconds)) s, task \(status?.rawValue ?? "missing"))\n"
              + (left.isEmpty ? "(neither pid in ps)" : left.map(\.line).joined(separator: "\n")))
        try require(left.isEmpty, "\(name): neither the agent nor its grandchild is left in ps")
        try require(seconds <= 6, "\(name): both pids were gone, the task \(expect.rawValue), within 6 s of Stop (\(String(format: "%.2f", seconds)) s)")
        try require(status == expect, "\(name): the stored task is \(expect.rawValue) (\(status?.rawValue ?? "missing"))")
        if let expectError {
            try require(stored?.contains(expectError) == true, "\(name): the stored error says \(expectError) (\(stored ?? "none"))")
        }
        print("PASS: \(name) Stop ends the agent and its grandchild in \(String(format: "%.2f", seconds)) s")
    }

    private static func checkedProcessTable() async throws -> [ProcessRow] {
        var command = ChildProcess.Command(executable: URL(fileURLWithPath: "/bin/ps"), arguments: ["-axo", "pid=,pgid=,command="],
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        command.discardsStderr = true
        let ps = await ChildProcess.executeLocal(command, timeout: 10)
        let rows = ps.output.split(separator: "\n").compactMap { raw -> ProcessRow? in
            let parts = raw.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = pid_t(parts[0]), let pgid = pid_t(parts[1]) else { return nil }
            return ProcessRow(pid: pid, pgid: pgid, line: String(raw))
        }
        guard ps.status == 0, !rows.isEmpty else { throw CheckError.failed("ps failed (status \(ps.status))") }
        return rows
    }

    private static func stopCascadeSweep(_ pids: [pid_t], marker: String) async {
        guard !pids.isEmpty else { return }
        guard let table = try? await checkedProcessTable() else {
            print("WARN: leftover pids \(pids.map(String.init).joined(separator: " ")) marker \(marker)")
            return
        }
        for row in table where pids.contains(row.pid) && row.line.contains(marker) { kill(row.pid, SIGKILL) }
    }

    private static func stopCascadeScript(_ root: URL, name: String, body: String) throws -> URL {
        let script = root.appendingPathComponent(name)
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    private static var stopCascadeGrandchild: String { #"""
import os, subprocess, sys
def grandchild():
    marker = os.path.basename(os.path.dirname(os.path.abspath(sys.argv[0])))
    null = open(os.devnull, 'r+b')
    child = subprocess.Popen([sys.executable, '-c', 'import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(300)', marker],
                             stdin=null, stdout=null, stderr=null, close_fds=True)
    with open('pids.tmp', 'w') as f: f.write('%d %d' % (os.getpid(), child.pid))
    os.rename('pids.tmp', 'pids')
"""# }

    private static var stopCascadeClaudeFixture: String { "#!/usr/bin/env python3\n" + stopCascadeGrandchild + "\n" + #"""
import json, time
args = sys.argv[1:]
session = args[args.index('--session-id')+1]
def emit(v): print(json.dumps(v), flush=True)
initialize = json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}})
json.loads(sys.stdin.readline())
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['Read','Bash'],'mcp_servers':[],'permissionMode':'default'})
grandchild()
time.sleep(300)
"""# }

    private static func stopCascadeCodexFixture(late: Bool) -> String {
        late ? stopCascadeCodexLateFixture : stopCascadeCodexPromptFixture
    }

    private static var stopCascadeCodexPromptFixture: String { "#!/usr/bin/env python3\n" + stopCascadeGrandchild + "\n" + #"""
import json
def emit(v): print(json.dumps(v), flush=True)
for line in sys.stdin:
    v = json.loads(line); method = v.get('method')
    if method == 'initialize': emit({'id':v['id'],'result':{}})
    elif method == 'thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method == 'turn/start':
        grandchild()
        emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
    elif method == 'turn/interrupt':
        emit({'id':v['id'],'result':{}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'interrupted'}}})
"""# }

    private static var stopCascadeCodexLateFixture: String { "#!/usr/bin/env python3\n" + stopCascadeGrandchild + "\n" + #"""
import json, signal, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
def emit(v): print(json.dumps(v), flush=True)
for line in sys.stdin:
    v = json.loads(line); method = v.get('method')
    if method == 'initialize': emit({'id':v['id'],'result':{}})
    elif method == 'thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method == 'turn/start':
        grandchild()
        emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
    elif method == 'turn/interrupt':
        time.sleep(2)
        emit({'id':v['id'],'result':{}})
time.sleep(300)
"""# }
}
