import Foundation
import CryptoKit
import DarvisCore
import DarvisHost

extension SelfTest {
    static let agentModesBaseNarration = "작업 중에는 다음에 할 일을 한국어 한 문장으로 먼저 말하고, 여러 단계면 계획(할 일 목록)을 먼저 세워 주세요."
        + "\n\n" + AgentOutcome.instruction
    static let agentModesBaseCodexParams: [String: Any] = [
        "cwd": "<project>", "permissions": "darvis", "approvalPolicy": "on-request", "developerInstructions": agentModesBaseNarration
    ]
    static let agentModesBaseClaudeArguments: [String] = [
        "--print", "--verbose", "--output-format", "stream-json", "--safe-mode", "--restricted",
        "--tools", "Read,Glob,Grep,Edit,Write,Bash,TodoWrite", "--permission-mode", "manual", "--permission-prompts", "host",
        "--input-format", "stream-json", "--permission-prompt-tool", "stdio", "--replay-user-messages",
        "--settings", "{\"permissions\":{\"ask\":[\"Bash\",\"Edit\",\"Write\"]}}",
        "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", "--no-chrome", "--disable-slash-commands",
        "--session-id", "<session>", "--append-system-prompt", agentModesBaseNarration
    ]

    static func agentModesCheck() async throws {
        setbuf(stdout, nil)
        for rule in ["Dasks나 다른 보드에 카드를 올리거나", "claude, codex 같은 다른 에이전트 CLI를 실행하지 마세요", "직접 가진 편집 도구로 바꾸세요"] {
            try require(agentModesBaseNarration.contains(rule), "the coding instruction carries: \(rule)")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-agent-modes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appendingPathComponent("logs"), project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        setenv("DARVIS_AGENT_MODES_LOG", logs.path, 1)
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(agentModesCodexFixture.utf8).write(to: codex)
        try Data(agentModesClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude,
                              approvalDirectory: root)
        let context = AgentModesContext(root: root, logs: logs, project: project, store: store, host: host)

        let cases: [(String, (AgentModesContext) async throws -> Void)] = [
            ("AM-1", agentModesParse), ("AM-2", agentModesCodexPlan), ("AM-3", agentModesCodexReview),
            ("AM-4", agentModesCodexBuild), ("AM-5", agentModesClaudePlan), ("AM-6", agentModesClaudeReview),
            ("AM-7", agentModesClaudeBuild), ("AM-8", agentModesValidation), ("AM-9", agentModesStore),
            ("AM-10", agentModesFollowUps), ("AM-11", agentModesFollowUpRPC)
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await run(context); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
        }
        print("AGENT-MODES-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("agent modes: \(failed) failed") }
    }

    struct AgentModesContext {
        let root: URL, logs: URL, project: URL
        let store: TaskStore, host: HostClient
    }

    static func agentModesParse(_ c: AgentModesContext) async throws {
        let matches: [(String, AgentMode, String)] = [
            ("계획 모드로 로그인 버그 고칠 방법 정리해", .plan, "로그인 버그 고칠 방법 정리해"),
            ("review mode: check the diff", .review, "check the diff"),
            ("빌드 모드로 README 고쳐", .build, "README 고쳐"),
            ("review mode 로직 확인", .review, "로직 확인")
        ]
        for (text, mode, rest) in matches {
            let found = AgentMode.leading(in: text)
            try require(found?.mode == mode && found?.rest == rest, "leading(\(text)) = \(String(describing: found))")
        }
        for text in ["계획 세워줘", "리뷰 모드", "review modern APIs", "review mode_foo", "리뷰 모드변경 확인", "review mode2 check"] {
            try require(AgentMode.leading(in: text) == nil, "leading(\(text)) is nil")
        }
        let coding = try AgentCommand.parse("코덱스한테 리뷰 모드로 이 브랜치 봐줘")
        try require(coding?.kind == .codex && coding?.mode == .review && coding?.instruction == "이 브랜치 봐줘" && coding?.isConversation == false,
                    "coding hand-off names its mode: \(String(describing: coding))")
        let conversation = try AgentCommand.parse("클로드한테 리뷰 모드로 오늘 날씨 물어봐")
        try require(conversation?.kind == .claude && conversation?.isConversation == true && conversation?.mode == nil
                    && conversation?.instruction == "리뷰 모드로 오늘 날씨 물어봐", "a conversation keeps its words: \(String(describing: conversation))")
    }

    static func agentModesCodexPlan(_ c: AgentModesContext) async throws {
        let record = try await agentModesRunCodex(c, prompt: "로그인 정리 계획", mode: "plan")
        try require(record.agentMode == .plan, "record keeps plan")
        let params = try agentModesLastThread(c)
        try agentModesRequireReadOnly(params.params, instruction: AgentMode.plan.instruction(for: .codex)!, method: params.method, expected: "thread/start")
    }

    static func agentModesCodexReview(_ c: AgentModesContext) async throws {
        try? FileManager.default.removeItem(at: c.logs.appendingPathComponent("release"))
        let id = try await agentModesSubmitCodex(c, prompt: "변경 리뷰 APPROVALS", mode: "review")
        var sawApproval = false, sawActivity = false
        for _ in 0..<1000 {
            guard let current = await c.store.get(id) else { throw CheckError.failed("missing review task") }
            if current.pendingApproval != nil || current.status == .awaitingApproval { sawApproval = true }
            if !sawActivity, try await c.host.listTasks().first(where: { $0.id == id })?.activity == "계획/리뷰 모드라 거절했어요" {
                sawActivity = true
                try Data().write(to: c.logs.appendingPathComponent("release"))
            }
            if current.status.isTerminal { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let final = await c.store.get(id)
        try require(final?.status == .completed, "review run completes: \(final?.status.rawValue ?? "missing") \(final?.error ?? "")")
        try require(sawActivity, "activity line 계획/리뷰 모드라 거절했어요 appears")
        try require(!sawApproval && final?.pendingApproval == nil && (final?.approvalHistory ?? []).isEmpty, "no approval card in review")
        let decisions = try agentModesLines(c.logs.appendingPathComponent("codex-approvals.jsonl"))
        try require(decisions.count == 2 && decisions.allSatisfy { ($0["result"] as? [String: Any])?["decision"] as? String == "decline" },
                    "command and file-change approvals declined on the wire: \(decisions)")
        let params = try agentModesLastThread(c)
        try agentModesRequireReadOnly(params.params, instruction: AgentMode.review.instruction(for: .codex)!, method: params.method, expected: "thread/start")
    }

    static func agentModesCodexBuild(_ c: AgentModesContext) async throws {
        for mode in ["build", nil] as [String?] {
            let record = try await agentModesRunCodex(c, prompt: "README 고쳐", mode: mode)
            try require(record.agentMode == nil, "build is stored as nil")
            let params = try agentModesLastThread(c)
            try require(params.method == "thread/start", "build starts a thread")
            try require(NSDictionary(dictionary: agentModesNormalized(params.params, project: c.project)).isEqual(to: agentModesBaseCodexParams),
                        "build params equal the launch base (\(mode ?? "no mode")): \(params.params)")
        }
    }

    static func agentModesClaudePlan(_ c: AgentModesContext) async throws {
        let build = try await agentModesRunClaude(c, prompt: "README 고쳐", mode: nil)
        try require(build.record.status == .completed, "build reference run completes")
        let plan = try await agentModesRunClaude(c, prompt: "설치 방법 계획 ASK:Edit", mode: "plan")
        try require(plan.record.status == .completed && plan.record.agentMode == .plan, "plan run completes: \(plan.record.error ?? "")")
        try require(agentModesValue(plan.arguments, after: "--tools") == "Read,Glob,Grep,TodoWrite", "plan tool list: \(plan.arguments)")
        try require(agentModesWithout(plan.arguments) == agentModesWithout(build.arguments), "every other argument equals 만들기's")
        try require(agentModesValue(plan.arguments, after: "--append-system-prompt")?.contains(AgentMode.plan.instruction(for: .claude)!) == true,
                    "appended system prompt carries the plan instruction")
        try require(!plan.sawApproval, "no approval card in plan")
        let decisions = try agentModesLines(c.logs.appendingPathComponent("claude-decisions.jsonl"))
        try require(decisions.last?["tool"] as? String == "Edit" && decisions.last?["behavior"] as? String == "deny", "Edit denied: \(decisions)")
    }

    static func agentModesClaudeReview(_ c: AgentModesContext) async throws {
        let before = try agentModesLines(c.logs.appendingPathComponent("claude-decisions.jsonl")).count
        let prompt = "auth 코드 리뷰 ASK:Write,Bash"
        let review = try await agentModesRunClaude(c, prompt: prompt, mode: "review")
        try require(review.record.status == .completed && review.record.agentMode == .review, "review run completes: \(review.record.error ?? "")")
        try require(agentModesValue(review.arguments, after: "--tools") == "Read,Glob,Grep,TodoWrite", "review tool list")
        try require(agentModesValue(review.arguments, after: "--append-system-prompt")?.contains(AgentMode.review.instruction(for: .claude)!) == true,
                    "appended system prompt carries the Claude review instruction")
        let decisions = Array(try agentModesLines(c.logs.appendingPathComponent("claude-decisions.jsonl")).dropFirst(before))
        try require(decisions.map { $0["tool"] as? String } == ["Write", "Bash"] && decisions.allSatisfy { $0["behavior"] as? String == "deny" },
                    "Write and Bash denied: \(decisions)")
        try require(!review.sawApproval, "no approval card in review")
        let prompts = try agentModesLines(c.logs.appendingPathComponent("claude-prompts.jsonl"))
        try require(prompts.last?["prompt"] as? String == prompt, "the prompt is the user's text with nothing added")
    }

    static func agentModesClaudeBuild(_ c: AgentModesContext) async throws {
        for mode in ["build", nil] as [String?] {
            let run = try await agentModesRunClaude(c, prompt: "README 고쳐", mode: mode)
            try require(run.record.agentMode == nil, "build is stored as nil")
            try require(agentModesNormalizedArguments(run.arguments) == agentModesBaseClaudeArguments,
                        "build arguments equal the launch base (\(mode ?? "no mode")): \(run.arguments)")
        }
    }

    static func agentModesValidation(_ c: AgentModesContext) async throws {
        try await agentModesExpectInvalid { _ = try await agentModesSubmitCodex(c, prompt: "turbo", mode: "turbo") }
        var conversation = TaskRequest(kind: .conversation, prompt: "오늘 날씨", target: "Darvis")
        conversation.agentMode = "plan"
        try await agentModesExpectInvalid { _ = try await c.host.submit(conversation) }
        var agentConversation = TaskRequest(kind: .claude, prompt: "오늘 날씨 물어봐", target: "Claude Code")
        agentConversation.agentConversation = true
        agentConversation.codexPrompt = .init(original: agentConversation.prompt, text: agentConversation.prompt)
        agentConversation.agentMode = "plan"
        try await agentModesExpectInvalid { _ = try await c.host.submit(agentConversation) }

        let parent = try await agentModesRunCodex(c, prompt: "계획만", mode: "plan")
        do {
            _ = try await agentModesSubmitCodex(c, prompt: "이제 만들어", mode: "build", parent: parent.id)
            throw CheckError.failed("a build follow-up of a plan task was accepted")
        } catch DarvisError.unsupported(let message) {
            try require(message == "다른 모드는 새 대화로 보내기", "refusal names the fix: \(message)")
        }
        let followID = try await agentModesSubmitCodex(c, prompt: "이어서 계획", mode: nil, parent: parent.id)
        let follow = try await agentModesFinish(c, followID)
        try require(follow.agentMode == .plan && follow.parentTaskID == parent.id && follow.threadID == parent.threadID,
                    "an older client's follow-up of a plan task stays plan")
        let params = try agentModesLastThread(c)
        try agentModesRequireReadOnly(params.params, instruction: AgentMode.plan.instruction(for: .codex)!, method: params.method, expected: "thread/resume")
    }

    static func agentModesStore(_ c: AgentModesContext) async throws {
        let store = try TaskStore(directory: c.root.appendingPathComponent("store-am9"))
        func request(_ mode: String?, id: UUID) -> TaskRequest {
            var request = TaskRequest(requestID: id, kind: .codex, prompt: "리뷰", target: "Codex", projectPath: c.project.path)
            request.agentMode = mode
            return request
        }
        let plan = try await store.submit(request("plan", id: UUID()))
        try require(plan.agentMode == .plan, "plan stored")
        let build = try await store.submit(request("build", id: UUID()))
        try require(build.agentMode == nil, "build stored as nil")
        let replayID = UUID()
        let first = try await store.submit(request("plan", id: replayID))
        do { _ = try await store.submit(request("review", id: replayID)); throw CheckError.failed("changed mode replay accepted") }
        catch DarvisError.replayConflict {}
        try require(try await store.submit(request("plan", id: replayID)).id == first.id, "same replay is the same record")
        let neutralID = UUID()
        let none = try await store.submit(request(nil, id: neutralID))
        try require(try await store.submit(request("build", id: neutralID)).id == none.id, "nil and build are the same on replay")
        do { _ = try await store.submit(request("turbo", id: replayID)); throw CheckError.failed("invalid mode replay accepted") }
        catch DarvisError.invalidRequest {}
        let restored = try TaskStore(directory: c.root.appendingPathComponent("store-am9"))
        try require(await restored.get(plan.id)?.agentMode == .plan, "mode survives a restart")
    }

    static func agentModesFollowUps(_ c: AgentModesContext) async throws {
        let parent = try await agentModesRunCodex(c, prompt: "로그인 계획", mode: "plan")
        try require(AgentMode.continues(.plan, parent: parent.agentMode) && !AgentMode.continues(.build, parent: parent.agentMode),
                    "the sheet continues only in the parent's mode")
        let sameID = try await agentModesSubmitCodex(c, prompt: "계획 더 자세히", mode: "plan", parent: parent.id)
        let same = try await agentModesFinish(c, sameID)
        try require(same.parentTaskID == parent.id && same.threadID == parent.threadID, "same-mode follow-up resumes the parent thread")
        let resumed = try agentModesLastThread(c)
        try agentModesRequireReadOnly(resumed.params, instruction: AgentMode.plan.instruction(for: .codex)!, method: resumed.method, expected: "thread/resume")
        let other = try await agentModesRunCodex(c, prompt: "이제 만들어", mode: AgentMode.continues(.build, parent: same.agentMode) ? "build" : nil)
        try require(other.parentTaskID == nil && other.threadID != same.threadID, "a 만들기 follow-up is a new task")
        let started = try agentModesLastThread(c)
        try require(started.method == "thread/start"
                    && NSDictionary(dictionary: agentModesNormalized(started.params, project: c.project)).isEqual(to: agentModesBaseCodexParams),
                    "the new task starts with today's params: \(started.params)")

        let review = try await agentModesRunClaude(c, prompt: "auth 리뷰", mode: "review")
        try require(review.record.agentMode == .review && !AgentMode.continues(.build, parent: review.record.agentMode), "Claude review parent")
        let next = try await agentModesRunClaude(c, prompt: "고쳐", mode: nil)
        try require(next.record.parentTaskID == nil && agentModesValue(next.arguments, after: "--session-id") != nil
                    && !next.arguments.contains("--resume") && agentModesValue(next.arguments, after: "--tools") == "Read,Glob,Grep,Edit,Write,Bash,TodoWrite",
                    "a Claude 만들기 follow-up of a review starts a new session: \(next.arguments)")
    }

    static func agentModesFollowUpRPC(_ c: AgentModesContext) async throws {
        let parent = try await agentModesRunCodex(c, prompt: "결제 계획", mode: "plan")
        let child = try await agentModesFinish(c, try await c.host.followUp(parent.id, text: "더 자세히", requestID: UUID()).id)
        try require(child.parentTaskID == parent.id && child.threadID == parent.threadID, "the follow-up resumes the parent thread")
        try require(child.agentMode == .plan, "the follow-up keeps the parent's mode, got \(String(describing: child.agentMode))")
        let resumed = try agentModesLastThread(c)
        try agentModesRequireReadOnly(resumed.params, instruction: AgentMode.plan.instruction(for: .codex)!, method: resumed.method, expected: "thread/resume")
    }

    static func agentModesSubmitCodex(_ c: AgentModesContext, prompt: String, mode: String?, parent: UUID? = nil) async throws -> UUID {
        var request = TaskRequest(kind: .codex, prompt: prompt, target: "Codex", projectPath: c.project.path, parentTaskID: parent)
        request.codexPrompt = .init(original: prompt, text: prompt)
        request.agentMode = mode
        return try await c.host.submitCodex(request).id
    }

    static func agentModesFinish(_ c: AgentModesContext, _ id: UUID) async throws -> TaskRecord {
        let record = try await inputRecord(c.store, id: id) { $0.status.isTerminal }
        guard record.status == .completed else { throw CheckError.failed("task ended \(record.status.rawValue): \(record.error ?? "")") }
        return record
    }

    static func agentModesRunCodex(_ c: AgentModesContext, prompt: String, mode: String?, parent: UUID? = nil) async throws -> TaskRecord {
        try await agentModesFinish(c, try await agentModesSubmitCodex(c, prompt: prompt, mode: mode, parent: parent))
    }

    static func agentModesRunClaude(_ c: AgentModesContext, prompt: String, mode: String?, parent: UUID? = nil) async throws
        -> (record: TaskRecord, arguments: [String], sawApproval: Bool) {
        var request = TaskRequest(kind: .claude, prompt: prompt, target: "Claude Code", projectPath: c.project.path, parentTaskID: parent)
        request.codexPrompt = .init(original: prompt, text: prompt)
        request.agentMode = mode
        let task = try await c.host.submit(request)
        var sawApproval = false
        for _ in 0..<1000 {
            guard let current = await c.store.get(task.id) else { throw CheckError.failed("missing Claude task") }
            if current.pendingApproval != nil || current.status == .awaitingApproval { sawApproval = true }
            if current.status.isTerminal {
                let runs = try agentModesLines(c.logs.appendingPathComponent("claude-args.jsonl"))
                guard let arguments = runs.last?["args"] as? [String] else { throw CheckError.failed("fake claude logged no arguments") }
                return (current, arguments, sawApproval)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("Claude task timed out")
    }

    static func agentModesLines(_ file: URL) throws -> [[String: Any]] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] } // pattern-ok:
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
            guard let value = try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] else { throw CheckError.failed("bad log line") }
            return value
        }
    }

    static func agentModesLastThread(_ c: AgentModesContext) throws -> (method: String, params: [String: Any]) {
        guard let last = try agentModesLines(c.logs.appendingPathComponent("codex-threads.jsonl")).last,
              let method = last["method"] as? String, let params = last["params"] as? [String: Any] else {
            throw CheckError.failed("fake codex logged no thread call")
        }
        return (method, params)
    }

    static func agentModesRequireReadOnly(_ params: [String: Any], instruction: String, method: String, expected: String) throws {
        try require(method == expected, "\(expected) expected, got \(method)")
        try require(params["permissions"] as? String == "darvis" && params["sandbox"] == nil && params["approvalPolicy"] as? String == "never", "read-only profile and never: \(params)")
        let servers = ((params["config"] as? [String: Any])?["mcp_servers"] as? [String: Any]) ?? [:]
        try require(Set(servers.keys) == ["alpha", "beta"]
                    && servers.values.allSatisfy { NSDictionary(dictionary: $0 as? [String: Any] ?? [:]).isEqual(to: ["enabled": false]) },
                    "every MCP server disabled: \(servers)")
        let developer = params["developerInstructions"] as? String ?? ""
        try require(developer == agentModesBaseNarration + "\n\n" + instruction, "developer instructions carry the mode: \(developer)")
    }

    static func agentModesNormalized(_ params: [String: Any], project: URL) -> [String: Any] {
        var params = params
        if let cwd = params["cwd"] as? String, cwd == project.path { params["cwd"] = "<project>" }
        params.removeValue(forKey: "threadId")
        return params
    }

    static func agentModesNormalizedArguments(_ arguments: [String]) -> [String] {
        var arguments = arguments
        for flag in ["--session-id", "--resume"] {
            if let index = arguments.firstIndex(of: flag), index + 1 < arguments.count { arguments[index + 1] = "<session>" }
        }
        return arguments
    }

    static func agentModesValue(_ arguments: [String], after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static func agentModesWithout(_ arguments: [String]) -> [String] {
        var arguments = agentModesNormalizedArguments(arguments)
        for flag in ["--tools", "--append-system-prompt"] {
            if let index = arguments.firstIndex(of: flag), index + 1 < arguments.count { arguments[index + 1] = "<blank>" }
        }
        return arguments
    }

    static func agentModesExpectInvalid(_ action: () async throws -> Void) async throws {
        do { try await action(); throw CheckError.failed("invalid mode request accepted") }
        catch DarvisError.invalidRequest {}
    }

    static var agentModesCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid,time
logs=os.environ['DARVIS_AGENT_MODES_LOG']
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
def log(name,value):
 with open(os.path.join(logs,name),'a') as f:f.write(json.dumps(value,ensure_ascii=False)+'\n')
thread=''
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{'mcp_servers':{'alpha':{'command':'alpha-mcp'},'beta':{'url':'http://127.0.0.1:9/mcp'}}}}})
 elif method in ['thread/start','thread/resume']:
  log('codex-threads.jsonl',{'method':method,'params':p})
  thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn}
  if 'APPROVALS' in text:
   emit({'id':900,'method':'item/commandExecution/requestApproval','params':dict(params,itemId='cmd-1',command='touch changed.txt',cwd=os.getcwd(),availableDecisions=['accept','decline'])})
   emit({'id':901,'method':'item/fileChange/requestApproval','params':dict(params,itemId='file-1',reason='edit README.md')})
   seen=set()
   while len(seen)<2:
    reply=json.loads(sys.stdin.readline())
    if reply.get('id') in [900,901]:seen.add(reply['id']);log('codex-approvals.jsonl',reply)
   while not os.path.exists(os.path.join(logs,'release')):time.sleep(0.02)
  final='계획: README.md를 읽고 정리합니다.'
  emit({'method':'item/agentMessage/delta','params':dict(params,delta=final)})
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }

    static var agentModesClaudeFixture: String { #"""
#!/usr/bin/env python3
import json,os,sys
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
args=sys.argv[1:]
def log(name,value):
 with open(os.path.join(logs,name),'a') as f:f.write(json.dumps(value,ensure_ascii=False)+'\n')
def emit(value):print(json.dumps(value,ensure_ascii=False),flush=True)
log('claude-args.jsonl',{'args':args})
session=args[args.index('--session-id')+1] if '--session-id' in args else args[args.index('--resume')+1]
tools=args[args.index('--tools')+1].split(',')
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
prompt=json.loads(sys.stdin.readline())['message']['content']
log('claude-prompts.jsonl',{'prompt':prompt})
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':tools,'mcp_servers':[],'permissionMode':'default'})
asks=prompt.split('ASK:')[1].split(',') if 'ASK:' in prompt else []
for index,tool in enumerate(asks):
 data={'command':'touch changed.txt'} if tool=='Bash' else {'file_path':os.path.join(os.getcwd(),'README.md'),'content':'changed','old_string':'a','new_string':'b'}
 emit({'type':'control_request','request_id':'permission-%d'%index,'request':{'subtype':'can_use_tool','tool_name':tool,'input':data}})
 response=json.loads(sys.stdin.readline())['response']
 log('claude-decisions.jsonl',{'tool':tool,'behavior':response['response']['behavior']})
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'README.md를 읽었어요.'}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'README.md를 읽었어요.','permission_denials':[]})
"""# }
}
