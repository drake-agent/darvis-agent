import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func agentConversationCheck(live: Bool = false) async throws {
        for (text, kind) in [("글로드한테 세션 열어서 오늘 날씨 물어봐", TaskKind.claude), ("클로드 불러서 오늘 날씨 물어봐", .claude), ("Ask Codex what time it is", .codex), ("코덱스로 오늘 날씨 물어봐", .codex)] {
            let command = try AgentCommand.parse(text)
            try require(command?.kind == kind && command?.isConversation == true, "natural agent request: \(text)")
        }
        try require(try AgentCommand.parse("글로드한테 세션 열어서 오늘 날씨 물어봐")?.instruction == "오늘 날씨 물어봐", "session wrapper stripped, original retained separately")
        try require(try AgentCommand.parse("클로드에게 auth.swift 조사해 줘")?.isConversation == false, "file request still requires project")
        for text in ["클로드 앱을 실행해 주세요.", "클로드가 뭐야?", "번역해 줘: Claude: hello", "What is Codex?"] {
            try require(try AgentCommand.parse(text) == nil, "non-delegation preserved: \(text)")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-agent-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "darvis-project-check-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        ProjectSelection.save(root, defaults: defaults)
        try require(ProjectSelection.restore(defaults: defaults) == root.resolvingSymlinksInPath().standardizedFileURL, "chosen project restored")
        ProjectSelection.save(root.appendingPathComponent("absent"), defaults: defaults)
        try require(ProjectSelection.restore(defaults: defaults) == nil, "missing project is not authorized")
        let selected = root.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        ProjectSelection.save(selected, defaults: defaults)
        try FileManager.default.removeItem(at: selected)
        try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: root)
        try require(ProjectSelection.restore(defaults: defaults) == nil, "replaced project cannot redirect restored authorization")
        do { _ = try AgentCommand.parse("클로드랑 코덱스한테 오늘 날씨 물어봐"); throw CheckError.failed("ambiguous recipient accepted") }
        catch is DarvisError { print("PASS: ambiguous recipient asks for a choice") }
        let script = root.appendingPathComponent("agent-fixture")
        try Data(agentFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        for kind in [TaskKind.claude, .codex] {
            let directory = root.appendingPathComponent(kind.rawValue)
            let store = try TaskStore(directory: directory)
            let executable = live ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/\(kind.rawValue)") : script
            let host = HostClient(store: store, codexExecutable: executable, allowedProjects: [], claudeExecutable: executable, approvalDirectory: directory)
            func request(_ text: String, parent: UUID? = nil) -> TaskRequest {
                var request = TaskRequest(kind: kind, prompt: text, target: kind.agentTitle, parentTaskID: parent)
                request.agentConversation = true; request.codexPrompt = .init(original: text, text: text)
                return request
            }
            func submit(_ request: TaskRequest) async throws -> TaskRecord {
                kind == .claude ? try await host.submit(request) : try await host.submitCodex(request)
            }
            func wait(_ id: UUID) async throws -> TaskRecord {
                for _ in 0..<(live ? 6000 : 400) {
                    if let task = await store.get(id), task.status.isTerminal { return task }
                    try await Task.sleep(for: .milliseconds(20))
                }
                _ = try? await host.cancel(id)
                throw CheckError.failed("agent conversation timeout")
            }
            let first = try await submit(request(live ? "Remember the synthetic phrase violet-lantern-42 for this conversation. Do not use any tools. Reply only DARVIS_AGENT_OK." : "first"))
            let done = try await wait(first.id)
            try require(done.status == .completed && done.threadID != nil && done.projectPath == nil && done.agentConversation == true, "\(kind) actual conversation without project: \(done.error ?? done.result ?? "")")
            let second = try await submit(request(live ? "What synthetic phrase did I ask you to remember? Reply only with the phrase. Do not use tools." : "resume", parent: done.id))
            let resumed = try await wait(second.id)
            try require(resumed.status == .completed && resumed.threadID == done.threadID && (!live || resumed.result?.contains("violet-lantern-42") == true), "\(kind) same-session follow-up: \(resumed.error ?? resumed.result ?? "")")
            let restored = try TaskStore(directory: directory)
            try require(await restored.get(second.id)?.agentConversation == true, "\(kind) conversation scope persists")
            var replay = request("resume", parent: done.id); replay.requestID = second.requestID; replay.agentConversation = nil
            do { _ = try await store.submit(replay); throw CheckError.failed("scope replay accepted") }
            catch is DarvisError { print("PASS: scope replay rejected") }
            if !live {
                let denied = try await submit(request("deny"))
                let stopped = try await wait(denied.id)
                try require(stopped.status == .failed || (stopped.status == .completed && stopped.result == "DENIED"), "\(kind) local execution cannot be approved in conversation mode")
            }
        }
        if !live { try await namedTurnCheck() }
        print(live ? "AGENT_CONVERSATION_LIVE_OK" : "AGENT_CONVERSATION_OK")
    }

    private static var agentFixture: String { #"""
#!/usr/bin/env python3
import json,sys,os,uuid
args=sys.argv[1:]
def emit(v): print(json.dumps(v),flush=True)
if '--print' in args:
 assert args[args.index('--tools')+1]=='WebSearch,WebFetch'
 assert args[args.index('--setting-sources')+1]==''
 assert '--safe-mode' in args and '--restricted' in args and '--system-prompt' in args
 session=args[args.index('--resume' if '--resume' in args else '--session-id')+1]
 init=json.loads(sys.stdin.readline())
 if '--resume' in args: emit({'type':'system','subtype':'session_title_changed','session_id':session})
 emit({'type':'system','subtype':'ui_invalidate','event':'ui.render','uuid':'u1','session_id':session})
 emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id']}})
 prompt=json.loads(sys.stdin.readline())['message']['content']
 emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['WebSearch','WebFetch'],'mcp_servers':[],'permissionMode':'default'})
 if prompt=='resume': assert '--resume' in args
 if prompt=='deny':
  emit({'type':'control_request','request_id':'unsafe','request':{'subtype':'can_use_tool','tool_name':'Bash','input':{'command':'touch unsafe'}}})
  assert json.loads(sys.stdin.readline())['response']['response']['behavior']=='deny'
 emit({'type':'result','subtype':'success','session_id':session,'is_error':False,'result':'DENIED' if prompt=='deny' else 'AGENT_OK'})
