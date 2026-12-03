import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func claudeApprovalCheck(live: String? = nil) async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-approval-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fixture.py")
        try Data(claudePermissionFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root],
            claudeExecutable: live.map { URL(fileURLWithPath: $0) } ?? script, approvalDirectory: root.appendingPathComponent("rules"))
        let modes = live == nil ? ["write", "bash", "decline", "cancel", "outside", "symlink", "unsupported", "many", "duplicate"] : ["write", "bash", "decline"]
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("outside"), withDestinationURL: root.deletingLastPathComponent())
        for mode in modes {
            let filename = mode + ".txt"
            let prompt: String
            if live != nil {
                prompt = mode == "bash"
                    ? "Use Bash exactly once to run: printf DARVIS_APPROVED > bash.txt . Do not use other tools or background execution. Wait for permission; do not retry if denied. Then report the outcome."
                    : "Use Write exactly once to create \(filename) in the current directory with exactly DARVIS_APPROVED. Do not use other tools. Wait for permission; do not retry if denied. Then report the outcome."
            } else { prompt = mode }
            var request = TaskRequest(kind: .claude, prompt: prompt, target: "Claude Code", projectPath: root.path)
            request.codexPrompt = .init(original: prompt, text: prompt)
            let task = try await host.submit(request)
            var decision: CodexApprovalSubmission?
            var final: TaskRecord?
            for _ in 0..<(live == nil ? 500 : 6000) {
                guard let current = await store.get(task.id) else { throw CheckError.failed("missing task") }
                if let approval = current.pendingApproval, decision == nil {
                    try require(["write", "bash", "decline", "cancel", "many"].contains(mode), "\(mode): unsafe paths/tools never ask for approval")
                    try require(!FileManager.default.fileExists(atPath: root.appendingPathComponent(filename).path), "\(mode): no mutation before approval")
                    if mode == "cancel" { _ = try await host.cancel(task.id) }
                    else {
                        if live == nil {
                            do {
                                _ = try await host.decideApproval(task.id, submission: CodexApprovalSubmission(approval: approval, decision: .accept).withForeignID())
                                throw CheckError.failed("mismatched approval accepted")
                            } catch is CheckError { throw CheckError.failed("mismatched approval accepted") }
                            catch {}
                        }
                        let submission = CodexApprovalSubmission(approval: approval, decision: mode == "decline" ? .decline : .accept)
                        _ = try await host.decideApproval(task.id, submission: submission)
                        decision = submission
                        if live == nil { _ = try await host.decideApproval(task.id, submission: submission) }
                    }
                }
                if current.status.isTerminal { final = current; break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let final else { _ = try await host.cancel(task.id); throw CheckError.failed("\(mode) timed out") }
            let output = root.appendingPathComponent(filename)
            if ["write", "bash", "many"].contains(mode) {
                try require(decision != nil && final.status == .completed, "\(mode): approved tool completes, \(final.error ?? final.status.rawValue)")
                try require(try String(contentsOf: output, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "DARVIS_APPROVED", "\(mode): actual file has exact approved content")
            } else {
                try require(!FileManager.default.fileExists(atPath: output.path), "\(mode): declined/cancelled/unsafe tool does not write")
                if mode == "cancel" { try require(final.status == .cancelled, "pending approval cancelled") }
                if mode == "duplicate" { try require(final.status != .completed, "a repeated control request id fails the run") }
            }
        }
        if live == nil { try await claudeReadToolCheck(root: root, script: script) }
        print(live == nil ? "DARVIS_CLAUDE_APPROVAL_OK" : "DARVIS_CLAUDE_APPROVAL_LIVE_OK")
        if live == nil { try await standingApprovalCheck() }
    }

    static func claudeReadToolCheck(root: URL, script: URL) async throws {
        let fm = FileManager.default
        let project = root.appendingPathComponent("project")
        for folder in ["sub", "src", "linked"] {
            try fm.createDirectory(at: project.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("DARVIS_FAKE=1\n".utf8).write(to: project.appendingPathComponent(".env"))
        try Data("DARVIS_FAKE=1\n".utf8).write(to: project.appendingPathComponent("sub/.env.local"))
        try Data("func a() {}\n".utf8).write(to: project.appendingPathComponent("src/a.swift"))
        try Data("notes\n".utf8).write(to: project.appendingPathComponent("notes.txt"))
        try Data("func b() {}\n".utf8).write(to: project.appendingPathComponent("linked/b.swift"))
        let store = try TaskStore(directory: root.appendingPathComponent("read-store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [project], claudeExecutable: script,
                              approvalDirectory: root.appendingPathComponent("read-rules"))
        let cases: [(tool: String, input: [String: Any], allow: Bool)] = [
            ("Grep", ["pattern": "DARVIS_FAKE", "path": ".", "glob": ".env"], false),
            ("Grep", ["pattern": "x", "glob": "**/.ENV*"], false),
            ("Grep", ["pattern": "DARVIS_FAKE", "path": "sub"], false),
            ("Grep", ["pattern": "DARVIS_FAKE", "path": ".", "glob": ".env.local"], false),
            ("Grep", ["pattern": "DARVIS_FAKE"], false),
            ("Grep", ["pattern": "func", "path": "src", "-i": "yes"], false),
            ("Grep", ["pattern": "func", "path": "src", "follow": true], false),
            ("Glob", ["pattern": "/etc/*"], false),
            ("Glob", ["pattern": "../**"], false),
            ("Glob", ["pattern": "~/.ssh/*"], false),
            ("Glob", ["pattern": "**/.git/config"], false),
            ("Glob", ["pattern": "**/*.swift", "extra": "x"], false),
            ("Glob", ["pattern": "**/{notes.txt,.ENV}"], false),
            ("Glob", ["pattern": "?claude/**"], false),
            ("Glob", ["pattern": "*.local"], false),
            ("Glob", ["pattern": "**/*", "path": "~"], false),
            ("Grep", ["pattern": "x", "path": "~/.zshrc"], false),
            ("Read", ["file_path": "~/notes.txt"], false),
            ("Glob", ["pattern": "**/*.swift"], true),
            ("Glob", ["pattern": "**/*"], true),
            ("Grep", ["pattern": "func", "path": "src", "glob": "*.swift"], true),
            ("Grep", ["pattern": "func", "path": "src", "glob": "*.swift", "output_mode": "content", "-n": true, "-C": 2], true),
            ("Grep", ["pattern": "func", "path": "src", "glob": "*.{swift,txt}"], true),
            ("Read", ["file_path": project.appendingPathComponent("notes.txt").path], true),
            ("Glob", ["pattern": "?env.secrets"], false),
            ("Glob", ["pattern": "?env.*"], false),
            ("Glob", ["pattern": "*v.x"], false),
            ("Grep", ["pattern": "x", "path": "src", "glob": "?env.secrets"], false),
            ("Glob", ["pattern": "a*"], false),
            ("Glob", ["pattern": "**/a*"], false),
            ("Glob", ["pattern": "c*.md"], false),
            ("Glob", ["pattern": "b*"], true),
            ("Grep", ["pattern": "func", "path": "linked"], false),
            ("Glob", ["pattern": "**/*.swift"], false),
            ("Glob", ["pattern": "**/*.swift", "path": "src"], true),
        ]
        let linkCases = 3
        var failures = try await claudeToolCases(cases, host: host, store: store, root: root, project: project, first: 0) { index in
            if index == cases.count - linkCases {
                try fm.createSymbolicLink(at: project.appendingPathComponent("linked/away"), withDestinationURL: root)
            }
        }
        let ruled = HostClient(store: store, codexExecutable: nil, allowedProjects: [project], claudeExecutable: script,
                               approvalDirectory: root.appendingPathComponent("home-rules"))
        try await ruled.addApprovalRule(kind: .fileChange, command: nil, folder: project)
        let homeCases: [(tool: String, input: [String: Any], allow: Bool)] = [
            ("Write", ["file_path": "~/x.txt", "content": "x"], false),
            ("Edit", ["file_path": "~/.zshrc", "old_string": "a", "new_string": "b"], false),
            ("Write", ["file_path": "~", "content": "x"], false),
            ("Write", ["file_path": "~root/x.txt", "content": "x"], false),
            ("Write", ["file_path": "notes/~draft.txt", "content": "x"], true),
        ]
        failures += try await claudeToolCases(homeCases, host: ruled, store: store, root: root, project: project, first: cases.count)
        let protectedCases: [(tool: String, input: [String: Any], allow: Bool)] = [
            ("Write", ["file_path": "CLAUDE.local.md", "content": "x"], false),
            ("Write", ["file_path": "sub/CLAUDE.local.md", "content": "x"], false),
            ("Write", ["file_path": "Claude.Local.md", "content": "x"], false),
            ("Write", ["file_path": "AGENTS.override.md", "content": "x"], false),
            ("Edit", ["file_path": "sub/AGENTS.OVERRIDE.md", "old_string": "a", "new_string": "b"], false),
            ("Write", ["file_path": "notes-claude.local.md", "content": "x"], true),
        ]
        failures += try await claudeToolCases(protectedCases, host: ruled, store: store, root: root, project: project,
                                              first: cases.count + homeCases.count)
        for failure in failures { print("FAIL: " + failure) }
        let total = cases.count + homeCases.count + protectedCases.count
        guard failures.isEmpty else { throw CheckError.failed("claude read tools: \(failures.count) of \(total) cases wrong") }
        print("PASS: claude read tools \(cases.count) cases")
        print("PASS: claude home-path Write/Edit with a file-change rule \(homeCases.count) cases")
        print("PASS: claude protected instruction files with a file-change rule \(protectedCases.count) cases")
    }

    private static func claudeToolCases(_ cases: [(tool: String, input: [String: Any], allow: Bool)], host: HostClient,
                                        store: TaskStore, root: URL, project: URL, first: Int,
                                        before: (Int) throws -> Void = { _ in }) async throws -> [String] {
        var failures: [String] = []
        for (offset, item) in cases.enumerated() {
            try before(offset)
            let index = first + offset
            let json = String(decoding: try JSONSerialization.data(withJSONObject: item.input, options: [.sortedKeys]), as: UTF8.self)
            let prompt = "read \(index) \(item.tool) \(json)"
            var request = TaskRequest(kind: .claude, prompt: prompt, target: "Claude Code", projectPath: project.path)
            request.codexPrompt = .init(original: prompt, text: prompt)
            let task = try await host.submit(request)
            var sawCard = false
            var final: TaskRecord?
            for _ in 0..<500 {
                guard let current = await store.get(task.id) else { throw CheckError.failed("missing task") }
                if current.pendingApproval != nil { sawCard = true; _ = try? await host.cancel(task.id) }
                if current.status.isTerminal { final = current; break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let answer = (try? String(contentsOf: root.appendingPathComponent("read-\(index).txt"), encoding: .utf8)) ?? "none"
            let expected = item.allow ? "allow" : "deny"
            if final == nil || sawCard || answer != expected {
                failures.append("\(item.tool) \(json): expected \(expected) with no card, got \(answer)\(sawCard ? " and a card" : "")")
            }
        }
        return failures
    }
}

let claudePermissionFixture = #"""
#!/usr/bin/env python3
import json, os, sys, time
args=sys.argv[1:]
assert args[args.index('--permission-mode')+1]=='manual'
assert json.loads(args[args.index('--settings')+1])['permissions']['ask']==['Bash','Edit','Write']
session=args[args.index('--session-id')+1]
def emit(value): print(json.dumps(value),flush=True)
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
mode=json.loads(sys.stdin.readline())['message']['content']
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':['Read','Glob','Grep','Edit','Write','Bash'],'mcp_servers':[],'permissionMode':'default'})
tool='Bash' if mode=='bash' else 'Write'
data={'command':'printf DARVIS_APPROVED > bash.txt'} if mode=='bash' else {'file_path':os.path.join(os.getcwd(),mode+'.txt'),'content':'DARVIS_APPROVED'}
if mode=='outside': data['file_path']='/tmp/not-authorized.txt'
if mode=='symlink': data['file_path']=os.path.join(os.getcwd(),'outside/not-authorized.txt')
if mode=='unsupported': tool='WebFetch'
if mode.startswith('protect '): data['file_path']=os.path.join(os.getcwd(),mode.split()[1])
answer=None
if mode.startswith('read '):
    _,index,tool,raw=mode.split(' ',3); data=json.loads(raw)
    answer=os.path.join(os.path.dirname(os.path.abspath(__file__)),'read-'+index+'.txt')
def control(request_id):
    emit({'type':'control_request','request_id':request_id,'request':{'subtype':'can_use_tool','tool_name':'Read','input':{'file_path':os.path.abspath(__file__)}}})
    line=sys.stdin.readline()
    if not line: sys.exit(0)
    assert json.loads(line)['response']['request_id']==request_id
for index in range(200 if mode=='many' else 0): control('read-%d'%index)
if mode=='duplicate':
    control('read-dup'); control('read-dup')
emit({'type':'control_request','request_id':'permission-1','request':{'subtype':'can_use_tool','tool_name':tool,'input':data}})
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'waiting'}]}})
line=sys.stdin.readline()
if not line: sys.exit(0)
response=json.loads(line)['response']
assert response['request_id']=='permission-1'
decision=response['response']
assert 'updatedPermissions' not in decision
if answer:
    if decision['behavior']=='allow': assert decision['updatedInput']==data
    with open(answer,'w') as file:file.write(decision['behavior'])
elif decision['behavior']=='allow':
    assert decision['updatedInput']==data
    with open(mode+'.txt','w') as file:file.write('DARVIS_APPROVED')
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'done','permission_denials':[]})
"""#
