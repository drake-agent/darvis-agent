import Foundation
import Darwin
import DarvisCore
import DarvisHost

enum CheckError: Error { case failed(String) }
func require(_ value: Bool, _ label: String) throws {
    guard value else { throw CheckError.failed(label) }
    print("PASS: \(label)")
}

@main struct SelfTest {
    static func main() async throws {
        CourierKeys.runSinkIfAsked()
        if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--as-agent-hook" {
            switch CommandLine.arguments[2] {
            case "decide": exit(AgentInbox.runDecide(Array(CommandLine.arguments.dropFirst(3))))
            case "ask": exit(AgentInbox.runAsk(Array(CommandLine.arguments.dropFirst(3))))
            case "done": exit(AgentInbox.runDone(Array(CommandLine.arguments.dropFirst(3))))
            default: break
            }
        }
        if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--as-agent-hook" {
            AgentInbox.runHook(Array(CommandLine.arguments.dropFirst(2)))
            exit(0)
        }
        unsetenv("DARVIS_TRACE")
        let isolatedTraces = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-selftest-traces-\(UUID())", isDirectory: true)
        TraceRecorder.isolateForTesting(in: isolatedTraces)
        defer { try? FileManager.default.removeItem(at: isolatedTraces) }
        DarvisSoul.setFolderForTesting(soulFolder)
        if CommandLine.arguments.contains("--swarm") || CommandLine.arguments.contains("--swarm-persistence")
            || CommandLine.arguments.contains("--swarm-restart") { setbuf(stdout, nil) }
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--swarm-child" {
            try await swarmDurabilityChild(CommandLine.arguments[2], directory: URL(fileURLWithPath: CommandLine.arguments[3]))
            return
        }
        if CommandLine.arguments.contains("--qwen-pipe-probe") { qwenPipeProbe(); return }
        let isolatedMemory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-selftest-memory-\(UUID())", isDirectory: true)
        setenv("DARVIS_MEMORY_DIRECTORY", isolatedMemory.path, 1)
        defer { try? FileManager.default.removeItem(at: isolatedMemory) }
        let isolatedChromeKey = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-selftest-chrome-key-\(UUID())", isDirectory: true)
        if !CommandLine.arguments.contains("--chrome-native-fixture") {
            if !(CommandLine.arguments.contains("--mission-chrome-e2e") && ProcessInfo.processInfo.environment["DARVIS_CHROME_KEY_DIR"] != nil) {
                setenv("DARVIS_CHROME_KEY_DIR", isolatedChromeKey.path, 1)
            }
            try ChromeBridgeKey.current.publish()
        }
        defer { try? FileManager.default.removeItem(at: isolatedChromeKey) }
        if let index = CommandLine.arguments.firstIndex(of: "--alias-corpus"), CommandLine.arguments.count > index + 1 {
            try aliasCorpusRun(CommandLine.arguments[index + 1]); return
        }
        if CommandLine.arguments.contains("--list-modes") { listModes(); return }
        if try await runFirstMode(slot: 0) { return }
        if try await runFirstMode(slot: 1) { return }
        if try await runFirstMode(slot: 2) { return }
        if try await runFirstMode(slot: 3) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--ocr-cross-check"), CommandLine.arguments.count > index + 1 {
            try await ocrCrossCheck(imagePath: CommandLine.arguments[index + 1]); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--ocr-variations"), CommandLine.arguments.count > index + 1 {
            try await ocrVariationCheck(directory: URL(fileURLWithPath: CommandLine.arguments[index + 1])); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--region-reading"), CommandLine.arguments.count > index + 2 {
            try await regionReadingCheck(imagePath: CommandLine.arguments[index + 1], directory: URL(fileURLWithPath: CommandLine.arguments[index + 2])); return
        }
        if try await runFirstMode(slot: 4) { return }
        if try await runFirstMode(slot: 5) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--point-ask-fixture"), CommandLine.arguments.count > index + 1 {
            try pointAskFixtureCheck(URL(fileURLWithPath: CommandLine.arguments[index + 1])); return
        }
        if try await runFirstMode(slot: 6) { return }
        if try await runFirstMode(slot: 7) { return }
        if try await runFirstMode(slot: 8) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--secure-form-child"), CommandLine.arguments.count > index + 1 {
            try await secureFormChild(root: URL(fileURLWithPath: CommandLine.arguments[index + 1])); return
        }
        if try await runFirstMode(slot: 9) { return }
        if try await runFirstMode(slot: 10) { return }
        if try await runFirstMode(slot: 11) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--trace-check") {
            try traceFilesCheck(CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : nil); return
        }
        if try await runFirstMode(slot: 12) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--trace-branch") {
            try await traceBranchCheck(Array(CommandLine.arguments.dropFirst(index + 1))); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--trace-fuzz-seed") {
            guard CommandLine.arguments.count > index + 1, let seed = UInt64(CommandLine.arguments[index + 1]) else {
                throw CheckError.failed("usage: darvis-selftest --trace-fuzz-seed <seed>")
            }
            try await traceFuzzCheck(count: nil, only: seed); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--trace-fuzz") {
            let count = CommandLine.arguments.count > index + 1 ? Int(CommandLine.arguments[index + 1]) : nil
            try await traceFuzzCheck(count: count, only: nil); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--trace-replay") {
            try await traceReplayCheck(CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : nil); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--trace-record") {
            try await traceRecordFixture(CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : nil); return
        }
        if try await runFirstMode(slot: 13) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--dictation-samples"), CommandLine.arguments.count > index + 1 {
            try await dictationSamples(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])); return
        }
        if try await runFirstMode(slot: 14) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--barge-fuzz-seed") {
            guard CommandLine.arguments.count > index + 1, let seed = UInt64(CommandLine.arguments[index + 1]) else {
                throw CheckError.failed("usage: darvis-selftest --barge-fuzz-seed <seed>")
            }
            try await bargeFuzzCheck(count: nil, only: seed); return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--barge-fuzz") {
            try await bargeFuzzCheck(count: CommandLine.arguments.count > index + 1 ? Int(CommandLine.arguments[index + 1]) : nil, only: nil); return
        }
        if try await runFirstMode(slot: 15) { return }
        if try await runFirstMode(slot: 16) { return }
        if try await runFirstMode(slot: 17) { return }
        if try await runFirstMode(slot: 18) { return }
        if try await runFirstMode(slot: 19) { return }
        if try await runFirstMode(slot: 20) { return }
        if try await runFirstMode(slot: 21) { return }
        if try await runFirstMode(slot: 22) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--work-receipt-render"), CommandLine.arguments.count > index + 1 {
            try await workReceiptCheck(render: URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)); return
        }
        if try await runFirstMode(slot: 23) { return }
        if try await runFirstMode(slot: 24) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--render-outbox"), CommandLine.arguments.count > index + 1 {
            try await MainActor.run { try renderPhoneOutbox(CommandLine.arguments[index + 1]) }; return
        }
        if try await runFirstMode(slot: 25) { return }
        if try await runFirstMode(slot: 26) { return }
        if try await runFirstMode(slot: 27) { return }
        if try await runFirstMode(slot: 28) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--write-approval-fixture"), CommandLine.arguments.count > index + 1 {
            let target = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            try Data(approvalFixture.utf8).write(to: target, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
            return
        }
        if try await runFirstMode(slot: 29) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--approval-rules-protection") {
            let folder = CommandLine.arguments.count > index + 1 ? URL(fileURLWithPath: CommandLine.arguments[index + 1]) : nil
            try await approvalRulesProtectionCheck(in: folder); return
        }
        if try await runFirstMode(slot: 30) { return }
        if try await runFirstMode(slot: 31) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--write-recovery-fixture"), CommandLine.arguments.count > index + 1 {
            let target = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            try Data(recoveryFixture.utf8).write(to: target, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
            return
        }
        if try await runFirstMode(slot: 32) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--write-codex-input-fixture"), CommandLine.arguments.count > index + 1 {
            let target = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            try Data(inputFixture.utf8).write(to: target, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
            return
        }
        if try await runFirstMode(slot: 33) { return }
        if let index = CommandLine.arguments.firstIndex(of: "--chrome-native-fixture"), CommandLine.arguments.count > index + 1 {
            try ChromeNativeBridge().run(portName: CommandLine.arguments[index + 1])
            return
        }
        if try await runFirstMode(slot: 34) { return }
        try await runDefaultSuite()
        print("DARVIS_SELFTEST_OK")
    }

    private static func defaultSuiteShard() throws -> (index: Int, total: Int)? {
        guard let raw = ProcessInfo.processInfo.environment["DARVIS_SELFTEST_SHARD"], !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let index = Int(parts[0]), let total = Int(parts[1]),
              total >= 1, index >= 1, index <= total else {
            throw CheckError.failed("invalid DARVIS_SELFTEST_SHARD=\(raw) (expected 1..N/N)")
        }
        return (index, total)
    }

    @MainActor private static func runDefaultSuite() async throws {
        let steps: [@MainActor () async throws -> Void] = [
            { try await secretVectorsCheck() },
            { try soulFileCheck() },
            { try await claudeProjectFolderCheck() },
            { try codingQuestionCheck() },
            { try await callRouteFixCheck() },
            { try await codexDeclineCheck() },
            { try await canvasBoardCheck() },
            { try canvasBoardBriefCheck() },
            { try canvasLayoutContextCheck() },
            { try await coreStoreAndProtocolCheck() },
            { try await taskPRFollowCheck() },
            { try await workReceiptWriteCheck() },
            { try await taskDetailCheck() },
            { try await prCICardCheck() },
            { try await chatStatusCardCheck() },
            { try await prLineNoteCheck() },
            { try await plateOffersCheck() },
            { try await triggersCheck() },
            { try await triggerReviewCheck() },
            { try await agentWaitsCheck() },
            { try await routineQuietCheck() },
            { try await routineHistoryCheck() },
            { try await goalsCheck() },
            { try await playbooksCheck() },
            { try redlineCheck() },
            { try redlineCallCheck() },
            { try await redlinePasteCheck() },
            { try canvasMarkCheck() },
            { try canvasTextMarkCheck() },
            { try await cardWorktreeCheck() },
            { try await taskIndexCheck() },
            { try detachedDockCheck() },
            { try await composerModeCheck() },
            { try audioPathCheck() },
            { try await planUsageCheck() },
            { try await screenLeaseCheck() },
            { try await screenLeaseReentryCheck() },
            { try await computerLeaseCheck() },
            { try turnDeadlineCheck() },
            { try await lunaConfirmLockCheck() },
            { try await lunaTimeoutCardCheck() },
            { try await lunaStaleAcceptCheck() },
            { try await lunaStopOverlapCheck() },
            { try await lunaToolsRanCheck() },
            { try await lunaFirstCheck() },
            { try await phoneRemoveThoughtCacheCheck() },
            { try await haloPluginsCheck() },
            { try await dictationCheck() },
            { try await secureFormCheck() },
            { try await chromeBridgeAuthCheck() },
            { try copyLintCheck() },
            // 일꾼 / 방울 out of visible strings, renamed Settings rows still found, canvas card status in Korean.
            { try uiWordsCheck() },
            { try holdToTalkCopyCheck() },
            { try phoneProjectionCheck() },
            { try await hungChildCheck() },
            { try protectedRootCheck() },
            { try await questionGateCheck() },
            { try await agentOutcomeCheck() },
            { try await crossReviewCheck() },
            { try await codingFanInCheck() },
            { try await compareRunCheck() },
            { try await localAskCheck() },
            { try await agentInboxCheck() },
            { try phoneTaskListCheck() },
            { try phoneDuoSplitCheck() },
            { try await phoneChatCardsCheck() },
            { try await agentPermissionCheck() },
            { try await agentHookAskDoneCheck() },
            { try await agentPushCheck() },
            { try await receivedResumeCheck() },
            { try await soulNoteCheck() },
            { try memoryTidyCheck() },
            { try await phoneOutboxCheck() },
            { try await agentWorkspaceCheck() },
            { try await agentControlPlaneCheck() },
            { try await externalConnectorsCheck() },
            { try await backgroundAXCheck() },
            { try await instantOrchestratorCheck() },
            { try await restorePointCheck() },
            { try await terminalHandoffCheck() },
            { try await replyFrameCheck() },
            { try phoneRecordFieldsCheck() },
            { try await publicPagePinCheck() },
            { try await designRulesCheck() },
            { try await canvasDiagramCheck() },
            { try await canvasDiagramExamplesCheck() },
            { try await instructionChangesKeepUnknownCheck() },
            { try await runningSessionsCheck() },
            { try await claudeSteerCheck() },
            { try await sessionAdoptCheck() },
            { try await liveCodexSessionsCheck() },
            { try await attentionCheck() },
            { try await darvisSelfCheck() },
            { try await scratchDefaultsCheck() },
        ]
        let shard = try defaultSuiteShard()
        for (idx, step) in steps.enumerated() {
            if let shard, idx % shard.total != shard.index - 1 { continue }
            try await step()
        }
    }

    private static func coreStoreAndProtocolCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let request = TaskRequest(kind: .codex, prompt: "  keep \nthis exact prompt  ", target: "Codex", projectPath: "/project")
        let first = try await store.submit(request)
        try require(first.prompt == request.prompt, "exact submitted prompt retained")
        let again = try await store.submit(request)
        let replayCount = await store.all().count
        try require(first.id == again.id && replayCount == 1, "replayed request is not duplicated")
        var conflict = request; conflict.prompt = "different"
        do { _ = try await store.submit(conflict); throw CheckError.failed("conflict accepted") }
        catch DarvisError.replayConflict { print("PASS: conflicting replay rejected") }
        _ = try await store.update(first.id, generation: first.generation, status: .running)
        let cancelled = try await store.cancel(first.id)
        try require(cancelled.generation > first.generation && cancelled.status == .cancelling, "cancel persists generation fence")
        do { _ = try await store.update(first.id, generation: first.generation, status: .completed); throw CheckError.failed("late completion accepted") }
        catch DarvisError.staleGeneration { print("PASS: late completion rejected") }
        _ = try await store.update(first.id, generation: cancelled.generation, status: .cancelled)
        do { _ = try await store.update(first.id, generation: cancelled.generation, status: .running); throw CheckError.failed("terminal resurrected") }
        catch DarvisError.invalidTransition { print("PASS: terminal task cannot restart") }
        try await store.withMigrationArchive { _ in
            do { _ = try await store.cancel(first.id); throw CheckError.failed("stop mark accepted during freeze") }
            catch MigrationPreparationFailure.frozen { print("PASS: refused stop mark reports the failure") }
        }
        try require(await store.get(first.id)?.keepGoing == nil, "a refused stop mark is not kept in memory only")
        try require(await store.cancel(first.id).keepGoing?.stopped == .stoppedByAlex, "stop on an ended task is saved")
        let second = try await store.submit(.init(kind: .launchApp, prompt: "메모 열어", target: "Notes"))
        let reopened = try TaskStore(directory: root)
        let recovered = await reopened.get(second.id)
        try require(await reopened.get(first.id)?.keepGoing?.stopped == .stoppedByAlex, "stop on an ended task survives a restart")
        try require(recovered?.status == .unknown && recovered?.prompt == second.prompt, "restart preserves prompt and marks unresolved work unknown")
        try require(HostClient.bundleID(for: "Notes; rm -rf") == nil && HostClient.bundleID(for: "Notes") != nil, "app launch uses exact allowlist")
        do {
            _ = try PairingEndpoint(host: "example.com", port: 18741, name: "Test", identity: UUID(), secret: Data(repeating: 0, count: 32))
            throw CheckError.failed("public endpoint accepted")
        } catch is CheckError { throw CheckError.failed("public endpoint accepted") }
        catch { print("PASS: public pairing endpoint rejected") }
        let corrupt = root.appendingPathComponent("corrupt")
        try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: corrupt.appendingPathComponent("tasks.json"))
        do { _ = try TaskStore(directory: corrupt); throw CheckError.failed("corrupt store silently replaced") }
        catch is DecodingError { print("PASS: corrupt record preserved and rejected") }
        try await protocolCheck(root: root)
        try await cancelCompletionCheck(root: root, completed: true)
        try await cancelCompletionCheck(root: root, completed: false)
        let gate = AppLaunchGate()
        var opened = false
        try require(gate.cancel() && !gate.dispatch { opened = true } && !opened,
                    "cancel before dispatch prevents opening an app")
        let dispatchedGate = AppLaunchGate()
        try require(dispatchedGate.dispatch {} && !dispatchedGate.cancel(),
                    "cancel after dispatch does not claim to undo app launch")
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("tasks.json").path)
        try require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                    "committed task snapshot is owner-readable only")
    }

    static func waitForTerminal(_ store: TaskStore, _ record: TaskRecord, seconds: TimeInterval) async throws -> TaskRecord {
        let deadline = Date().addingTimeInterval(seconds)
        var latest = record
        while Date() < deadline {
            if latest.status.isTerminal { return latest }
            try await Task.sleep(for: .milliseconds(50))
            latest = await store.get(record.id) ?? latest
        }
        return latest
    }

    static func protocolCheck(root: URL) async throws {
        let script = root.appendingPathComponent("fake-codex")
        let source = #"""
        #!/usr/bin/python3
        import json, sys
        for line in sys.stdin:
            value = json.loads(line)
            method = value.get('method')
            if method == 'initialized': continue
            if method == 'initialize': result = {'userAgent': 'synthetic'}
            elif method == 'thread/start':
                assert value['params'].get('permissions') == 'darvis' and 'sandbox' not in value['params']
                assert value['params']['approvalPolicy'] == 'on-request'
                result = {'thread': {'id': 'test-thread'}}
            elif method == 'turn/start': result = {'turn': {'id': 'test-turn'}}
            else: raise RuntimeError(method)
            print(json.dumps({'id': value['id'], 'result': result}), flush=True)
            if method == 'turn/start':
                print(json.dumps({'method': 'item/agentMessage/delta', 'params': {'threadId': 'test-thread', 'delta': 'Synthetic verified answer'}}), flush=True)
                print(json.dumps({'method': 'turn/completed', 'params': {'threadId': 'test-thread', 'turn': {'id': 'test-turn', 'status': 'completed'}}}), flush=True)
                break
        """#
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let support = root.appendingPathComponent("support")
        let traces = support.appendingPathComponent("traces", isDirectory: true)
        try FileManager.default.createDirectory(at: traces, withIntermediateDirectories: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Tests/TraceFixtures/codex-command.jsonl")
        if FileManager.default.fileExists(atPath: fixture.path) {
            for index in 0..<8 {
                try FileManager.default.copyItem(at: fixture, to: traces.appendingPathComponent("trace-\(index).jsonl"))
            }
        }
        let store = try TaskStore(directory: root.appendingPathComponent("protocol"))
        let client = HostClient(store: store, codexExecutable: script, allowedProjects: [root], approvalDirectory: support)
        let request = TaskRequest(kind: .codex, prompt: "Synthetic input", target: "Codex", projectPath: root.path)
        let record = try await client.submit(request)
        await client.selectProject(root.appendingPathComponent("another-project"))
        let latest = try await waitForTerminal(store, record, seconds: 30)
        let detail = "status=\(latest.status.rawValue) result=\(latest.result ?? "-") error=\(latest.error ?? "-") thread=\(latest.threadID ?? "-") progress=\(latest.progress)"
        try require(latest.status == .completed && latest.result == "Synthetic verified answer" && latest.threadID == "test-thread",
                    "stdio handshake, scoped request, streamed result and actual completion event (\(detail))")
        try require(latest.status == .completed, "accepted task survives a project selection change")
        await client.selectProject(root)
        let replay = try await client.submit(request)
        let finalCount = await store.all().count
        try require(replay.id == record.id && finalCount == 1, "completed request replay does not launch a new executor")
    }

    static func cancelCompletionCheck(root: URL, completed: Bool) async throws {
        let directory = root.appendingPathComponent(completed ? "completion-race" : "interrupt-race")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("fake-codex")
        let source = #"""
        #!/usr/bin/python3
        import json, sys, signal, time, os
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open('executor.pid', 'w') as f: f.write(str(os.getpid()))
        for line in sys.stdin:
            value = json.loads(line)
            method = value.get('method')
            if method == 'initialized': continue
            if method == 'initialize': result = {}
            elif method == 'thread/start': result = {'thread': {'id': 'race-thread'}}
            elif method == 'turn/start': result = {'turn': {'id': 'race-turn'}}
            elif method == 'turn/interrupt': result = {}
            else: raise RuntimeError(method)
            print(json.dumps({'id': value['id'], 'result': result}), flush=True)
            if method == 'turn/start':
                print(json.dumps({'method': 'item/agentMessage/delta', 'params': {'threadId': 'race-thread', 'turnId': 'race-turn', 'delta': 'Preserved completion'}}), flush=True)
            if method == 'turn/interrupt':
                print(json.dumps({'method': 'turn/completed', 'params': {'threadId': 'race-thread', 'turn': {'id': 'race-turn', 'status': 'FINAL_STATUS'}}}), flush=True)
                time.sleep(30)
                break
        """#.replacingOccurrences(of: "FINAL_STATUS", with: completed ? "completed" : "interrupted")
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: directory.appendingPathComponent("store"))
        let client = HostClient(store: store, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory.appendingPathComponent("store"))
        let record = try await client.submit(.init(kind: .codex, prompt: "Race fixture", projectPath: directory.path))
        var latest = record
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(30))
            latest = await store.get(record.id) ?? latest
            if latest.turnID != nil { break }
        }
        try require(latest.turnID == "race-turn", "synthetic turn acknowledged before cancel")
        _ = try await client.cancel(record.id)
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(30))
            latest = await store.get(record.id) ?? latest
            if latest.status.isTerminal { break }
        }
        if completed {
            try require(latest.status == .completed && latest.result == "Preserved completion" && latest.generation == 1,
                        "completion racing cancellation preserves confirmed result without stranding")
        } else {
            try require(latest.status == .cancelled && latest.generation == 1,
                        "interruption acknowledgement resolves cancellation")
        }
        let pidText = try String(contentsOf: directory.appendingPathComponent("executor.pid"), encoding: .utf8)
        guard let pid = Int32(pidText) else { throw CheckError.failed("invalid synthetic PID") }
        try require(Darwin.kill(pid, 0) == -1 && errno == ESRCH, "owned executor ignoring SIGTERM is reaped")
    }
}
