import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func checkAttentionLive(to directory: URL) async throws {
    func settle(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw PanelCheckError.failed(message) }
        print("PASS: \(message)")
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let defaults = UserDefaults.standard
    let keys = [ResultCard.storageKey, ResultCard.modeKey, AnswerStrip.storageKey]
    let saved = keys.map { defaults.object(forKey: $0) }
    defer {
        for (key, value) in zip(keys, saved) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
    keys.forEach(defaults.removeObject(forKey:))

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-attention-live-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appendingPathComponent("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let codex = root.appendingPathComponent("agent-codex.py"), claude = root.appendingPathComponent("agent-claude.py")
    try Data(attentionLiveCodex.utf8).write(to: codex)
    try Data(attentionLiveClaude.utf8).write(to: claude)
    for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
    func git(_ arguments: String...) throws {
        let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", project.path] + arguments,
                                                      environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
        guard result.status == 0 else { throw PanelCheckError.failed("git \(arguments.joined(separator: " ")): \(result.output)") }
    }
    try git("init", "-q")
    try "# 계산기\n".write(to: project.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try "deploy.sh\n".write(to: project.appendingPathComponent(Attention.riskFileName), atomically: true, encoding: .utf8)
    try git("add", ".")
    try git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")

    let store = try TaskStore(directory: root.appendingPathComponent("store"))
    let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root)
    let model = DarvisViewModel(client: host)
    let updates = MacTaskUpdates()
    updates.start(model: model, host: host)
    model.refresh()
    let panel = NotchPanelController()
    panel.configure(model: model, forceReduceMotion: true, previewNotch: CGSize(width: 180, height: 32))
    panel.setMinimizesWhenIdle(true)
    panel.ignoresSystemPointer = true
    panel.resultCard.duration = .seconds(60)
    panel.onSpotAnswer = { id, answer in Task { await host.answerSpot(id, answer: answer) } }
    panel.show(activate: false)
    defer { panel.hide(); panel.resultCard.dismiss(animated: false) }
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Darvis 패널" }) else {
        throw PanelCheckError.failed("attention live: missing panel")
    }
    try await settle(800)

    var summary: [String] = []
    func run(_ title: String, _ prompt: String) async throws -> TaskRecord {
        var request = TaskRequest(kind: .codex, prompt: prompt, target: "Codex", projectPath: project.path)
        request.codexPrompt = .init(original: prompt, text: prompt)
        let task = try await host.submitCodex(request)
        for _ in 0..<600 {
            if let record = await store.get(task.id), record.attention != nil,
               model.tasks.first(where: { $0.id == task.id })?.attention != nil {
                try await settle(700)
                try git("add", "-A")
                try git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", title, "--allow-empty")
                let line = "\(title): status \(record.status.rawValue), review \(record.crossReview?.state.rawValue ?? "-"), "
                    + "receipt \(record.workReceipt?.filesLine ?? "-") whole \(record.workReceipt?.whole.map(String.init) ?? "-"), "
                    + "verdict \(record.attention?.kind.rawValue ?? "-") \(record.attention?.reason?.word ?? ""), card \(panel.resultCard.card?.text ?? "none")"
                summary.append(line)
                print(line)
                return record
            }
            try await settle(100)
        }
        throw PanelCheckError.failed("attention live: \(title) was never judged")
    }

    let look = try await run("배포 스크립트 고치기", "WRITE:deploy.sh=echo deploy VERDICT_CLEAN")
    try expect(look.attention?.kind == .look && look.attention?.reason == .riskFile && look.crossReview?.state == .clean,
               "live: a run that changed a risk file is look 위험 파일")
    try expect(panel.resultCard.card?.taskID == look.id && panel.resultCard.card?.action == "위험 파일",
               "live: its card pops with the reason ('\(panel.resultCard.card?.text ?? "-")')")
    try expect(panel.strip == nil, "live: the folded notch's answer line does not announce it")
    guard let cardWindow = panel.resultCard.visibleWindow else { throw PanelCheckError.failed("live: no card window") }
    try await captureNativeWindow(cardWindow, to: directory.appendingPathComponent("live-1-look-card.png"))
    panel.resultCard.dismiss(animated: false)
    try await settle(400)

    var quiet: TaskRecord?
    for attempt in 1...8 {
        let record = try await run("README 한 줄 \(attempt)", "WRITE:notes\(attempt).txt=메모 \(attempt) VERDICT_CLEAN")
        if record.attention?.kind == .spot {
            try expect(panel.resultCard.card?.taskID == record.id && panel.resultCard.card?.asksSpot == true, "live: a spot check pops with its buttons")
            if let spotWindow = panel.resultCard.visibleWindow {
                try await captureNativeWindow(spotWindow, to: directory.appendingPathComponent("live-spot-\(attempt).png"))
            }
            panel.resultCard.answer(.ok)
            try await settle(600)
            continue
        }
        quiet = record
        break
    }
    guard let quiet else { throw PanelCheckError.failed("live: no quiet run in 8 tries") }
    try expect(quiet.attention?.kind == .quiet && quiet.workReceipt?.whole == true && quiet.crossReview?.state == .clean,
               "live: a whole, small run reviewed clean is quiet and not drawn")
    try expect(panel.resultCard.card == nil && panel.strip == nil, "live: quiet does not pop and the answer line does not announce it")
    let listed = Attention.quietToday(model.tasks)
    try expect(listed.contains { $0.id == quiet.id } && !listed.contains { $0.id == look.id },
               "live: 오늘 혼자 끝난 일 lists the quiet run (\(listed.count)) and not the look one")
    panel.selectedTaskID = quiet.id
    panel.expand()
    try await settle(1500)
    try await captureNativeWindow(window, to: directory.appendingPathComponent("live-2-quiet-row.png"),
                                  crop: CGRect(x: 0, y: 0, width: panel.expandedSize.width, height: panel.expandedSize.height))
    panel.collapse()
    try await settle(600)
    try summary.joined(separator: "\n").appending("\n").write(to: directory.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
    print("DARVIS_ATTENTION_LIVE_OK: look run popped '\(look.attention?.reason?.word ?? "")'; quiet run listed, no pop (\(summary.count) runs)")
}

private let attentionLiveCodex = #"""
#!/usr/bin/python3
import json,os,sys,uuid
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
def answer(text,cwd,review):
 if review:
  if 'VERDICT_FINDINGS' in text: return 'a.txt:1 위험.\nREVIEW: findings\nDARVIS-OUTCOME: succeeded'
  return '문제 없음.\nREVIEW: clean\nDARVIS-OUTCOME: succeeded'
 for item in text.split('|'):
  if item.startswith('WRITE:'):
   name,body=item[6:].split('=',1)
   with open(os.path.join(cwd,name),'w') as f:f.write(body+'\n')
 return '했어요.\nDARVIS-OUTCOME: succeeded'
thread='';cwd=os.getcwd();review=False
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{}}})
 elif method in ['thread/start','thread/resume']:
  cwd=p.get('cwd',cwd);review='Review mode' in (p.get('developerInstructions') or '')
  thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn}
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':answer(text,cwd,review)})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""#

private let attentionLiveClaude = #"""
#!/usr/bin/env python3
import json,os,sys
args=sys.argv[1:]
def emit(value):print(json.dumps(value,ensure_ascii=False),flush=True)
session=args[args.index('--session-id')+1] if '--session-id' in args else args[args.index('--resume')+1]
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
prompt=json.loads(sys.stdin.readline())['message']['content']
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':[],'mcp_servers':[],'permissionMode':'default'})
final=('a.txt:1 위험.\nREVIEW: findings' if 'VERDICT_FINDINGS' in prompt else '문제 없음.\nREVIEW: clean')+'\nDARVIS-OUTCOME: succeeded'
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':final}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':final,'permission_denials':[]})
"""#
