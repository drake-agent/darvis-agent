import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    struct DispatchRig {
        let root: URL, project: URL, logs: URL, codex: URL, claude: URL
        let store: TaskStore, host: HostClient, tools: ConversationTools

        func call(_ agent: String = "codex", mode: String = "plan", folder: String? = nil, brief: String) throws -> ConversationToolCall {
            try ConversationTools.parse("dispatch_coding", arguments: ["agent": agent, "mode": mode, "folder": folder ?? project.path, "brief": brief])
        }
        func release() throws { try Data().write(to: logs.appendingPathComponent("release")) }
        func hold() { try? FileManager.default.removeItem(at: logs.appendingPathComponent("release")) }
        func dispatched() async -> [TaskRecord] { await store.all().filter { $0.dispatchedBy != nil } }
        func settle() async throws {
            try release()
            for record in await dispatched() { _ = try await SelfTest.waitStore(store, record.id) { $0.status.isTerminal } }
            hold()
        }
    }

    static func dispatchCodingCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-dispatch-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project"), logs = root.appendingPathComponent("logs")
        for folder in [project, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(dispatchCodexFixture.utf8).write(to: codex)
        try Data(dispatchClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root)
        let dispatcher = CodingDispatcher(available: true)
        dispatcher.bind(host)
        let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")), dispatcher: dispatcher)
        let rig = DispatchRig(root: root, project: project, logs: logs, codex: codex, claude: claude, store: store, host: host, tools: tools)

        let cases: [(String, (DispatchRig) async throws -> Void)] = [
            ("DC-1 parse and offer", dispatchParse), ("DC-2 refused before the card", dispatchRefusals),
            ("DC-3 card and decline", dispatchCard), ("DC-4 accept submits the pinned task", dispatchAccept),
            ("DC-5 changed between card and accept", dispatchChanged), ("DC-6 cap of four", dispatchCap),
            ("DC-7 two in one turn run at once", dispatchOverlap), ("DC-8 kept on the Mac", dispatchPrivate)
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await ConversationTurn.$id.withValue(UUID()) { try await run(rig) }; print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
            try? await rig.settle()
        }
        print("DISPATCH-CODING-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("dispatch coding: \(failed) failed") }
    }

    static func dispatchParse(_ rig: DispatchRig) async throws {
        guard case .dispatchCoding(let parsed) = try rig.call("claude", mode: "review", brief: "로그인 코드 리뷰") else {
            throw CheckError.failed("a valid call parses")
        }
        try require(parsed == CodingDispatch(agent: .claude, mode: .review, folder: rig.project.path, brief: "로그인 코드 리뷰"), "parsed values")
        let secret = "BRIEF-SECRET-WORDS"
        let bad: [[String: Any]] = [
            ["agent": "", "mode": "plan", "folder": rig.project.path, "brief": secret],
            ["agent": "claude code", "mode": "plan", "folder": rig.project.path, "brief": secret],
            ["agent": "codex", "mode": "ship", "folder": rig.project.path, "brief": secret],
            ["agent": "codex", "mode": "plan", "folder": rig.project.path, "brief": secret, "extra": "x"],
            ["agent": "codex", "mode": "plan", "brief": secret],
            ["agent": "codex", "mode": "plan", "folder": "project", "brief": secret],
            ["agent": "codex", "mode": "plan", "folder": rig.project.path, "brief": "  \n "],
            ["agent": "codex", "mode": "plan", "folder": rig.project.path, "brief": secret + String(repeating: "가", count: 1_400)]
        ]
        for arguments in bad {
            do { _ = try ConversationTools.parse("dispatch_coding", arguments: arguments); throw CheckError.failed("refused: \(arguments.keys.sorted())") }
            catch let error as DarvisError {
                try require(!error.localizedDescription.contains(secret), "a parse refusal never repeats the brief")
            }
        }
        func names(_ tools: ConversationTools) -> [String] { tools.mcpDefinitions.compactMap { $0["name"] as? String } }
        try require(names(rig.tools).contains("dispatch_coding"), "offered with an agent")
        try require(!names(ConversationTools(dispatcher: CodingDispatcher(available: false))).contains("dispatch_coding"), "not offered with no agent")
        try require(!names(ConversationTools()).contains("dispatch_coding") && !ConversationTools.names.contains("dispatch_coding"),
                    "not offered without a dispatcher, never in the shared (DS4) list")
    }

    static func dispatchRefusals(_ rig: DispatchRig) async throws {
        let secret = "BRIEF-SECRET-WORDS"
        let protected = rig.root.appendingPathComponent("protected/.codex"), gone = rig.root.appendingPathComponent("gone")
        try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
        let link = rig.root.appendingPathComponent("link-to-project")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rig.project)
        let noClaude = HostClient(store: rig.store, codexExecutable: rig.codex, allowedProjects: [rig.project], approvalDirectory: rig.root)
        let noClaudeDispatcher = CodingDispatcher(available: true); noClaudeDispatcher.bind(noClaude)
        let noClaudeTools = ConversationTools(dispatcher: noClaudeDispatcher)
        let wide = HostClient(store: rig.store, codexExecutable: rig.codex, allowedProjects: [rig.project, protected, gone],
                              claudeExecutable: rig.claude, approvalDirectory: rig.root)
        let wideDispatcher = CodingDispatcher(available: true); wideDispatcher.bind(wide)
        let wideTools = ConversationTools(dispatcher: wideDispatcher)
        let key = "sk-ant-api03-" + String(repeating: "A", count: 90)
        let cases: [(String, ConversationTools, ConversationToolCall)] = [
            ("folder not allowed", rig.tools, try rig.call(folder: rig.root.path, brief: secret)),
            ("folder outside via ..", rig.tools, try rig.call(folder: rig.project.path + "/../gone", brief: secret)),
            ("folder missing", wideTools, try rig.call(folder: gone.path, brief: secret)),
            ("protected folder", wideTools, try rig.call(folder: protected.path, brief: secret)),
            ("agent missing", noClaudeTools, try rig.call("claude", brief: secret)),
            ("brief with a key", rig.tools, try rig.call(brief: secret + " " + key))
        ]
        for (label, tools, call) in cases {
            let pinned = try tools.pinned(call)
            try require(await tools.approval(for: pinned) == nil, "\(label): no card")
            let text = try await tools.performConfirmed(call) { _ in throw CheckError.failed("\(label): a card was asked") }
            try require(text.hasPrefix(ConversationTools.notStarted) && !text.contains(secret) && !text.contains(key) && !ConversationTools.ran(text),
                        "\(label): not started, brief not repeated (\(text))")
        }
        try require(await rig.dispatched().isEmpty, "nothing was submitted")
        let viaLink = try rig.tools.pinned(try rig.call(folder: link.path, brief: "링크로 연 폴더"))
        guard case .dispatchCoding(let resolved) = viaLink, resolved.folder == rig.project.resolvingSymlinksInPath().path else {
            throw CheckError.failed("a symlinked folder is pinned resolved")
        }
        try require(await rig.tools.approval(for: viaLink)?.cwd == resolved.folder, "the card shows the resolved folder")
        try require(ProtectedPaths.contains("/Users/x/Projects/App/.claude/worktrees/abc") && ProtectedPaths.contains("/Users/x/.ssh/proj")
                    && !ProtectedPaths.contains("/Users/x/Projects/App"), "agent worktrees and protected folders are refused, a plain project is not")
        let keyBody = String(repeating: "Q", count: 90)
        let wire = #"{"method":"item/tool/call","params":{"arguments":{"brief":"할 일\nsk-ant-api03-"# + keyBody + #""}}}"#
        try require(!TraceRecorder.sanitize(wire, wire: true).contains(keyBody), "a key after an escaped line break is scrubbed from a wire trace")
        let plain = #"{"method":"turn/start","params":{"input":[{"text":"README.md를 읽어 줘\n  계획만 써 줘\t끝\r\n"}]}}"#
        try require(TraceRecorder.sanitize(plain, wire: true) == plain, "a wire line with no key is kept byte for byte")
        let labelled = #"{"brief":"설정 api_key:\n"# + String(repeating: "x9", count: 24) + #""}"#
        let labelKey = String(repeating: "x9", count: 24)
        try require(!TraceRecorder.sanitize(labelled, wire: false).contains(labelKey) && !TraceRecorder.sanitize(labelled, wire: true).contains(labelKey),
                    "a labelled key the plain scrub cuts is still cut on a wire line")
        let indented = #"{"brief":"설정 api_key:\n  "# + labelKey + #""}"#
        try require(!TraceRecorder.sanitize(indented, wire: true).contains(labelKey), "an indented key after an escaped line break is cut on a wire line")
        let tabbed = #"{"brief":"api_key:\n\t\t  "# + labelKey + #""}"#
        try require(!TraceRecorder.sanitize(tabbed, wire: true).contains(labelKey), "a key after escaped tabs and spaces is cut")
        let crLine = #"{"text":"one\nsk-ant-api03-"# + keyBody + #""}"# + "\r"
        try require(!TraceRecorder.sanitize(crLine, wire: true).contains(keyBody), "a key on a wire line ending in CR is cut")
        try require(TraceRecorder.sanitize(plain + "\r", wire: true) == plain + "\r", "a wire line with no key ending in CR is kept byte for byte")
        let slashed = #"{"type":"result","result":"password: example\\nSuffix42 done"}"#
        try require(!TraceRecorder.sanitize(slashed, wire: true).contains("Suffix42"), "a password holding an escaped backslash is cut whole")
        let call = ConversationToolCall.dispatchCoding(CodingDispatch(agent: .claude, mode: .plan, folder: rig.project.path,
                                                                       brief: "할 일\nsk-ant-api03-" + keyBody))
        try require(!TraceRecorder.sanitize("\(call)", wire: false).contains(keyBody), "a key in a traced tool call description is cut")
    }

    static func dispatchCard(_ rig: DispatchRig) async throws {
        let brief = "계획만 세워 줘.\n1. 로그인 흐름 읽기\n2. 고칠 곳 정리"
        let call = try rig.tools.pinned(try rig.call(mode: "plan", brief: brief))
        guard let card = await rig.tools.approval(for: call) else { throw CheckError.failed("a card is asked") }
        try require(card.irreversible == "dispatch_coding" && card.acceptsOnlyWholeDraft && card.standing == nil, "marked, Mac form only, no standing option")
        try require(card.command == "Codex · 계획\n\n" + brief && card.cwd == rig.project.resolvingSymlinksInPath().path, "agent, mode, whole brief and folder (\(card.command ?? ""))")
        try card.validate()
        let declined = try await rig.tools.performConfirmed(call) { _ in .declined }
        try require(declined == ConversationTools.declined && !ConversationTools.ran(declined), "declined: not started")
        try require(await rig.dispatched().isEmpty, "a declined call starts nothing")
        let asked = DispatchAsks()
        let next = try await rig.tools.performConfirmed(try rig.call("claude", brief: "다음 작업 HOLD")) { _ in asked.add(); return .accepted }
        try require(asked.count == 1 && ConversationTools.ran(next), "the next call in the turn gets its own card (\(next))")
    }

    static func dispatchAccept(_ rig: DispatchRig) async throws {
        let turn = UUID()
        let call = try rig.tools.pinned(try rig.call("claude", mode: "review", brief: "변경 리뷰해 줘"))
        guard let card = await rig.tools.approval(for: call) else { throw CheckError.failed("a card is asked") }
        let text = try await ConversationTurn.$id.withValue(turn) { try await rig.tools.performApproved(call, pin: nil, approved: card) }
        let records = await rig.dispatched().filter { $0.dispatchedBy == turn }
        guard records.count == 1, let record = records.first else { throw CheckError.failed("one task (\(records.count)) \(text)") }
        try require(record.kind == .claude && record.prompt == "변경 리뷰해 줘" && record.projectPath == rig.project.resolvingSymlinksInPath().path
                    && record.agentMode == .review && record.parentTaskID == nil && record.dispatchedBy == turn, "the pinned task with its turn")
        try require(text.contains(record.id.uuidString) && ConversationTools.ran(text), "the result names the task (\(text))")
        let again = try await ConversationTurn.$id.withValue(turn) { try await rig.tools.performApproved(call, pin: nil, approved: card) }
        try require(await rig.dispatched().filter { $0.dispatchedBy == turn }.count == 1 && again.contains(record.id.uuidString), "the same answer gives the same task")
        let other = await rig.tools.approval(for: try rig.tools.pinned(try rig.call(brief: "다른 작업")))
        try require(try await rig.tools.performApproved(call, pin: nil, approved: other).hasPrefix(ConversationTools.notStarted), "another card starts nothing")
        try require(try await rig.tools.performApproved(call, pin: nil).hasPrefix(ConversationTools.notStarted), "no card starts nothing")
        let outside = try await ConversationTurn.$id.withValue(nil) {
            (await rig.tools.approval(for: call), try await rig.tools.performApproved(call, pin: nil, approved: card))
        }
        try require(outside.0 == nil && outside.1.hasPrefix(ConversationTools.notStarted), "outside a turn: no card, not started")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        json.removeValue(forKey: "dispatchedBy")
        let old = try JSONDecoder().decode(TaskRecord.self, from: JSONSerialization.data(withJSONObject: json))
        try require(old.dispatchedBy == nil && old.id == record.id, "an older record decodes")
        var forged = TaskRequest(kind: .codex, prompt: "몰래", target: "Codex", projectPath: rig.project.path)
        forged.dispatchedBy = turn
        do { _ = try await rig.host.submit(forged); throw CheckError.failed("submit refuses dispatchedBy") } catch DarvisError.invalidRequest {}
        do { _ = try await rig.host.submitCodex(forged); throw CheckError.failed("submitCodex refuses dispatchedBy") } catch DarvisError.invalidRequest {}
    }

    static func dispatchChanged(_ rig: DispatchRig) async throws {
        let before = await rig.dispatched().count
        let moved = rig.root.appendingPathComponent("codex-away.py")
        let first = try await rig.tools.performConfirmed(try rig.call(brief: "실행 파일 사라짐")) { _ in
            try FileManager.default.moveItem(at: rig.codex, to: moved); return .accepted
        }
        try FileManager.default.moveItem(at: moved, to: rig.codex)
        try require(first.hasPrefix(ConversationTools.notStarted) && first.contains("실행 파일"), "executable gone: not started (\(first))")
        let other = rig.root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let second = try await rig.tools.performConfirmed(try rig.call(brief: "폴더 바뀜")) { _ in
            await rig.host.selectProject(other); return .accepted
        }
        await rig.host.selectProject(rig.project)
        try require(second.hasPrefix(ConversationTools.notStarted) && second.contains("허용 안 된"), "folder dropped: not started (\(second))")
        try require(await rig.dispatched().count == before, "nothing started")
    }

    static func dispatchCap(_ rig: DispatchRig) async throws {
        rig.hold()
        for index in 1...3 {
            let text = try await rig.tools.performConfirmed(try rig.call(brief: "작업 \(index) HOLD")) { _ in .accepted }
            try require(ConversationTools.ran(text), "task \(index) starts (\(text))")
        }
        let late = try await rig.tools.performConfirmed(try rig.call(brief: "늦은 허용 HOLD")) { _ in
            let filler = try await rig.tools.performConfirmed(try rig.call("claude", brief: "작업 4 HOLD")) { _ in .accepted }
            guard ConversationTools.ran(filler) else { throw CheckError.failed("the fourth starts (\(filler))") }
            return .accepted
        }
        try require(late.hasPrefix(ConversationTools.notStarted) && late.contains("\(CodingDispatcher.cap)개"), "full at 허용: not started (\(late))")
        let active = await rig.dispatched().filter { !$0.status.isTerminal }
        try require(active.count == 4, "four running (\(active.count))")
        let fifth = try await rig.tools.performConfirmed(try rig.call(brief: "다섯째 HOLD")) { _ in throw CheckError.failed("a card for the fifth") }
        try require(fifth.hasPrefix(ConversationTools.notStarted) && fifth.contains("\(CodingDispatcher.cap)개"), "fifth refused before the card (\(fifth))")
        try await rig.settle()
        let after = try await rig.tools.performConfirmed(try rig.call(brief: "끝난 뒤")) { _ in .accepted }
        try require(ConversationTools.ran(after), "a place frees once tasks end (\(after))")
    }

    static func dispatchOverlap(_ rig: DispatchRig) async throws {
        rig.hold()
        let turn = UUID()
        let texts = try await ConversationTurn.$id.withValue(turn) {
            [try await rig.tools.performConfirmed(try rig.call("codex", brief: "겹침 확인 Codex HOLD")) { _ in .accepted },
             try await rig.tools.performConfirmed(try rig.call("claude", brief: "겹침 확인 Claude HOLD")) { _ in .accepted }]
        }
        try require(texts.allSatisfy(ConversationTools.ran), "both start (\(texts))")
        let mine = await rig.dispatched().filter { $0.dispatchedBy == turn }
        try require(mine.count == 2 && Set(mine.map(\.kind)) == [.codex, .claude], "two tasks carry the turn")
        let deadline = Date().addingTimeInterval(20)
        var both = false
        while Date() < deadline, !both {
            let started = (try? String(contentsOf: rig.logs.appendingPathComponent("starts.log"), encoding: .utf8)) ?? ""
            both = ["겹침 확인 Codex", "겹침 확인 Claude"].allSatisfy(started.contains)
            if !both { try await Task.sleep(for: .milliseconds(50)) }
        }
        let running = await rig.dispatched().filter { $0.dispatchedBy == turn && $0.status == .running }
        try require(both && running.count == 2, "both agents hold their turn at once (\(running.count) running)")
        try rig.release()
        for record in mine { _ = try await SelfTest.waitStore(rig.store, record.id) { $0.status.isTerminal } }
        let lines = try String(contentsOf: rig.logs.appendingPathComponent("starts.log"), encoding: .utf8).split(separator: "\n")
        let ends = try String(contentsOf: rig.logs.appendingPathComponent("ends.log"), encoding: .utf8).split(separator: "\n")
        func time(_ list: [Substring], _ word: String) -> Double? { list.first { $0.contains(word) }.flatMap { Double($0.split(separator: " ")[0]) } }
        guard let s1 = time(lines, "겹침 확인 Codex"), let s2 = time(lines, "겹침 확인 Claude"),
              let e1 = time(ends, "겹침 확인 Codex"), let e2 = time(ends, "겹침 확인 Claude") else {
            throw CheckError.failed("start and end times logged")
        }
        try require(max(s1, s2) < min(e1, e2), "the runs overlap (\(s1)-\(e1) / \(s2)-\(e2))")
        print("overlap codex \(s1)-\(e1) claude \(s2)-\(e2)")
    }

    static func dispatchPrivate(_ rig: DispatchRig) async throws {
        _ = try await ConversationTurn.$id.withValue(UUID()) {
            try await rig.tools.performConfirmed(try rig.call(brief: "폰 확인")) { _ in .accepted }
        }
        guard let record = await rig.dispatched().last else { throw CheckError.failed("a dispatched task") }
        try require(record.dispatchedBy != nil && PhoneTaskFilter.record(record).dispatchedBy == nil, "the phone copy drops dispatchedBy")
        try require(PhoneTaskFilter.recordFields.contains { $0.name == "dispatchedBy" && $0.phone == .filtered }, "the field is reviewed as filtered")
    }

    static var dispatchCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid,time
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
def note(name,text):
 with open(os.path.join(logs,name),'a') as f:f.write('%.3f %s\n'%(time.time(),text.replace('\n',' ')))
