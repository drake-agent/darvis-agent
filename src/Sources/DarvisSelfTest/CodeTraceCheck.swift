import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func codeTraceCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-code-trace-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try require(CodeTrace.asks("이거 어디서 나와?") && CodeTrace.asks("Where does this come from") && !CodeTrace.asks("이거 더 크게 해 줘"),
                    "keyword: a where-from question traces, a change request does not")

        let node = CGRect(x: 100, y: 100, width: 640, height: 420), shot = CGSize(width: 1280, height: 800), bar: CGFloat = 29
        #if os(macOS)
        try require(CallCanvasAppFrame.bar == bar, "the crop's bar is the frame's bar and its line")
        #endif
        try require(CodeTrace.crop(mark: CGRect(x: 200, y: 200, width: 100, height: 50), node: node, bar: bar, imageSize: shot)
                    == CGRect(x: 176, y: 118, width: 248, height: 148), "a box on the picture maps to its pixels (2× with a 12 pt margin)")
        try require(CodeTrace.crop(mark: CGRect(x: 150, y: 102, width: 100, height: 26), node: node, bar: bar, imageSize: shot) == nil,
                    "a box only on the bar and its line: nothing")
        try require(CodeTrace.crop(mark: CGRect(x: 900, y: 900, width: 30, height: 30), node: node, bar: bar, imageSize: shot) == nil,
                    "a box off the frame: nothing")

        let reply = """
        찾았어요.
        CODE: src/App.swift:30
        WHY: 합계를 그려요.
        - CODE: `web/index.html:2`
        WHY: 제목이에요.
        CODE: ../etc/passwd:1
        CODE: /abs/file.swift:3
        CODE: src/Zero.swift:0
        CODE: src/NoLine.swift
        CODE: a.swift:1
        CODE: b.swift:2
        """
        let parsed = CodeTrace.parse(reply)
        try require(parsed.map(\.path) == ["src/App.swift", "web/index.html", "a.swift"] && parsed[0].why == "합계를 그려요." && parsed[2].why == "",
                    "parse: valid entries kept in order, `..`/absolute/line 0/no line dropped, first 3 (\(parsed))")
        try require(CodeTrace.parse("고칠 곳이 없어요.").isEmpty, "no entries: empty")

        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        try (1...100).map { "line \($0)" }.joined(separator: "\n").write(to: folder.appendingPathComponent("src/App.swift"), atomically: true, encoding: .utf8)
        try Data([0x61, 0x00, 0x62]).write(to: folder.appendingPathComponent("bin.dat"))
        try "secret".write(to: root.appendingPathComponent("outside.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.txt"), withDestinationURL: root.appendingPathComponent("outside.txt"))
        let mid = CodeTrace.snippet(folder: folder, path: "src/App.swift", line: 30)
        try require(mid?.start == 25 && mid?.text.components(separatedBy: "\n").count == 12 && mid?.text.contains("line 30") == true,
                    "line 30 of 100: 12 lines around it")
        let top = CodeTrace.snippet(folder: folder, path: "src/App.swift", line: 2)
        try require(top?.start == 1 && top?.text.components(separatedBy: "\n").last == "line 12", "line 2: lines 1-12")
        try require(CodeTrace.snippet(folder: folder, path: "src/App.swift", line: 101) == nil, "past the end: dropped")
        try require(CodeTrace.snippet(folder: folder, path: "link.txt", line: 1) == nil, "a symlink out of the folder: dropped")
        try require(CodeTrace.snippet(folder: folder, path: "bin.dat", line: 1) == nil, "a binary file: dropped")

        try await codeTraceHostCheck(root: root)

        var trace = TaskRecord(kind: .codex, title: "코드 찾기", prompt: "p", target: "Codex", status: .completed)
        trace.traceOf = UUID()
        trace.codeTrace = [CodeTraceSnippet(path: "a.swift", line: 1, start: 1, snippet: "let a = 1", why: "w")]
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(trace)) as! [String: Any]
        json.removeValue(forKey: "traceOf"); json.removeValue(forKey: "codeTrace")
        let old = try JSONDecoder().decode(TaskRecord.self, from: JSONSerialization.data(withJSONObject: json))
        try require(old.traceOf == nil && old.codeTrace == nil, "an older record decodes without the new fields")
        let phone = PhoneTaskFilter.record(trace)
        try require(phone.codeTrace == nil && phone.traceOf == trace.traceOf, "the phone gets the trace-of id, never the code")
        print("DARVIS_CODE_TRACE_OK")
    }

    private static func codeTraceHostCheck(root: URL) async throws {
        let project = root.appendingPathComponent("repo", isDirectory: true), logs = root.appendingPathComponent("logs", isDirectory: true)
        for folder in [project, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try crossReviewGit(project, "init", "-q")
        try "<h1>가계부</h1>\n<p id=\"sum\">합계</p>\n".write(to: project.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try crossReviewGit(project, "add", ".")
        try crossReviewGit(project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "start")
        let codex = root.appendingPathComponent("fake-codex.py")
        try Data(codeTraceCodexFixture.utf8).write(to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path)
        try "CODE: index.html:2\nWHY: 합계 문단이에요.\n".write(to: logs.appendingPathComponent("reply.txt"), atomically: true, encoding: .utf8)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let claude = root.appendingPathComponent("fake-claude.py")
        try Data(dispatchClaudeFixture.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root)
        await host.selectProject(project)

        func built(_ kind: TaskKind, title: String) async throws -> TaskRecord {
            var request = TaskRequest(kind: kind, prompt: title, target: kind.agentTitle, projectPath: project.resolvingSymlinksInPath().path)
            request.agentMode = AgentMode.build.rawValue
            let record = try await store.submit(request)
            guard let worktree = await AgentWorkspace.create(project: project, root: record.id) else { throw CheckError.failed("a worktree") }
            _ = worktree
            let running = try await store.update(record.id, generation: record.generation, status: .running, progress: "만드는 중")
            return try await store.finishExecution(record.id, generation: running.generation, status: .completed,
                                                   result: "DARVIS-PREVIEW: index.html\n다 했어요.")
        }
        let build = try await built(.codex, title: "가계부")
        let worktree = AgentWorkspace.folder(project: project, root: build.id)
        try "<h1>가계부</h1>\n<p id=\"sum\">합계 412,300원</p>\n".write(to: worktree.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        func status(_ folder: URL) -> String {
            ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", folder.path, "status", "--porcelain"],
                                             environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30).output
        }
        let before = status(worktree)
        let picture = try PointingFolder(base: root).save(Data([0x89, 0x50, 0x4E, 0x47]), number: 1, kind: .stroke, seconds: nil,
                                                         rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let trace = try await host.startCodeTrace(CodeTraceRequest(app: build.id, words: "이 합계 어디서 나와?", picture: picture, requestID: UUID()))
        let pointing = PointingStore.directory(base: root).resolvingSymlinksInPath().path
        try require(trace.kind == .codex && trace.agentMode == .review && trace.parentTaskID == nil && trace.traceOf == build.id
                    && trace.projectPath == build.projectPath && trace.attachments?.count == 1
                    && trace.attachments?.first.map({ URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path.hasPrefix(pointing) }) == true,
                    "a new 리뷰 task: no parent, the app's project, one picture in the pointing store")
        let done = try await waitStore(store, trace.id, timeout: 30) { $0.status.isTerminal && $0.codeTrace != nil }
        let cwd = (try? String(contentsOf: logs.appendingPathComponent("cwd.log"), encoding: .utf8)) ?? ""
        try require(cwd.contains(worktree.resolvingSymlinksInPath().path), "the trace ran in the build's worktree (\(cwd))")
        try require(done.codeTrace?.count == 1 && done.codeTrace?.first?.path == "index.html" && done.codeTrace?.first?.line == 2
                    && done.codeTrace?.first?.snippet.contains("412,300") == true && done.codeTrace?.first?.why == "합계 문단이에요.",
                    "the snippet is read from the worktree and stored (\(String(describing: done.codeTrace)))")
        try require(status(worktree) == before, "the worktree is unchanged")
        let developer = (try? String(contentsOf: logs.appendingPathComponent("developer.log"), encoding: .utf8)) ?? ""
        try require(developer.contains("Code trace mode") && !developer.contains("Review mode"), "the agent is told to find the code, not to review a diff")

        let byClaude = try await built(.claude, title: "Claude 가계부")
        let claudeTrace = try await host.startCodeTrace(CodeTraceRequest(app: byClaude.id, words: "어디서 나와?", picture: picture, requestID: UUID()))
        try require(claudeTrace.kind == .claude && claudeTrace.agentMode == .review && claudeTrace.traceOf == byClaude.id, "a Claude Code frame is traced by Claude Code")
        _ = try? await waitStore(store, claudeTrace.id, timeout: 30) { $0.status.isTerminal }

        let again = try await host.startCodeTrace(CodeTraceRequest(app: build.id, words: "x", picture: picture, requestID: trace.requestID))
        try require(again.id == trace.id, "the same request is the same trace")

        var acpRequest = TaskRequest(kind: .acp, prompt: "목록", target: "OpenCode", projectPath: project.resolvingSymlinksInPath().path)
        acpRequest.agentMode = AgentMode.build.rawValue
        let acp = try await store.submit(acpRequest)
        _ = try await store.finishExecution(acp.id, generation: acp.generation, status: .completed, result: "DARVIS-PREVIEW: index.html")
        let acpTrace = try await host.startCodeTrace(CodeTraceRequest(app: acp.id, words: "어디서 나와?", picture: picture, requestID: UUID()))
        try require(acpTrace.kind == .codex && acpTrace.traceOf == acp.id, "an ACP frame is traced by Codex")
        _ = try? await waitStore(store, acpTrace.id, timeout: 30) { $0.status.isTerminal }

        let gone = try await built(.codex, title: "지운 작업 공간")
        try crossReviewGit(project, "worktree", "remove", "--force", AgentWorkspace.folder(project: project, root: gone.id).path)
        let count = await store.all().count
        do {
            _ = try await host.startCodeTrace(CodeTraceRequest(app: gone.id, words: "어디서 나와?", picture: picture, requestID: UUID()))
            throw CheckError.failed("a removed worktree is refused")
        } catch let error as DarvisError {
            try require(!error.localizedDescription.isEmpty, "refused with a line")
        }
        try require(await store.all().count == count, "nothing started")
    }

    static var codeTraceCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
thread=''
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{}}})
 elif method in ['thread/start','thread/resume']:
  open(os.path.join(logs,'cwd.log'),'a').write(str(p.get('cwd'))+'\n')
  open(os.path.join(logs,'developer.log'),'a').write(str(p.get('developerInstructions'))+'\n')
  thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn}
  final=open(os.path.join(logs,'reply.txt')).read()
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }
}
