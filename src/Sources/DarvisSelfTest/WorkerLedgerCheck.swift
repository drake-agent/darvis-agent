import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func workerLedgerCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-worker-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let traces = root.appendingPathComponent("traces", isDirectory: true)
        TraceRecorder.isolateForTesting(in: traces)
        TraceRecorder.shared.configure(directory: traces, enabled: false)
        var spawned: [pid_t] = []
        defer {
            for pid in spawned { kill(-pid, SIGKILL); var status: Int32 = 0; waitpid(pid, &status, WNOHANG) }
            TraceRecorder.shared.configure(directory: nil, enabled: nil)
            try? FileManager.default.removeItem(at: root)
        }
        try await workerLedgerSessionCase(root.appendingPathComponent("session", isDirectory: true))
        try await workerLedgerSweepCase(root.appendingPathComponent("sweep", isDirectory: true), spawned: &spawned)
        try await workerLedgerMismatchCase(root.appendingPathComponent("mismatch", isDirectory: true), spawned: &spawned)
        try await workerLedgerDeadCase(root.appendingPathComponent("dead", isDirectory: true), spawned: &spawned)
        try await workerLedgerStoreWordingCase(root.appendingPathComponent("store", isDirectory: true))
        print("DARVIS_WORKER_LEDGER_OK")
    }

    private static func workerLedgerSessionCase(_ root: URL) async throws {
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let script = root.appendingPathComponent("claude-fixture")
        try Data(workerLedgerClaudeFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let ledger = try WorkerLedger(directory: support)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [project], claudeExecutable: script,
                              approvalDirectory: support, keepGoing: false, workers: ledger)
        var request = TaskRequest(kind: .claude, prompt: "say done", target: "Claude Code", projectPath: project.path)
        request.codexPrompt = .init(original: "클로드 코드에서 say done", text: "say done")
        let task = try await host.submit(request)
        let pidFile = project.appendingPathComponent("pid")
        try await waitUntil("the fake agent wrote its pid", timeout: 20) { FileManager.default.fileExists(atPath: pidFile.path) }
        let pid = pid_t(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        let generation = await store.get(task.id)?.generation
        let entry = ledger.recorded.first
        try require(ledger.recorded.count == 1 && entry?.pid == pid && entry?.pgid == pid && entry?.task == task.id
                    && entry?.generation == generation, "the running worker is recorded with its task, generation and group")
        try await waitUntil("the recorded name is the leader's settled name", timeout: 5) {
            ledger.recorded.first?.executable == WorkerLedger.identity(pid)?.name
        }
        try require(ledger.recorded.first.map(WorkerLedger.matches) == true, "the settled entry matches the live leader")
        FileManager.default.createFile(atPath: project.appendingPathComponent("go").path, contents: Data())
        try await waitUntil("the task completed", timeout: 20) { await store.get(task.id)?.status == .completed }
        try await waitUntil("the ledger dropped the ended worker", timeout: 10) { ledger.recorded.isEmpty }
        let onDisk = try JSONDecoder().decode([WorkerLedger.Entry].self, from: Data(contentsOf: support.appendingPathComponent("workers.json")))
        try require(onDisk.isEmpty, "workers.json is empty after the session ended")
        print("PASS: a worker is recorded on spawn and dropped on a clean end")
    }

    private static func workerLedgerSweepCase(_ directory: URL, spawned: inout [pid_t]) async throws {
        let task = UUID()
        var first: WorkerLedger? = try WorkerLedger(directory: directory)
        var refused = false
        do { _ = try WorkerLedger(directory: directory) } catch is WorkerLedger.Locked { refused = true }
        try require(refused, "a second ledger on the same folder is refused while the first holds it")
        let leader = try sleepGroup(directory)
        spawned.append(leader)
        first?.record(task: task, generation: 3, pid: leader)
        try require(first?.recorded.count == 1, "the group is recorded")
        let children = ProcessGroup.liveMembers(of: leader)
        try require(children.count >= 2, "the group has its leader and a child (\(children))")
        first = nil
        let next = try WorkerLedger(directory: directory)
        let started = Date()
        let stopped = await next.sweep()
        try require(stopped == [.init(task: task, generation: 3)], "the sweep reports the task whose worker it stopped (\(stopped))")
        try require(ProcessGroup.liveMembers(of: leader).isEmpty, "no live member of the group is left")
        try require(Date().timeIntervalSince(started) < 4, "the sweep took under 4 s")
        try require(next.recorded.isEmpty, "the swept entry is dropped")
        print("PASS: a leftover group whose leader matches is stopped at launch")
    }

    private static func workerLedgerMismatchCase(_ directory: URL, spawned: inout [pid_t]) async throws {
        var first: WorkerLedger? = try WorkerLedger(directory: directory)
        let leader = try sleepGroup(directory)
        spawned.append(leader)
        first?.record(task: UUID(), generation: 1, pid: leader)
        first = nil
        let file = directory.appendingPathComponent("workers.json")
        var entries = try JSONDecoder().decode([WorkerLedger.Entry].self, from: Data(contentsOf: file))
        try require(entries.count == 1, "one entry on disk")
        entries[0].started += 1
        try JSONEncoder().encode(entries).write(to: file)
        let next = try WorkerLedger(directory: directory)
        let stopped = await next.sweep()
        try require(stopped.isEmpty, "a start-time mismatch stops nothing")
        try require(ProcessGroup.liveMembers(of: leader).count >= 2, "the group is untouched")
        try require(next.recorded.isEmpty, "the mismatched entry is dropped")
        kill(-leader, SIGKILL)
        print("PASS: a start-time mismatch kills nothing and drops the entry")
    }

    private static func workerLedgerDeadCase(_ directory: URL, spawned: inout [pid_t]) async throws {
        var first: WorkerLedger? = try WorkerLedger(directory: directory)
        let leader = try sleepGroup(directory)
        first?.record(task: UUID(), generation: 1, pid: leader)
        first = nil
        kill(-leader, SIGKILL)
        var status: Int32 = 0
        try require(waitpid(leader, &status, 0) == leader, "the leader is reaped")
        let next = try WorkerLedger(directory: directory)
        try require(next.recorded.count == 1, "the dead leader's entry is still on disk")
        let stopped = await next.sweep()
        try require(stopped.isEmpty && next.recorded.isEmpty, "a dead leader's entry is dropped without a stop")
        _ = spawned
        print("PASS: a dead pid's entry is dropped")
    }

    private static func workerLedgerStoreWordingCase(_ directory: URL) async throws {
        var first: TaskStore? = try TaskStore(directory: directory)
        guard let store = first else { return }
        let a = try await store.submit(.init(kind: .codex, prompt: "a", projectPath: directory.path))
        let b = try await store.submit(.init(kind: .codex, prompt: "b", projectPath: directory.path))
        _ = try await store.update(a.id, generation: a.generation, status: .running, progress: "진행")
        _ = try await store.update(b.id, generation: b.generation, status: .running, progress: "진행")
        first = nil
        let reopened = try TaskStore(directory: directory, stoppedWorkers: [a.id])
        let stoppedLine = await reopened.get(a.id)?.progress
        let otherLine = await reopened.get(b.id)?.progress
        try require(stoppedLine == TaskStore.restartStoppedLine, "the stopped task says the leftover was stopped (\(stoppedLine ?? "nil"))")
        try require(otherLine?.contains("남아 있을 수 있어요") == true, "the other task keeps the may-be-left line (\(otherLine ?? "nil"))")
        try require(await reopened.get(a.id)?.status == .unknown, "the stopped task is unknown, never rerun")
        print("PASS: the restarted task's line says its leftover worker was stopped")
    }

    private static func sleepGroup(_ directory: URL) throws -> pid_t {
        let spawned = try ProcessGroup.spawn(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 300 & sleep 300; wait"],
                                             environment: ["PATH": "/bin:/usr/bin"], directory: directory, failure: "sh")
        for descriptor in [spawned.stdin, spawned.stdout, spawned.stderr] { close(descriptor) }
        let deadline = Date().addingTimeInterval(5)
        while ProcessGroup.liveMembers(of: spawned.pid).count < 3, Date() < deadline { usleep(20_000) }
        return spawned.pid
    }

    private static var workerLedgerClaudeFixture: String { #"""
#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
session = args[args.index('--session-id')+1]
def emit(v): print(json.dumps(v), flush=True)
initialize = json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}})
json.loads(sys.stdin.readline())
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['Read','Bash'],'mcp_servers':[],'permissionMode':'default'})
with open('pid.tmp', 'w') as f: f.write(str(os.getpid()))
os.rename('pid.tmp', 'pid')
for _ in range(600):
    if os.path.exists('go'): break
    time.sleep(0.05)
emit({'type':'result','subtype':'success','session_id':session,'is_error':False,'result':'done'})
for _ in sys.stdin: pass
"""# }
}
