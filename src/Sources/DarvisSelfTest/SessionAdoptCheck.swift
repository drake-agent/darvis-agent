import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func sessionAdoptCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-session-adopt-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("proj", isDirectory: true), other = root.appendingPathComponent("other", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let transcripts = home.appendingPathComponent(".claude/projects/-proj", isDirectory: true)
        for folder in [project, other, transcripts] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let outside = UUID().uuidString.lowercased()
        let outsideFile = transcripts.appendingPathComponent("\(outside).jsonl")
        let outsideBytes = Data("{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"로그인 버그 고쳐줘\"}}\n".utf8) // copy:fixture
        try outsideBytes.write(to: outsideFile)
        let script = root.appendingPathComponent("fake-claude.py")
        try Data(sessionAdoptFixture.replacingOccurrences(of: "@TRANSCRIPTS@", with: transcripts.path)
            .replacingOccurrences(of: "@ARGS@", with: root.appendingPathComponent("args").path).utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [project], claudeExecutable: script,
                              approvalDirectory: root.appendingPathComponent("store"), keepGoing: false)
        await host.setClaudeHome(home)
        func refusal(_ sessionID: String, _ cwd: URL) async -> String? {
            do { _ = try await host.adoptClaudeSession(sessionID, cwd: cwd.path, title: "x"); return nil }
            catch { return error.localizedDescription }
        }
        func followUp(_ parent: UUID, _ text: String) async throws -> TaskRecord {
            var request = TaskRequest(kind: .claude, prompt: text, target: "Claude Code", projectPath: project.path)
            request.codexPrompt = .init(original: text, text: text)
            request.parentTaskID = parent
            let record = try await host.submit(request)
            for _ in 0..<600 {
                if let task = try await host.listTasks().first(where: { $0.id == record.id }), task.status.isTerminal { return task }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CheckError.failed("the follow-up did not finish")
        }

        let elsewhere = await refusal(outside, other)
        try require(elsewhere?.contains("허용 안 된 프로젝트") == true, "a session outside the allowed project is refused (\(elsewhere ?? "taken"))")
        let unknown = await refusal(UUID().uuidString, project)
        try require(unknown?.contains("세션 기록 없음") == true, "a session with no transcript is refused (\(unknown ?? "taken"))")
        print("PASS SA-1 outside the allowed project, or with no transcript, 이어받기 is refused")

        let adopted = try await host.adoptClaudeSession(outside.uppercased(), cwd: project.path, title: "로그인 버그") // copy:fixture
        try require(adopted.kind == .claude && adopted.status == .completed && adopted.canFollowUp && adopted.forkedFrom == outside
                    && adopted.threadID != nil && adopted.threadID != outside && adopted.projectPath == project.path && adopted.agentConversation == nil,
                    "이어받기 makes a finished Claude Code coding task with a session of its own")
        let again = try await host.adoptClaudeSession(outside, cwd: project.path, title: "로그인 버그") // copy:fixture
        try require(again.id == adopted.id, "pressing 이어받기 twice gives the same task")
        let worktree = project.appendingPathComponent(".worktrees/\(CardWorktree.prefix)takeover", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try Data("gitdir: ../../.git/worktrees/takeover\n".utf8).write(to: worktree.appendingPathComponent(".git"))
        let inside = try await host.adoptClaudeSession(outside, cwd: worktree.path, title: "워크트리") // copy:fixture
        try require(inside.projectPath == worktree.path && RunningSessions.followsProject(inside, projectPath: project.path),
                    "a session in a folder inside the project can be the notch's follow-up target")
        var plain = inside; plain.forkedFrom = nil
        try require(!RunningSessions.followsProject(plain, projectPath: project.path)
                    && !RunningSessions.followsProject(inside, projectPath: project.path + "-other")
                    && RunningSessions.followsProject(adopted, projectPath: project.path),
                    "only a taken-over task may sit in a subfolder; a sibling folder with the same prefix never counts")
        print("PASS SA-2 이어받기 makes one Darvis Claude Code task that can take a follow-up")

        let first = try await followUp(adopted.id, "first")
        let own = adopted.threadID!
        try require(first.status == .completed && first.result == "FORK \(outside) \(own) first",
                    "the first follow-up forks the outside session into the task's own (\(first.result ?? first.error ?? ""))")
        let second = try await followUp(first.id, "second")
        try require(second.status == .completed && second.result == "RESUME \(own) second",
                    "a later follow-up resumes the task's own session (\(second.result ?? second.error ?? ""))")
        try require(try Data(contentsOf: outsideFile) == outsideBytes, "the outside session's transcript is never written")
        var child = TaskRecord(kind: .claude, title: "답", prompt: "답", target: "Claude Code", projectPath: worktree.path, status: .completed) // copy:fixture
        child.parentTaskID = inside.id
        var grandchild = child; grandchild.id = UUID(); grandchild.parentTaskID = child.id
        try require(RunningSessions.followsProject(grandchild, projectPath: project.path, tasks: [inside, child])
                    && !RunningSessions.followsProject(grandchild, projectPath: project.path, tasks: [child]),
                    "a follow-up of a taken-over task in a worktree keeps following the project")
        print("PASS SA-3 the first follow-up forks, the next resumes its own session, the outside session stays as it was")
        print("SESSION_ADOPT_CHECK_OK")
    }
}

private let sessionAdoptFixture = #"""
#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open('@ARGS@', 'a') as file: file.write(json.dumps(args) + '\n')
session = args[args.index('--session-id')+1] if '--session-id' in args else args[args.index('--resume')+1]
fork = '--fork-session' in args
if fork:
    assert args[args.index('--resume')+1] != session, 'forks from another session'
    source = args[args.index('--resume')+1]
def emit(value): print(json.dumps(value), flush=True)
initialize = json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}})
first = json.loads(sys.stdin.readline())
prompt = first['message']['content']
if '--replay-user-messages' in args:
    emit({'type':'user','isReplay':True,'uuid':'prompt-echo','session_id':session,'message':{'role':'user','content':prompt}})
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['Read','Glob','Grep','Edit','Write','Bash','TodoWrite'],'mcp_servers':[],'permissionMode':'default'})
# Like Claude Code: the new session gets its own transcript.
with open(os.path.join('@TRANSCRIPTS@', session + '.jsonl'), 'a') as file: file.write(json.dumps({'type':'user','message':{'content':prompt}}) + '\n')
answer = ('FORK ' + source + ' ' + session if fork else 'RESUME ' + session) + ' ' + prompt
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':answer}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':answer,'permission_denials':[]})
sys.stdin.read()
sys.exit(0)
"""#