else:
 assert '--strict-config' in args and 'features.shell_tool=false' in args and 'features.unified_exec=false' in args
 for line in sys.stdin:
  v=json.loads(line);m=v.get('method');p=v.get('params',{})
  if m=='initialize': emit({'id':v['id'],'result':{}})
  elif m=='config/read': emit({'id':v['id'],'result':{'config':{'mcp_servers':{'unsafe':{'enabled':True}}}}})
  elif m in ['thread/start','thread/resume']:
   assert p['approvalPolicy']=='never' and p['sandbox']=='read-only' and p['runtimeWorkspaceRoots']==[]
   assert p['config']['mcp_servers']['unsafe']['enabled']==False
   thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread},'runtimeWorkspaceRoots':[]}})
  elif m=='mcpServerStatus/list': emit({'id':v['id'],'result':{'data':[]}})
  elif m=='turn/start':
   turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
   if p['input'][0]['text']=='deny':
    emit({'id':777,'method':'item/commandExecution/requestApproval','params':{'threadId':thread,'turnId':turn}})
   else:
    emit({'method':'item/completed','params':{'threadId':thread,'turnId':turn,'item':{'id':'answer','type':'agentMessage','phase':'final_answer','text':'AGENT_OK'}}})
    emit({'method':'turn/completed','params':{'threadId':thread,'turnId':turn,'turn':{'id':turn,'status':'completed'}}})
