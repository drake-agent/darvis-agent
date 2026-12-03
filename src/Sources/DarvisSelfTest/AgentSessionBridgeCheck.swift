import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func agentSessionBridgeCheck(live: Bool = false) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-session-bridge-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { if !live { try? FileManager.default.removeItem(at: root) } }
        if live { FileHandle.standardOutput.write(Data("LIVE_EVIDENCE: \(root.path)\n".utf8)) }
        let firstID = "01a0f274-a98c-7512-a934-853419bbbf72"
        let busyID = "11111111-1111-4111-8111-111111111111"
        let fixture = root.appendingPathComponent("codex-fixture")
        try Data(catalogFixture.utf8).write(to: fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let home = FileManager.default.homeDirectoryForCurrentUser
        let host = HostClient(store: store, codexExecutable: live ? home.appendingPathComponent(".local/bin/codex") : fixture,
                              allowedProjects: [], claudeExecutable: home.appendingPathComponent(".local/bin/claude"), approvalDirectory: root)
        let list = try await host.listAgentSessions(.codex)
        try require(list.contains { $0.threadID == firstID }, "existing Codex session listed")
        let selected = try await host.connectAgentSession(.codex, threadID: firstID)
        try require(selected.threadID == firstID && selected.agentConversation == true && selected.externalAgentSession != nil,
                    "existing session selected without a model turn")
        if !live {
            do { _ = try await host.connectAgentSession(.codex, threadID: busyID); throw CheckError.failed("busy session accepted") }
            catch is DarvisError { print("PASS: busy external session rejected") }
            do { _ = try await host.connectAgentSession(.codex, threadID: "../../arbitrary"); throw CheckError.failed("invalid ID accepted") }
            catch is DarvisError { print("PASS: invalid external session ID rejected") }
        }
        let kinds: [TaskKind] = live ? [.codex, .claude] : [.codex]
        for kind in kinds {
            let parent: TaskRecord
            if kind == .codex { parent = selected }
            else {
                let sessions = try await host.listAgentSessions(.claude)
                guard let candidate = sessions.first(where: { $0.threadID == "c5004805-8002-4f38-a657-7617f4125496" }) else { throw CheckError.failed("synthetic desktop session missing") }
                parent = try await host.connectAgentSession(.claude, threadID: candidate.threadID)
            }
            let prompt = kind == .claude
                ? "Connection verification only. Do not use tools. What synthetic phrase did I ask you to remember? Reply only that phrase."
                : "Connection verification only. Do not use any tools, and do not continue previous work. Reply only AGENT_IMPORTED_OK."
            let expected = kind == .claude ? "darvis-bridge-lilac-74" : "AGENT_IMPORTED_OK"
            var request = TaskRequest(kind: kind, prompt: prompt, target: kind.agentTitle, parentTaskID: parent.id)
            request.agentConversation = true; request.codexPrompt = .init(original: prompt, text: prompt)
            let accepted = kind == .codex ? try await host.submitCodex(request) : try await host.submit(request)
            for _ in 0..<6000 {
                if await store.get(accepted.id)?.status.isTerminal == true { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let done = await store.get(accepted.id) else { throw DarvisError.missingTask }
            try require(done.status == .completed && done.threadID == parent.threadID && done.result?.contains(expected) == true,
                        "\(kind) imported same-session reply: \(done.error ?? done.result ?? "missing")")
            let reloaded = try TaskStore(directory: root.appendingPathComponent("store"))
            try require(await reloaded.get(done.id)?.externalAgentSession?.threadID == parent.threadID,
                        "external session binding persists on follow-up")
        }
        if !live { try claudeCatalogFixture(root.appendingPathComponent("home")) }
        print(live ? "AGENT_SESSION_BRIDGE_LIVE_OK" : "AGENT_SESSION_BRIDGE_OK")
    }

    private static func claudeCatalogFixture(_ home: URL) throws {
        let cwd = home.appendingPathComponent("work").path
        let id = "22222222-2222-4222-8222-222222222222"
        let directory = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/account/org")
        let slug = cwd.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        let transcripts = home.appendingPathComponent(".claude/projects/\(slug)")
        for folder in [directory, transcripts, URL(fileURLWithPath: cwd)] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let metadata = directory.appendingPathComponent("local_\(id).json")
        let row: [String: Any] = ["sessionId": "local_\(id)", "cliSessionId": id, "cwd": cwd, "title": "Fixture desktop session"]
        try JSONSerialization.data(withJSONObject: row).write(to: metadata)
        let transcript = transcripts.appendingPathComponent("\(id).jsonl")
        let reply = "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"synthetic\"}]}}\n"
        try Data(reply.utf8).write(to: transcript)
        let catalog = ClaudeDesktopSessions(home: home)
        try require(try catalog.resolve(id).threadID == id, "Claude desktop metadata and transcript mapping verified")
        let ongoing = reply + "{\"type\":\"user\",\"message\":{\"content\":\"pending\"}}\n"
        try Data(ongoing.utf8).write(to: transcript)
        do { _ = try catalog.resolve(id); throw CheckError.failed("unfinished Claude session accepted") }
        catch is DarvisError { print("PASS: unfinished Claude reply is unavailable") }
        try FileManager.default.removeItem(at: transcript)
        try require(try catalog.list().isEmpty, "Claude metadata without a matching transcript is excluded")
    }

    private static var catalogFixture: String { #"""
#!/usr/bin/env python3
import sys,json,os
first='01a0f274-a98c-7512-a934-853419bbbf72'
busy='11111111-1111-4111-8111-111111111111'
def emit(x):print(json.dumps(x),flush=True)
def row(id):return {'id':id,'cwd':os.path.dirname(os.path.abspath(__file__)),'preview':'Fixture existing session','updatedAt':1790829155,'status':{'type':'notLoaded'}}
for line in sys.stdin:
 v=json.loads(line);m=v.get('method');p=v.get('params',{});i=v.get('id')
 if m=='initialize':emit({'id':i,'result':{}})
 elif m=='thread/list':emit({'id':i,'result':{'data':[row(first),row(busy)],'nextCursor':None}})
 elif m=='thread/read':emit({'id':i,'result':{'thread':row(p['threadId'])}})
 elif m=='thread/turns/list':emit({'id':i,'result':{'data':[{'id':'prior','status':'inProgress' if p['threadId']==busy else 'completed'}]}})
 elif m=='config/read':emit({'id':i,'result':{'config':{'mcp_servers':{}}}})
 elif m=='thread/resume':
  assert p['threadId']==first and p['approvalPolicy']=='never' and p['runtimeWorkspaceRoots']==[]
  emit({'id':i,'result':{'thread':row(first),'runtimeWorkspaceRoots':[]}})
 elif m=='mcpServerStatus/list':emit({'id':i,'result':{'data':[]}})
 elif m=='turn/start':
  emit({'id':i,'result':{'turn':{'id':'probe'}}})
  emit({'method':'item/completed','params':{'threadId':first,'turnId':'probe','item':{'id':'reply','type':'agentMessage','phase':'final_answer','text':'AGENT_IMPORTED_OK'}}})
  emit({'method':'turn/completed','params':{'threadId':first,'turnId':'probe','turn':{'id':'probe','status':'completed'}}})
"""# }
}
