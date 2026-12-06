import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func approvalScopeCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-approval-scope-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let cases: [(String, (URL) async throws -> Void)] = [
            ("AS-1", approvalScopeBuildInputs), ("AS-2", approvalScopeCutDiff),
            ("AS-3", approvalScopeCodexReads), ("AS-4", approvalScopeClaudeShell)
        ]
        var failed = 0
        for (name, run) in cases {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            do { try await run(folder); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
        }
        print("APPROVAL-SCOPE-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("approval-scope: \(failed) failed") }
    }

    static func approvalScopeBuildInputs(_ root: URL) async throws {
        let project = root.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let rules = try ApprovalRules(directory: root.appendingPathComponent("rules"))
        let harmless = CodexApprovalRequest(kind: .fileChange, files: [.init(path: project.path + "/Sources/a.swift", operation: "update", diff: "+x")])
        try await rules.add(harmless, project: project.path)
        func card(_ relative: String, move: String? = nil) -> CodexApprovalRequest {
            let file: CodexFileChange = move.map { .init(path: project.path + "/notes.txt", operation: "move", diff: "+run()",
                                                         movePath: project.path + "/" + $0) }
                ?? .init(path: project.path + "/" + relative, operation: "update", diff: "+run()")
            return .init(kind: .fileChange, files: [file])
        }
        let buildInputs = ["Package.swift", "sub/Package@swift-5.9.swift", "Package.resolved", "Makefile", "tools/rules.mk",
                           "CMakeLists.txt", "package.json", "web/package-lock.json", ".npmrc", ".vscode/tasks.json",
                           ".husky/pre-commit", ".githooks/pre-push", ".pre-commit-config.yaml", ".cursorrules", "vite.config.ts",
                           ".eslintrc.cjs", "conftest.py", "pyproject.toml", "setup.py", "Cargo.toml", "build.rs", ".cargo/config.toml",
                           "App.xcodeproj/project.pbxproj", "App.xcodeproj/xcshareddata/xcschemes/App.xcscheme", "Config/Base.xcconfig",
                           ".github/workflows/ci.yml", "justfile", "Gemfile", "build.gradle.kts", "MAKEFILE", "scripts/build-mac.sh", "tools/release.bash", "bin/dev"]
        for path in buildInputs {
            let request = card(path)
            let ruled = await rules.matches(request, project: project.path)
            let granted = StandingApproval.answer(for: request, ruleMatches: ruled, standingRulesOff: false, taskGrant: true)
            try approvalScopeExpect(!ruled, "the project rule covers a change of \(path)")
            try approvalScopeExpect(granted == .ask, "the run's grant answers a change of \(path) by itself (\(granted))")
            try approvalScopeExpect(!request.offersStandingDecisions(conversation: false), "the card for \(path) offers 항상 허용")
        }
        let moved = card("x", move: "Makefile")
        try approvalScopeExpect(!(await rules.matches(moved, project: project.path)), "the rule covers a move onto Makefile")
        for path in ["Sources/App/main.swift", "README.md", "docs/build.md", "src/makefile-notes.txt", "Packages.swift.txt"] {
            let request = card(path)
            try approvalScopeExpect(await rules.matches(request, project: project.path), "the project rule no longer covers \(path)")
            try approvalScopeExpect(StandingApproval.answer(for: request, ruleMatches: false, standingRulesOff: false, taskGrant: true) == .taskGrant,
                        "the run's grant no longer covers \(path)")
            try approvalScopeExpect(request.offersStandingDecisions(conversation: false), "the card for \(path) lost its standing decisions")
        }
    }

    static func approvalScopeCutDiff(_ root: URL) async throws {
        let side = try approvalScopeHost(root)
        let task = try await side.host.submit(.init(kind: .codex, prompt: "BIG-PATCH", projectPath: side.project.path))
        let card = try await approvalScopeCard(side.store, task.id)
        try approvalScopeExpect(card.kind == .fileChange && card.files.first?.diff.hasSuffix(CodexFileChange.truncationMark) == true,
                    "the card's diff is cut (\(card.files.first?.diff.suffix(20) ?? "none"))")
        try approvalScopeExpect(!card.offersStandingDecisions(conversation: false), "a cut diff offers 항상 허용 / 이 작업 동안 허용")
        let rules = try ApprovalRules(directory: root.appendingPathComponent("rules"))
        try await rules.add(.init(kind: .fileChange, files: [.init(path: side.project.path + "/a.txt", operation: "update", diff: "+a")]),
                            project: side.project.path)
        try approvalScopeExpect(!(await rules.matches(card, project: side.project.path)), "the project rule covers a cut diff")
        try approvalScopeExpect(StandingApproval.answer(for: card, ruleMatches: false, standingRulesOff: false, taskGrant: true) == .ask,
                    "the run's grant covers a cut diff")
        for decision in [CodexApprovalDecision.accept, .acceptForSession, .acceptAlways] {
            do {
                _ = try await side.host.decideApproval(task.id, submission: .init(approval: card, decision: decision))
                throw CheckError.failed("the host sent \(decision.rawValue) on a cut diff")
            } catch DarvisError.unsupported, DarvisError.invalidRequest {}
            try approvalScopeExpect(await side.store.get(task.id)?.pendingApproval?.id == card.id, "the card is gone after a refused \(decision.rawValue)")
        }
        _ = try await side.host.decideApproval(task.id, submission: .init(approval: card, decision: .decline))
        let final = try await approvalScopeFinished(side.store, task.id)
        let replies = (try? String(contentsOf: side.project.appendingPathComponent("replies.jsonl"), encoding: .utf8)) ?? ""
        try approvalScopeExpect(final.approvalHistory?.last?.submission.decision == .decline && replies.contains("\"decline\"")
                    && !replies.contains("\"accept\""), "only the decline reached Codex: \(replies)")
    }

    static func approvalScopeCodexReads(_ root: URL) async throws {
        let side = try approvalScopeHost(root)
        let previousHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        setenv("CODEX_HOME", "codex-home-rel", 1)
        let task: TaskRecord
        do { task = try await side.host.submit(.init(kind: .codex, prompt: "PLAIN", projectPath: side.project.path)) }
        catch { if let previousHome { setenv("CODEX_HOME", previousHome, 1) } else { unsetenv("CODEX_HOME") }; throw error }
        let done = try await approvalScopeFinished(side.store, task.id)
        if let previousHome { setenv("CODEX_HOME", previousHome, 1) } else { unsetenv("CODEX_HOME") }
        try approvalScopeExpect(done.status == .completed, "the plain run completes (\(done.status.rawValue) \(done.error ?? ""))")
        let args = try approvalScopeLog(side.project.appendingPathComponent("args.jsonl")).last?["args"] as? [String] ?? []
        let overrides = args.enumerated().filter { $0.offset > 0 && args[$0.offset - 1] == "-c" }.map(\.element)
        let profile = overrides.first { $0.hasPrefix("permissions.darvis=") } ?? ""
        try approvalScopeExpect(args.first == "app-server" && overrides.contains("default_permissions=\"darvis\""), "no darvis profile on the command line: \(args)")
        for denied in ["extends=\":read-only\"", "\"~/.ssh\"=\"deny\"", "\"~/.codex/auth.json\"=\"deny\"",
                       "\":workspace_roots\"={\"**/.env\"=\"deny\", \"**/.env.*\"=\"deny\"", "\"~/.aws\"=\"deny\"",
                       "\"\(side.project.standardizedFileURL.path)/codex-home-rel/auth.json\"=\"deny\""] {
            try approvalScopeExpect(profile.contains(denied), "the profile misses \(denied): \(profile)")
        }
        let thread = try approvalScopeLog(side.project.appendingPathComponent("threads.jsonl")).last?["params"] as? [String: Any] ?? [:]
        try approvalScopeExpect(thread["permissions"] as? String == "darvis" && thread["sandbox"] == nil && thread["approvalPolicy"] as? String == "on-request",
                    "the thread does not pick the profile: \(thread)")
        try FileManager.default.removeItem(at: side.project.appendingPathComponent("turned"))
        try Data().write(to: side.project.appendingPathComponent("writable"))
        let open = try await side.host.submit(.init(kind: .codex, prompt: "PLAIN", projectPath: side.project.path))
        let refused = try await approvalScopeFinished(side.store, open.id)
        try approvalScopeExpect(refused.status != .completed && !FileManager.default.fileExists(atPath: side.project.appendingPathComponent("turned").path),
                    "a writable-sandbox thread ran a turn (\(refused.status.rawValue))")
    }

    static func approvalScopeClaudeShell(_ root: URL) async throws {
        let previous = ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"]
        setenv("CLAUDE_CODE_OAUTH_TOKEN", "selftest-token-not-a-secret", 1)
        defer { if let previous { setenv("CLAUDE_CODE_OAUTH_TOKEN", previous, 1) } else { unsetenv("CLAUDE_CODE_OAUTH_TOKEN") } }
        for ownLogin in [true, false] {
            let folder = root.appendingPathComponent(ownLogin ? "own-login" : "token-only")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let side = try approvalScopeHost(folder)
            if ownLogin { try Data().write(to: folder.appendingPathComponent("own-login")) }
            for mode in [AgentMode.build, .plan] {
                var request = TaskRequest(kind: .claude, prompt: "env " + mode.rawValue, projectPath: side.project.path)
                request.target = "Claude Code"; request.codexPrompt = .init(original: request.prompt, text: request.prompt)
                request.agentMode = mode.rawValue
                let task = try await side.host.submit(request)
                let final = try await approvalScopeFinished(side.store, task.id)
                try approvalScopeExpect(final.status == .completed, "the \(mode.rawValue) run did not complete (\(final.status.rawValue) \(final.error ?? ""))")
            }
            let runs = try approvalScopeLog(side.project.appendingPathComponent("claude-env.jsonl"))
            let build = runs.first { ($0["tools"] as? String)?.contains("Bash") == true }
            let plan = runs.first { ($0["tools"] as? String)?.contains("Bash") == false }
            try approvalScopeExpect(build != nil && plan != nil, "not both runs logged: \(runs)")
            try approvalScopeExpect(build?["maintain"] as? String == "1", "a run with Bash keeps a cd for later commands (\(ownLogin ? "own login" : "token only"))")
            if ownLogin {
                try approvalScopeExpect(build?["token"] is NSNull, "a run with Bash got the login token though Claude Code logs in without it")
            } else {
                try approvalScopeExpect(build?["token"] as? String == "selftest-token-not-a-secret", "a run with Bash lost its only login")
            }
            try approvalScopeExpect(plan?["token"] as? String == "selftest-token-not-a-secret", "a run without Bash lost its login token")
        }
    }

    static func approvalScopeExpect(_ condition: Bool, _ failure: @autoclosure () -> String) throws {
        guard condition else { throw CheckError.failed(failure()) }
    }

    typealias ApprovalScopeSide = (host: HostClient, store: TaskStore, project: URL)

    static func approvalScopeHost(_ root: URL) throws -> ApprovalScopeSide {
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(approvalScopeCodexFixture.utf8).write(to: codex)
        try Data(approvalScopeClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude,
                              approvalDirectory: root.appendingPathComponent("host-rules"))
        return (host, store, project)
    }

    static func approvalScopeCard(_ store: TaskStore, _ id: UUID) async throws -> CodexApprovalRequest {
        for _ in 0..<1000 {
            if let card = await store.get(id)?.pendingApproval { return card }
            if await store.get(id)?.status.isTerminal == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("no card within 10 s (\(await store.get(id)?.error ?? "no error"))")
    }

    static func approvalScopeFinished(_ store: TaskStore, _ id: UUID) async throws -> TaskRecord {
        for _ in 0..<1500 {
            if let record = await store.get(id), record.status.isTerminal { return record }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("task not finished within 15 s")
    }

    static func approvalScopeLog(_ file: URL) throws -> [[String: Any]] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    static var approvalScopeCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,pathlib
def emit(v): print(json.dumps(v),flush=True)
def log(name,value):
    with open(name,'a') as f: f.write(json.dumps(value)+'\n')
log('args.jsonl',{'args':sys.argv[1:]})
for line in sys.stdin:
    v=json.loads(line); method=v.get('method'); p=v.get('params',{})
    if method=='initialized': continue
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method in ['thread/start','thread/resume']:
        log('threads.jsonl',{'method':method,'params':p})
        if pathlib.Path('writable').exists(): sandbox={'type':'workspaceWrite','networkAccess':False}; active=None
        else: sandbox={'type':'readOnly','networkAccess':False}; active={'id':'darvis','extends':':read-only'}
        emit({'id':v['id'],'result':{'thread':{'id':'thread'},'sandbox':sandbox,'activePermissionProfile':active}})
    elif method=='turn/start':
        pathlib.Path('turned').write_text('1')
        text=p['input'][0]['text']; emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
        base={'threadId':'thread','turnId':'turn'}
        if 'BIG-PATCH' in text:
            diff='@@ -0,0 +1,2000 @@\n'+''.join('+line %d of a long generated file\n'%i for i in range(2000))
            item={'id':'item','type':'fileChange','status':'inProgress','changes':[{'path':'big.txt','kind':{'type':'add','move_path':None},'diff':diff}]}
            emit({'method':'item/started','params':dict(base,item=item)})
            emit({'id':'patch','method':'item/fileChange/requestApproval','params':dict(base,itemId='item',reason='big patch')})
            reply=json.loads(sys.stdin.readline()); log('replies.jsonl',reply)
        emit({'method':'item/completed','params':dict(base,item={'id':'answer','type':'agentMessage','phase':'final_answer','text':'끝났어요.'})})
        emit({'method':'turn/completed','params':dict(base,turn={'id':'turn','status':'completed'})})
"""# }

    static var approvalScopeClaudeFixture: String { #"""
#!/usr/bin/env python3
import json,os,sys
args=sys.argv[1:]
def emit(value): print(json.dumps(value,ensure_ascii=False),flush=True)
if args[:2]==['auth','status']:
    own=os.path.exists(os.path.join(os.path.dirname(os.path.abspath(__file__)),'own-login'))
    emit({'loggedIn':own and 'CLAUDE_CODE_OAUTH_TOKEN' not in os.environ,'authMethod':'claude.ai' if own else 'none'}); sys.exit(0 if own else 1)
with open(os.path.join(os.getcwd(),'claude-env.jsonl'),'a') as f:
    f.write(json.dumps({'tools':args[args.index('--tools')+1],'token':os.environ.get('CLAUDE_CODE_OAUTH_TOKEN'),
                        'maintain':os.environ.get('CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR')})+'\n')
session=args[args.index('--session-id')+1] if '--session-id' in args else args[args.index('--resume')+1]
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
json.loads(sys.stdin.readline())
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':args[args.index('--tools')+1].split(','),'mcp_servers':[],'permissionMode':'default'})
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'끝났어요.'}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'끝났어요.','permission_denials':[]})
"""# }
}