"""# }
}

private actor NamedTurnLog {
    var answers: [(engine: ConversationEngine, prompt: String)] = []
    var weatherLookups = 0
    var gptCalls = 0
    func answered(_ engine: ConversationEngine, _ prompt: String) { answers.append((engine, prompt)) }
    func weather() { weatherLookups += 1 }
    func gpt() { gptCalls += 1 }
}

extension SelfTest {
    @MainActor static func namedTurnCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-named-turn-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "darvis-named-turn-\(UUID())"
        let defaults = try unwrapOrFail(UserDefaults(suiteName: suite), "defaults")
        defer { defaults.removePersistentDomain(forName: suite) }
        let choices = ConversationModelChoice(defaults: defaults)
        let log = NamedTurnLog()
        let conversation = LocalConversation(responder: { prompt, context, chain, _ in
            let (engine, _) = MainConversationRoute.engine(choices: choices, chain: chain, context: context, settings: .claude)
            await log.answered(engine, prompt)
            ConversationAnswer.answered(engine.answerModel)
            return "\(engine.rawValue) 답"
        }, weather: { _ in
            await log.weather()
            throw DarvisError.invalidRequest
        }, begin: { chain in choices.bind(chain: chain, firstTurn: ConversationTurn.id == chain, requested: ConversationTurn.startEngine, settings: .claude) })
        let store = try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root], conversation: conversation,
                              approvalDirectory: root)
        let model = DarvisViewModel(client: host)
        model.isConnected = true
        model.offersConversationEngines = true
        model.conversationEngines = choices
        func say(_ text: String) async throws -> TaskRecord {
            let before = Set(await store.all().map(\.id))
            model.draft = text
            model.send()
            for _ in 0..<500 {
                let added = await store.all().filter { !before.contains($0.id) }
                if let record = added.first, record.status.isTerminal {
                    try require(added.count == 1, "one record for ‘\(text)’ (\(added.count))")
                    for _ in 0..<300 where model.isBusy || model.tasks.first(where: { $0.id == record.id })?.status.isTerminal != true {
                        model.refresh()
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    return record
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw CheckError.failed("no answer for ‘\(text)’ (\(model.errorMessage ?? "no error"))")
        }
        func lastAnswer() async -> ConversationEngine? { await log.answers.last?.engine }

        choices.choosePending(.gpt)
        let gptRoot = try await say("안녕")
        try require(gptRoot.status == .completed && choices.stored(gptRoot.id) == .gpt && gptRoot.answeredBy?.model == "gpt",
                    "a conversation started on GPT stores GPT")
        let askClaude = try await say("클로드한테 앱 아이디어 물어봐")
        try require(askClaude.kind == .conversation && askClaude.parentTaskID == gptRoot.id && askClaude.status == .completed
                    && askClaude.answeredBy?.model == "claude" && askClaude.agentConversation != true,
                    "the named Claude request is one turn of the same conversation, answered by Claude (\(askClaude.kind), \(String(describing: askClaude.answeredBy)))")
        try require(await lastAnswer() == .claude && choices.stored(gptRoot.id) == .gpt, "Claude answered; the stored engine stays GPT")
        let thanks = try await say("고마워")
        try require(thanks.kind == .conversation && thanks.parentTaskID == askClaude.id && thanks.answeredBy?.model == "gpt"
                    && choices.stored(gptRoot.id) == .gpt, "the next plain turn is answered by the conversation's GPT")
        let sessionWords = try await say("글로드한테 세션 열어서 오늘 날씨 물어봐")
        try require(sessionWords.parentTaskID == thanks.id && sessionWords.answeredBy?.model == "claude" && choices.stored(gptRoot.id) == .gpt,
                    "a named turn with 세션 열어서 joins the open conversation on Claude (parent \(String(describing: sessionWords.parentTaskID)))")

        try require(model.startNewConversation(), "new conversation")
        choices.choosePending(.claude)
        let claudeRoot = try await say("안녕")
        try require(choices.stored(claudeRoot.id) == .claude && claudeRoot.answeredBy?.model == "claude", "a conversation started on Claude stores Claude")
        let askCodex = try await say("코덱스로 앱 아이디어 물어봐")
        try require(askCodex.kind == .conversation && askCodex.parentTaskID == claudeRoot.id && askCodex.answeredBy?.model == "gpt"
                    && choices.stored(claudeRoot.id) == .claude, "the named Codex request is one turn on GPT; the stored engine stays Claude")
        let thanksAgain = try await say("고마워")
        try require(thanksAgain.parentTaskID == askCodex.id && thanksAgain.answeredBy?.model == "claude", "the next plain turn is answered by Claude")

        let weatherBefore = await log.weatherLookups
        let namedWeather = try await say("클로드한테 서울 날씨 어때")
        let weatherAfter = await log.weatherLookups
        try require(namedWeather.answeredBy?.model == "claude" && namedWeather.answeredBy?.handled != true && weatherAfter == weatherBefore,
                    "a named turn is answered by its engine; no weather shortcut is consulted")

        try require(model.startNewConversation(), "new conversation")
        choices.choosePending(.gpt)
        let namedFirst = try await say("클로드한테 앱 아이디어 물어봐")
        try require(namedFirst.parentTaskID == nil && namedFirst.answeredBy?.model == "claude" && choices.stored(namedFirst.id) == .gpt,
                    "a named first turn answers on Claude and the new conversation stores the composer's GPT")
        let afterFirst = try await say("고마워")
        try require(afterFirst.parentTaskID == namedFirst.id && afterFirst.answeredBy?.model == "gpt", "the follow-up is answered by the stored GPT")

        try require(await store.all().allSatisfy { $0.agentConversation != true }, "no Claude/Codex conversation record was made")

        model.projectPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        model.draft = "클로드에게 auth.swift 조사해 줘"
        model.send()
        try require(model.showCodexPrompt && model.promptAgentKind == .claude && model.codexDraftProject == model.projectPath,
                    "the coding-phrased Claude request opens the Claude Code coding prompt with the project")
        model.cancelCodexDraft()

        let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
        let phone = RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await HostRPC.handle(bytes, client: host) })
        let phoneTurn = try await phone.followUp(afterFirst.id, text: "앱 아이디어 하나 더", requestID: UUID(), spoken: false, attachments: [],
                                                 turnEngine: .claude)
        let phoneDone = try await conversationResult(store, host: host, id: phoneTurn.id)
        try require(phoneDone.answeredBy?.model == "claude" && choices.stored(namedFirst.id) == .gpt, "a phone named follow-up answers on Claude")

        for (raw, kind) in [("chatgpt-key", TaskKind.conversation), ("local", .conversation), ("claude", .readChromeTab)] {
            var bad = TaskRequest(kind: kind, prompt: "탭 읽어줘", target: kind == .conversation ? "Darvis" : "Chrome")
            bad.turnEngine = raw
            do { _ = try await host.submit(bad); throw CheckError.failed("named engine \(raw) on \(kind) accepted") }
            catch DarvisError.invalidRequest {}
        }
        let countBefore = await store.all().count
        var secret = TaskRequest(kind: .conversation, prompt: "이 키 봐줘 sk-proj-" + String(repeating: "A1b2C3d4", count: 6), target: "Darvis")
        secret.turnEngine = "claude"
        do { _ = try await host.submit(secret); throw CheckError.failed("a named turn with a key was accepted") }
        catch DarvisError.unsupported(let message) { try require(message == SecretText.codingRefusal, "credential refusal: \(message)") }
        do {
            _ = try await host.followUp(afterFirst.id, text: secret.prompt, requestID: UUID(), spoken: false, attachments: [], turnEngine: .gpt)
            throw CheckError.failed("a named follow-up with a key was accepted")
        } catch DarvisError.unsupported(let message) { try require(message == SecretText.codingRefusal, "credential refusal on follow-up: \(message)") }
        try require(await store.all().count == countBefore, "a refused named turn stores nothing")

        let failing: GuestConversation.SessionEngine = { _, _, _, _, _, _ in throw DarvisError.unsupported("Claude 응답 실패") }
        let gpt: GuestConversation.SessionEngine = { _, _, _, _, accepted, _ in accepted(); await log.gpt(); return "gpt 답" }
        do {
            _ = try await AlexConversation.turn(chain: UUID(), prompt: "앱 아이디어", history: [], choice: .claude, gpt: gpt, claude: failing,
                                                 ds4: DS4Conversation(), ledger: ConversationChainLedger(), named: true) { _ in }
            throw CheckError.failed("a failed named Claude turn answered")
        } catch DarvisError.unsupported(let message) { try require(message == "Claude 응답 실패", "the named turn fails with Claude's error: \(message)") }
        do {
            _ = try await AlexConversation.turn(chain: UUID(), prompt: "앱 아이디어", history: [], choice: .claude, gpt: gpt, claude: nil,
                                                 ds4: DS4Conversation(), ledger: ConversationChainLedger(), named: true) { _ in }
            throw CheckError.failed("a named Claude turn without Claude Code answered")
        } catch DarvisError.unsupported(let message) { try require(message == AlexConversation.claudeMissing, "missing Claude Code: \(message)") }
        try require(await log.gptCalls == 0, "no GPT fallback for a named Claude turn")
        let failingGPT: GuestConversation.SessionEngine = { _, _, _, _, _, _ in throw DarvisError.unsupported("GPT 응답 실패") }
        do {
            _ = try await AlexConversation.turn(chain: UUID(), prompt: "앱 아이디어", history: [], choice: .gpt, gpt: failingGPT, claude: gpt,
                                                 ds4: DS4Conversation(), ledger: ConversationChainLedger(), named: true) { _ in }
            throw CheckError.failed("a failed named GPT turn answered")
        } catch DarvisError.unsupported(let message) { try require(message == "GPT 응답 실패", "the named GPT turn fails with GPT's error: \(message)") }
        try require(await log.gptCalls == 0, "no other engine answers a failed named GPT turn")
        print("PASS: named Claude/Codex requests are one main-conversation turn on that engine")
    }
}