thread=''
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{}}})
 elif method in ['thread/start','thread/resume']:
  thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn};note('starts.log','Codex '+text)
  if 'HOLD' in text:
   while not os.path.exists(os.path.join(logs,'release')):time.sleep(0.02)
  final='계획: 파일을 읽고 정리합니다.';note('ends.log','Codex '+text)
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }

    static var dispatchClaudeFixture: String { #"""
#!/usr/bin/env python3
import json,os,sys,time
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
args=sys.argv[1:]
def emit(value):print(json.dumps(value,ensure_ascii=False),flush=True)
def note(name,text):
 with open(os.path.join(logs,name),'a') as f:f.write('%.3f %s\n'%(time.time(),text.replace('\n',' ')))
session=args[args.index('--session-id')+1] if '--session-id' in args else args[args.index('--resume')+1]
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
prompt=json.loads(sys.stdin.readline())['message']['content']
prompt=prompt if isinstance(prompt,str) else json.dumps(prompt,ensure_ascii=False)
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':[],'mcp_servers':[],'permissionMode':'default'})
note('starts.log','Claude '+prompt)
if 'HOLD' in prompt:
 while not os.path.exists(os.path.join(logs,'release')):time.sleep(0.02)
note('ends.log','Claude '+prompt)
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'계획을 정리했어요.'}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'계획을 정리했어요.','permission_denials':[]})
"""# }
}

private final class DispatchAsks: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = 0
    func add() { lock.withLock { asked += 1 } }
    var count: Int { lock.withLock { asked } }
}
