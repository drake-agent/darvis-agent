import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func approvalCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-approval-\(UUID().uuidString)")
        let store = try TaskStore(directory: root)
        let task = try await store.submit(.init(kind: .codex, prompt: "approval state"))
        _ = try await store.update(task.id, generation: 0, status: .running)
        let approval = CodexApprovalRequest(kind: .command, command: "swift test", cwd: root.path)
        try await store.awaitApproval(task.id, generation: 0, approval: approval)
        let submission = CodexApprovalSubmission(approval: await store.get(task.id)!.pendingApproval!, decision: .accept)
        try require(try await store.claimApproval(task.id, generation: 0, submission: submission), "first explicit approval durably claimed")
        try require(try await !store.claimApproval(task.id, generation: 0, submission: submission), "same approval claim cannot send again")
        var conflict = submission; conflict.decision = .decline
        try await expectInputRejection { _ = try await store.claimApproval(task.id, generation: 0, submission: conflict) }
        try await store.markApprovalSent(task.id, requestID: submission.requestID)
        let recorded = await store.get(task.id)!
        try require(recorded.approvalHistory?.first?.sentAt != nil && recorded.pendingApproval == nil, "decision history records delivery separately from execution")
        let next = CodexApprovalRequest(kind: .command, command: "swift test", cwd: root.path)
        try await store.awaitApproval(task.id, generation: 0, approval: next)
        let nextShown = await store.get(task.id)!.pendingApproval!
        let restarted = try TaskStore(directory: root)
        let restored = await restarted.get(task.id)!
        try require(restored.status == .unknown && restored.pendingApproval == nil && restored.approvalHistory == recorded.approvalHistory,
                    "restart drops live approval while retaining audit")
        try await expectInputRejection { _ = try await restarted.claimApproval(task.id, generation: restored.generation, submission: .init(approval: nextShown, decision: .accept)) }
        print("DARVIS_APPROVAL_STORE_OK")
        let expired = CodexApprovalRequest(kind: .command, command: "swift test", cwd: root.path, expiresAt: Date().addingTimeInterval(-1))
        let expiredTask = try await restarted.submit(.init(kind: .codex, prompt: "expired"))
        _ = try await restarted.update(expiredTask.id, generation: 0, status: .running)
        try await restarted.awaitApproval(expiredTask.id, generation: 0, approval: expired)
        try await expectInputRejection { _ = try await restarted.claimApproval(expiredTask.id, generation: 0, submission: .init(approval: await restarted.get(expiredTask.id)!.pendingApproval!, decision: .accept)) }

        let script = root.appendingPathComponent("approval-fixture")
        try Data(approvalFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let modes = CommandLine.arguments.contains("--compat-only")
            ? ["local-command", "decline-local", "remote-environment", "no-negative", "command", "decline-command", "file", "decline-file", "network", "permissions", "grant"]
            : ["command", "file", "sequence", "decline-command", "decline-file", "cancel", "resolved", "changed", "persist", "symlink-changed", "wrong-thread", "cwd", "missing-diff", "grant", "network", "permissions", "writeStdin", "decisions", "move", "symlink", "bidi", "command-bidi", "diff-bidi", "unknown", "local-command", "decline-local", "remote-environment", "no-negative", "for-session", "for-session-fallback"]
        for mode in modes {
            let directory = root.appendingPathComponent(mode)
            let fixtureStore = try TaskStore(directory: directory)
            if mode == "symlink" { try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("outside"), withDestinationURL: root) }
            let host = HostClient(store: fixtureStore, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory)
            let listener = PairedListener()
            let endpoint = try await startFixture(listener, name: "Approval check") { try await HostRPC.handle($0, client: host) }
            do {
                let remote = RemoteClient(endpoint: endpoint)
                let task = try await remote.submit(.init(kind: .codex, prompt: mode, target: "Codex", projectPath: directory.path))
                let supported = ["command", "file", "sequence", "decline-command", "decline-file", "cancel", "resolved", "changed", "persist", "symlink-changed", "local-command", "decline-local", "unknown", "move", "decisions", "for-session", "for-session-fallback"].contains(mode)
                if supported {
                    let waiting = try await inputRecord(fixtureStore, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
                    guard let approval = waiting.pendingApproval else { throw CheckError.failed("\(mode) no approval: \(waiting.error ?? "")") }
                    if mode == "move" { try require(approval.files.first?.title == "이동" && approval.files.first?.movePath != nil, "move destination shown") }
                    try require(waiting.status == .awaitingApproval && !FileManager.default.fileExists(atPath: directory.appendingPathComponent("effect").path), "\(mode): no side effect before explicit decision")
                    let remoteWaiting = try await remote.listTasks().first { $0.id == task.id }
                    try require(remoteWaiting?.pendingApproval == approval, "\(mode): exact content reaches paired client")
                    let submission = CodexApprovalSubmission(approval: approval, decision: mode.hasPrefix("decline") ? .decline : mode.hasPrefix("for-session") || mode == "decisions" ? .acceptForSession : .accept)
                    try await expectInputRejection { _ = try await remote.decideApproval(task.id, submission: CodexApprovalSubmission(approval: approval, decision: .accept).withForeignID()) }
                    if ["cancel", "resolved", "changed"].contains(mode) {
                        if mode == "cancel" { _ = try await remote.cancel(task.id) }
                        else {
                            try Data().write(to: directory.appendingPathComponent("trigger"))
                            _ = try await inputRecord(fixtureStore, id: task.id) { $0.pendingApproval == nil }
                        }
                        try await expectInputRejection { _ = try await remote.decideApproval(task.id, submission: submission) }
                        if mode == "resolved" { _ = try await remote.cancel(task.id) }
                    } else if mode == "symlink-changed" {
                        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("outside"), withDestinationURL: root)
                        try await expectInputRejection { _ = try await remote.decideApproval(task.id, submission: submission) }
                        try require(await fixtureStore.get(task.id)?.approvalHistory?.first?.sentAt == nil, "changed filesystem cannot receive an earlier approval")
                    } else if mode == "persist" {
                        let moved = root.appendingPathComponent("persist-moved")
                        try FileManager.default.moveItem(at: directory, to: moved)
                        try Data("block writes".utf8).write(to: directory)
                        do { try await expectInputRejection { _ = try await remote.decideApproval(task.id, submission: submission) } }
                        catch {
                            try FileManager.default.removeItem(at: directory); try FileManager.default.moveItem(at: moved, to: directory)
                            throw error
                        }
                        try FileManager.default.removeItem(at: directory); try FileManager.default.moveItem(at: moved, to: directory)
                        try require(await fixtureStore.get(task.id)?.approvalHistory == nil, "persist: failed durable claim sends no decision")
                        _ = try await remote.cancel(task.id)
                    } else {
                        async let first = remote.decideApproval(task.id, submission: submission)
                        async let retry = remote.decideApproval(task.id, submission: submission)
                        _ = try await (first, retry)
                        var conflict = submission; conflict.decision = submission.decision == .accept ? .decline : .accept
                        try await expectInputRejection { _ = try await remote.decideApproval(task.id, submission: conflict) }
                        if mode == "sequence" {
                            let second = try await inputRecord(fixtureStore, id: task.id) { $0.pendingApproval != nil }
                            let secondApproval = second.pendingApproval!
                            _ = try await remote.decideApproval(task.id, submission: submission)
                            try require(await fixtureStore.get(task.id)?.pendingApproval?.id == secondApproval.id, "old retry cannot decide the next request")
                            try await expectInputRejection { _ = try await remote.decideApproval(task.id, submission: .init(approval: approval, decision: .accept)) }
                            _ = try await remote.decideApproval(task.id, submission: .init(approval: secondApproval, decision: .decline))
                        }
                        _ = try await inputRecord(fixtureStore, id: task.id) { $0.status == .completed }
                        if mode == "decline-local" {
                            let resumed = try String(contentsOf: directory.appendingPathComponent("resumed"), encoding: .utf8)
                            try require(resumed == AgentOutcome.declineNote, "decline-local: the thread goes on with the decline note")
                        }
                        _ = try await remote.decideApproval(task.id, submission: submission)
                        let history = await fixtureStore.get(task.id)?.approvalHistory
                        let expectedCount = mode == "sequence" ? 2 : 1
                        try require(history?.count == expectedCount && history?.allSatisfy({ $0.sentAt != nil }) == true, "\(mode): duplicate TLS decisions sent once with durable history")
                        let lines = try String(contentsOf: directory.appendingPathComponent("replies.jsonl"), encoding: .utf8).split(separator: "\n")
                        let expectedDecision = mode == "decline-local" ? "cancel" : mode == "for-session-fallback" ? "accept" : submission.decision.rawValue
                        try require(lines.count == expectedCount && lines[0].contains(expectedDecision) && !lines.contains(where: { $0.contains("Amendment") }), "\(mode): expected wire decision")
                    }
                }
                let final = try await inputRecord(fixtureStore, id: task.id) { $0.status.isTerminal }
                let declined = ["network", "permissions", "writeStdin", "grant", "remote-environment", "cwd", "missing-diff", "bidi", "command-bidi", "diff-bidi", "symlink"].contains(mode)
                if declined {
                    try require(final.status == .completed && final.pendingApproval == nil && final.approvalHistory?.count == 1
                        && final.approvalHistory?.first?.automatic == true && final.approvalHistory?.first?.submission.decision == .decline
                        && !(final.approvalHistory?.first?.note ?? "").isEmpty, "\(mode): automatically declined and continued")
                } else if !supported {
                    try require(final.status == .unknown && final.pendingApproval == nil, "\(mode): unsupported request fails closed")
                }
                let accepted = ["command", "file", "sequence", "local-command", "unknown", "move", "decisions", "for-session", "for-session-fallback"].contains(mode)
                try require(FileManager.default.fileExists(atPath: directory.appendingPathComponent("effect").path) == accepted, "\(mode): only accepted current requests reach synthetic side effect")
                let pid = Int32(try String(contentsOf: directory.appendingPathComponent("fixture.pid"), encoding: .utf8))!
                try require(Darwin.kill(pid, 0) == -1 && errno == ESRCH, "\(mode): owned process closed")
                await listener.stop()
            } catch {
                for active in await fixtureStore.all() where !active.status.isTerminal { _ = try? await host.cancel(active.id) }
                await listener.stop(); throw error
            }
        }
        try require(FileManager.default.fileExists(atPath: root.appendingPathComponent("command/logs/codex.log").path), "fixture stderr kept")
        try await approvalBookkeepingCheck(root: root, script: script)
        try await approvalRestartCheck(root: root.appendingPathComponent("restart"))
        try await approvalHistoryBoundCheck(root: root.appendingPathComponent("history-bound"))
        try await codexLongTaskCheck(root: root, script: script)
        try await providerStartCheck()
        print("EVIDENCE_STORE \(root.path)")
        print("DARVIS_APPROVAL_OK")
    }

    static func approvalBookkeepingCheck(root: URL, script: URL) async throws {
        let manager = FileManager.default
        let storeFolder = root.appendingPathComponent("bookkeeping-store"), project = root.appendingPathComponent("bookkeeping")
        try manager.createDirectory(at: project, withIntermediateDirectories: true)
        let store = try TaskStore(directory: storeFolder)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: project)
        let task = try await host.submit(.init(kind: .codex, prompt: "bookkeeping", target: "Codex", projectPath: project.path))
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("bookkeeping: no approval \(waiting.error ?? "")") }
        await host.setAfterApprovalClaimed { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: storeFolder.path) }
        let submission = CodexApprovalSubmission(approval: approval, decision: .accept)
        _ = try? await host.decideApproval(task.id, submission: submission)
        await host.setAfterApprovalClaimed(nil)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storeFolder.path)
        let pid = Int32(try String(contentsOf: project.appendingPathComponent("fixture.pid"), encoding: .utf8))!
        for _ in 0..<200 where !manager.fileExists(atPath: project.appendingPathComponent("effect").path) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(300))
        try require(manager.fileExists(atPath: project.appendingPathComponent("effect").path), "bookkeeping: the decision reached the session")
        try require(Darwin.kill(pid, 0) == 0 && !manager.fileExists(atPath: project.appendingPathComponent("interrupted").path),
                    "bookkeeping: a failed sentAt write does not cancel or interrupt the approved run")
        let listed = try await host.listTasks().first { $0.id == task.id }
        try require(listed?.error?.contains("자동 재전송하지 않습니다") == true, "bookkeeping: the persistence fault message stays")
        try Data().write(to: project.appendingPathComponent("release"))
        let finished = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try require(finished.status == .completed, "bookkeeping: the approved run finishes normally: \(finished.status)")
        _ = try? await host.decideApproval(task.id, submission: submission)
        let reopened = try TaskStore(directory: storeFolder)
        let restartedHost = HostClient(store: reopened, codexExecutable: script, allowedProjects: [project], approvalDirectory: project)
        _ = try? await restartedHost.decideApproval(task.id, submission: submission)
        let stored = try exchangeJSON(await reopened.get(task.id))
        try require(stored.count == 1 && stored[0]["sentAt"] == nil && stored[0]["unconfirmed"] as? Bool == true,
                    "bookkeeping: after a restart the unsent decision is marked unconfirmed: \(stored)")
        let lines = try String(contentsOf: project.appendingPathComponent("replies.jsonl"), encoding: .utf8).split(separator: "\n")
        try require(lines.count == 1, "bookkeeping: one dispatch in total, across the retry and the restart")
        print("PASS: a delivered decision whose record failed keeps the run; restart marks it unconfirmed; one dispatch")
    }

    static func approvalRestartCheck(root: URL) async throws {
        let store = try TaskStore(directory: root)
        let task = try await store.submit(.init(kind: .codex, prompt: "restart between claim and send"))
        _ = try await store.update(task.id, generation: 0, status: .running)
        let approval = CodexApprovalRequest(kind: .command, command: "swift test", cwd: root.path)
        try await store.awaitApproval(task.id, generation: 0, approval: approval)
        let submission = CodexApprovalSubmission(approval: await store.get(task.id)!.pendingApproval!, decision: .accept)
        try require(try await store.claimApproval(task.id, generation: 0, submission: submission), "restart: claimed")
        let reopened = try TaskStore(directory: root)
        let record = await reopened.get(task.id)
        let stored = try exchangeJSON(record)
        try require(record?.status == .unknown && record?.progress.contains("결정이 전달됐을 수 있어요") == true
                    && stored.first?["unconfirmed"] as? Bool == true,
                    "restart: an unsent decision says it may already have been delivered: \(record?.progress ?? "-") \(stored)")
        try require(try await !reopened.claimApproval(task.id, generation: record!.generation, submission: submission), "restart: the same decision is never sent again")
        let again = await (try TaskStore(directory: root)).get(task.id)
        try require(again?.progress == record?.progress, "restart: a second restart keeps the same text")
        print("PASS: restart between claim and send marks the decision unconfirmed")
    }

    static func approvalHistoryBoundCheck(root: URL) async throws {
        let store = try TaskStore(directory: root)
        let task = try await store.submit(.init(kind: .codex, prompt: "long task"))
        _ = try await store.update(task.id, generation: 0, status: .running)
        let limit = TaskStore.approvalHistoryLimit
        let first = CodexApprovalRequest(kind: .command, command: "swift test", cwd: root.path)
        try await store.awaitApproval(task.id, generation: 0, approval: first)
        let claimed = CodexApprovalSubmission(approval: await store.get(task.id)!.pendingApproval!, decision: .accept)
        try require(try await store.claimApproval(task.id, generation: 0, submission: claimed), "bound: first decision claimed")
        var automatic: [UUID] = []
        for index in 0..<(limit + 5) {
            let approval = CodexApprovalRequest(kind: .command, command: "swift test \(index)", cwd: root.path)
            try await store.recordAutomaticApproval(task.id, generation: 0, approval: approval, decision: .accept, note: "항상 허용")
            automatic.append(approval.id)
        }
        var history = await store.get(task.id)?.approvalHistory ?? []
        try require(history.count == limit && history.first?.id == claimed.requestID && history.first?.sentAt == nil,
                    "bound: the undelivered decision stays while the oldest delivered ones drop: \(history.count)")
        try require(history.dropFirst().map(\.submission.approvalID) == Array(automatic.suffix(limit - 1)),
                    "bound: the most recent automatic decisions stay, oldest first out")
        try require(try await !store.claimApproval(task.id, generation: 0, submission: claimed), "bound: the claimed decision still replays without a resend")
        var conflict = claimed; conflict.decision = .decline
        try await expectInputRejection { _ = try await store.claimApproval(task.id, generation: 0, submission: conflict) }
        try await store.markApprovalSent(task.id, requestID: claimed.requestID)
        let later = CodexApprovalRequest(kind: .command, command: "swift build", cwd: root.path)
        try await store.awaitApproval(task.id, generation: 0, approval: later)
        let laterSubmission = CodexApprovalSubmission(approval: await store.get(task.id)!.pendingApproval!, decision: .accept)
        try require(try await store.claimApproval(task.id, generation: 0, submission: laterSubmission), "bound: a card past the limit is claimed")
        try require(try await !store.claimApproval(task.id, generation: 0, submission: laterSubmission), "bound: and replays once")
        try await store.markApprovalSent(task.id, requestID: laterSubmission.requestID)
        history = await store.get(task.id)?.approvalHistory ?? []
        try require(history.count == limit && history.last?.id == laterSubmission.requestID && history.first?.id != claimed.requestID,
                    "bound: once delivered, the oldest decision drops first")
        let reopened = await (try TaskStore(directory: root)).get(task.id)
        try require(reopened?.approvalHistory == history, "bound: the kept history loads again unchanged")
        print("PASS: approval history keeps the latest \(limit) decisions and never an undelivered one")
    }

    static func codexLongTaskCheck(root: URL, script: URL) async throws {
        let project = root.appendingPathComponent("many")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let store = try TaskStore(directory: root.appendingPathComponent("many-store"))
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: project)
        let task = try await host.submit(.init(kind: .codex, prompt: "many", target: "Codex", projectPath: project.path))
        let final = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        let history = final.approvalHistory ?? []
        try require(final.status == .completed && history.count == TaskStore.approvalHistoryLimit && history.allSatisfy { $0.automatic == true },
                    "many: 205 approvals in one task complete: \(final.status) \(history.count) \(final.error ?? "")")
        let lines = try String(contentsOf: project.appendingPathComponent("replies.jsonl"), encoding: .utf8).split(separator: "\n")
        try require(lines.count == 205 && lines.allSatisfy { $0.contains("decline") }, "many: every request got its own answer: \(lines.count)")
        print("PASS: a Codex task past 200 approvals keeps running")
    }

    private static func exchangeJSON(_ record: TaskRecord?) throws -> [[String: Any]] {
        guard let record else { return [] }
        let object = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(record)) as? [String: Any]
        return object?["approvalHistory"] as? [[String: Any]] ?? []
    }

    static var approvalFixture: String { #"""
#!/usr/bin/python3
import json,sys,pathlib,os,select,time
pathlib.Path('fixture.pid').write_text(str(os.getpid()))
print('fixture: hello stderr',file=sys.stderr,flush=True)
def emit(v): print(json.dumps(v),flush=True)
def done(status='completed'):
    emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':status}}})
mode=''; wire=701; triggered=False
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialized': continue
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method=='thread/start':
        assert v['params'].get('permissions')=='darvis' and 'sandbox' not in v['params'] and v['params']['approvalPolicy']=='on-request'
        emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method=='turn/start':
        mode=v['params']['input'][0]['text']
        emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
        parts=mode.split(); custom=bool(parts) and parts[0] in ['protect','session']
        is_file=custom or mode in ['file','decline-file','missing-diff','grant','move','symlink','symlink-changed','changed','ui-file','diff-bidi']
        p={'threadId':'wrong' if mode=='wrong-thread' else 'thread','turnId':'turn','itemId':'item','startedAtMs':int(time.time()*1000),'reason':'합성 실행 확인 검사입니다. 실제 명령은 실행하지 않아요.'}
        if is_file:
            wire='file-approval'
            # 'protect <kind> <path> [<move_path>]' asks once for that change; 'session <kind> <path> [<move_path>]' first asks
            # to update README.md, then (after a decision) for that change in the same turn.
            def change(spec): return {'path':spec[1],'kind':{'type':spec[0],'move_path':spec[2] if len(spec)>2 else None},'diff':'@@ -1 +1 @@\n-Darvsi\n+Darvis'}
            if custom: item={'id':'item','type':'fileChange','status':'inProgress','changes':[change(parts[1:] if parts[0]=='protect' else ['update','README.md'])]}
            else: item={'id':'item','type':'fileChange','status':'inProgress','changes':[{'path':'outside/sample.txt' if mode in ['symlink','symlink-changed'] else 'README.md','kind':{'type':'move' if mode=='move' else 'update','move_path':'elsewhere.md' if mode=='move' else None},'diff':'@@ -1 +1 @@\n-Darvsi\n+Darvis'}]}
            if mode=='diff-bidi': item['changes'][0]['diff']+='\u202e'
            if mode!='missing-diff': emit({'method':'item/started','params':{'threadId':'thread','turnId':'turn','item':item}})
            if mode=='grant': p['grantRoot']=str(pathlib.Path.cwd())
        else:
            p.update(command='swift test',cwd='/' if mode=='cwd' else str(pathlib.Path.cwd()),availableDecisions=['accept','acceptForSession','decline','cancel'],proposedExecpolicyAmendment=['swift'])
            if mode=='for-session-fallback': p['availableDecisions']=['accept','decline']
            if mode in ['network','many']: p['networkApprovalContext']={'host':'example.com','protocol':'https'}
            if mode=='permissions': p['additionalPermissions']={'network':{'enabled':True}}
            if mode=='writeStdin': p['kind']='writeStdin'
            if mode=='decisions': p['availableDecisions']=['acceptForSession','decline']
            if mode=='bidi': p['cwd']+='\u202e'
            if mode=='command-bidi': p['command']+='\u202e'
            if mode=='unknown': p['newPermission']={'enabled':True}
            if mode in ['local-command','decline-local','remote-environment','no-negative']:
                p.update(kind='command',environmentId='remote' if mode=='remote-environment' else 'local',availableDecisions=['accept',{'acceptWithExecpolicyAmendment':{'execpolicy_amendment':['swift']}},'cancel'])
            if mode=='no-negative': p['availableDecisions']=['accept','acceptForSession']
        emit({'id':wire,'method':'item/fileChange/requestApproval' if is_file else 'item/commandExecution/requestApproval','params':p})
        break
while True:
    if mode in ['resolved','changed'] and not triggered and pathlib.Path('trigger').exists():
        triggered=True
        if mode=='resolved': emit({'method':'serverRequest/resolved','params':{'threadId':'thread','requestId':wire}})
        else:
            item['changes'][0]['diff']='@@ -1 +1 @@\n-safe\n+CHANGED'
            emit({'method':'item/started','params':{'threadId':'thread','turnId':'turn','item':item}})
    if not select.select([sys.stdin],[],[],.02)[0]: continue
    line=sys.stdin.readline()
    if not line: break
    v=json.loads(line)
    if v.get('method')=='turn/interrupt':
        emit({'id':v['id'],'result':{}}); done('interrupted'); break
    with open('replies.jsonl','a') as f: f.write(json.dumps(v)+'\n')
    if 'error' in v: continue
    assert v['id']==wire and v['result']['decision'] in ['accept','acceptForSession','decline','cancel']
    if v['result']['decision'] in ['accept','acceptForSession']: pathlib.Path('effect2' if wire=='file-approval-2' else 'effect').write_text('synthetic action only')
    if custom and parts[0]=='session' and wire=='file-approval':
        wire='file-approval-2'; p['itemId']='item-2'
        item={'id':'item-2','type':'fileChange','status':'inProgress','changes':[change(parts[1:])]}
        emit({'method':'item/started','params':{'threadId':'thread','turnId':'turn','item':item}})
        emit({'id':wire,'method':'item/fileChange/requestApproval','params':p}); continue
    if mode=='many' and wire<905:
        wire+=1; p['itemId']='item-%d'%wire
        emit({'id':wire,'method':'item/commandExecution/requestApproval','params':p}); continue
    if mode=='sequence' and wire==701:
        wire=702; p['itemId']='second-item'; p['command']='swift build'
        emit({'id':wire,'method':'item/commandExecution/requestApproval','params':p}); continue
    while mode=='bookkeeping' and not pathlib.Path('release').exists():
        if not select.select([sys.stdin],[],[],.02)[0]: continue
        extra=sys.stdin.readline()
        if not extra: break
        if json.loads(extra).get('method')=='turn/interrupt': pathlib.Path('interrupted').write_text('1')
    emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':'turn','delta':'허용한 합성 동작을 확인했어요.' if v['result']['decision'] in ['accept','acceptForSession'] else '거절한 동작은 실행하지 않았어요.'}})
    done('interrupted' if mode=='decline-local' else 'completed')
    if mode=='decline-local':
        # Alex's 거절 went out as cancel: Darvis goes on once on the same thread with the decline note.
        resume=json.loads(sys.stdin.readline())
        assert resume.get('method')=='turn/start' and resume['params']['threadId']=='thread'
        pathlib.Path('resumed').write_text(resume['params']['input'][0]['text'])
        emit({'id':resume['id'],'result':{'turn':{'id':'turn-2'}}})
        emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':'turn-2','delta':'다른 방법으로 이어서 했어요.'}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn-2','status':'completed'}}})
    break
"""# }
}
