import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func approvalRacesCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-approval-races-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root); TimingFaults.shared.setHooks(hold: nil, note: nil) }
        try await approvalDecideRules(root: root)
        print("PASS: approval decide rules (claim clock, send outcome, session wait)")
        let codex = root.appendingPathComponent("approval-fixture")
        try Data(approvalFixture.utf8).write(to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path)
        var failed: [String] = []
        func run(_ name: String, _ body: () async throws -> Void) async {
            do { try await body(); print("PASS: \(name)") }
            catch { print("FAIL: \(name): \(error)"); failed.append(name) }
            TimingFaults.shared.setHooks(hold: nil, note: nil)
        }
        await run("codex decision racing serverRequest/resolved lapses alone") { try await codexResolvedRace(root: root, script: codex) }
        await run("codex decision claimed in time is delivered after the window") { try await codexLateClaim(root: root, script: codex) }
        await run("항상 허용 on a full rule list is refused before anything is sent") { try await alwaysAllowFull(root: root, script: codex) }
        await run("claude card arriving while the expired one is cleared is shown") { try await claudeNextCardRace(root: root) }
        try require(failed.isEmpty, "approval races all pass (failed: \(failed.joined(separator: ", ")))")
        print("DARVIS_APPROVAL_RACES_OK")
    }

    private static func approvalDecideRules(root: URL) async throws {
        let now = Date()
        var record = TaskRecord(kind: .codex, title: "rules", prompt: "rules", target: "Codex", status: .awaitingApproval)
        let approval = CodexApprovalRequest(kind: .command, command: "swift test", cwd: "/tmp", expiresAt: now.addingTimeInterval(0.1))
        record.pendingApproval = approval
        let submission = CodexApprovalSubmission(approvalID: approval.id, decision: .accept)
        try require(ApprovalDecide.claim(record, generation: 0, submission: submission, now: now) == .open(approval),
                    "a claim 0.1 s before expiresAt is open")
        try require(ApprovalDecide.claim(record, generation: 0, submission: submission, now: now.addingTimeInterval(0.1)) == .closed,
                    "a claim at expiresAt is closed")
        try require(ApprovalDecide.sent(error: DarvisError.approvalLapsed) == .lapsed && ApprovalDecide.sent(error: DarvisError.staleGeneration) == .notSentStop
                    && ApprovalDecide.sent(error: DarvisError.transport("x")) == .unknownStop && ApprovalDecide.sent(error: nil) == .delivered,
                    "send outcomes map")
        try require(ApprovalDecide.sessionWait(expiresAt: now.addingTimeInterval(600), now: now) == 630
                    && ApprovalDecide.sessionWait(expiresAt: now.addingTimeInterval(-5), now: now) == 25,
                    "the session waits past the card's window by the claim grace")
        let store = try TaskStore(directory: root.appendingPathComponent("rules-store"))
        let task = try await store.submit(.init(kind: .codex, prompt: "rules"))
        _ = try await store.update(task.id, generation: 0, status: .running)
        try await store.awaitApproval(task.id, generation: 0, approval: .init(kind: .command, command: "swift test", cwd: "/tmp", expiresAt: now.addingTimeInterval(-1)))
        await store.setClock { Date().addingTimeInterval(-600) }
        let shown = await store.get(task.id)!.pendingApproval!
        let decision = CodexApprovalSubmission(approval: shown, decision: .accept)
        try require(try await store.claimApproval(task.id, generation: 0, submission: decision), "the store's clock decides the claim")
        try await store.markApprovalLapsed(task.id, requestID: decision.requestID)
        let lapsed = await store.get(task.id)!
        try require(lapsed.approvalHistory?.first?.lapsed == true && lapsed.approvalHistory?.first?.sentAt == nil, "the lapse is recorded")
        do { _ = try await store.claimApproval(task.id, generation: 0, submission: decision); throw CheckError.failed("a resend of a lapsed decision was taken") }
        catch DarvisError.approvalLapsed {}
        try require(TaskStore.settledForMigration(lapsed), "a lapsed decision holds nothing for a migration")
        let reopened = try TaskStore(directory: root.appendingPathComponent("rules-store"))
        try require(await reopened.get(task.id)?.approvalHistory?.first?.unconfirmed != true, "a restart does not call a lapsed decision maybe-delivered")
    }

    private static func codexHost(_ root: URL, _ name: String, script: URL, window: Duration = .seconds(600)) throws -> (HostClient, TaskStore, URL) {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try TaskStore(directory: directory.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory],
                              approvalDirectory: directory.appendingPathComponent("rules"), claudeApprovalWindow: window)
        return (host, store, directory)
    }

    private static func codexResolvedRace(root: URL, script: URL) async throws {
        let (host, store, directory) = try codexHost(root, "resolved-race", script: script)
        let task = try await host.submit(.init(kind: .codex, prompt: "resolved", target: "Codex", projectPath: directory.path))
        defer { Task { _ = try? await host.cancel(task.id) } }
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("no card: \(waiting.error ?? "")") }
        let seen = RaceNotes()
        TimingFaults.shared.setHooks(hold: nil, note: { point, id in Task { await seen.add(point, id) } })
        await host.setAfterApprovalClaimed {
            do { try Data().write(to: directory.appendingPathComponent("trigger")) }
            catch { print("FAIL: trigger not written: \(error)"); return }
            _ = await seen.wait("host.approval.resolved", approval.id, seconds: 5)
        }
        let submission = CodexApprovalSubmission(approval: approval, decision: .accept)
        var refusal: Error?
        do { _ = try await host.decideApproval(task.id, submission: submission) } catch { refusal = error }
        await host.setAfterApprovalClaimed(nil)
        try require(await seen.contains("host.approval.resolved", approval.id), "the resolve reached the host between the claim and the send")
        guard case DarvisError.approvalLapsed? = refusal else { throw CheckError.failed("refused as lapsed, not \(refusal.map { "\($0)" } ?? "accepted")") }
        try await Task.sleep(for: .milliseconds(300))
        let after = await store.get(task.id)
        try require(after?.status == .running, "the task goes on, not cancelled (\(after?.status.rawValue ?? "missing"))")
        let exchange = after?.approvalHistory?.first { $0.submission.requestID == submission.requestID }
        try require(exchange?.lapsed == true && exchange?.sentAt == nil, "the history says not sent, never an allow waiting to be confirmed")
        try require(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("replies.jsonl").path), "nothing reached Codex")
        do { _ = try await host.decideApproval(task.id, submission: submission); throw CheckError.failed("a resend was accepted") }
        catch DarvisError.approvalLapsed {}
        try require(TaskStore.settledForMigration(after!), "the task holds nothing for a migration")
    }

    private static func codexLateClaim(root: URL, script: URL) async throws {
        let (host, store, directory) = try codexHost(root, "late-claim", script: script, window: .seconds(3))
        let task = try await host.submit(.init(kind: .codex, prompt: "command", target: "Codex", projectPath: directory.path))
        defer { Task { _ = try? await host.cancel(task.id) } }
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("no card: \(waiting.error ?? "")") }
        try require(approval.expiresAt.timeIntervalSinceNow < 4, "the card has the host's 3 s window")
        await host.setAfterApprovalClaimed { try? await claudeSleep(until: approval.expiresAt.timeIntervalSince1970 + 0.3) }
        let submission = CodexApprovalSubmission(approval: approval, decision: .accept)
        var refusal: Error?
        do { _ = try await host.decideApproval(task.id, submission: submission) } catch { refusal = error }
        await host.setAfterApprovalClaimed(nil)
        try require(refusal == nil, "the decision claimed in time is delivered (\(refusal.map { "\($0)" } ?? ""))")
        try require(await fileAppears(directory.appendingPathComponent("effect")), "Codex got the allow")
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try require(done.status == .completed, "the task completes (\(done.status.rawValue) \(done.error ?? ""))")
        try require(done.approvalHistory?.first?.sentAt != nil, "the history says sent")
    }

    private static func alwaysAllowFull(root: URL, script: URL) async throws {
        let folder = root.appendingPathComponent("rules-full")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rules = try ApprovalRules(directory: folder.appendingPathComponent("rules"))
        for index in 0..<ApprovalRules.limit { try await rules.addManual(kind: .command, command: "echo r\(index)", folder: folder) }
        let (host, store, directory) = try codexHost(root, "rules-full", script: script)
        let task = try await host.submit(.init(kind: .codex, prompt: "command", target: "Codex", projectPath: directory.path))
        defer { Task { _ = try? await host.cancel(task.id) } }
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("no card: \(waiting.error ?? "")") }
        var refusal: Error?
        do { _ = try await host.decideApproval(task.id, submission: CodexApprovalSubmission(approval: approval, decision: .acceptAlways)) }
        catch { refusal = error }
        try require(refusal?.localizedDescription == ApprovalRules.fullRefusal, "refused with the full-list line (\(refusal.map { "\($0)" } ?? "accepted"))")
        try require(ApprovalDecide.refusedBeforeClaim(refusal!) && ApprovalDecide.refusedBeforeClaim(DarvisError.transport(ApprovalRules.fullRefusal)),
                    "the app reads it as refused before the claim")
        try await Task.sleep(for: .milliseconds(300))
        try require(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("replies.jsonl").path), "nothing reached Codex")
        let after = await store.get(task.id)
        try require(after?.status == .awaitingApproval && after?.pendingApproval?.id == approval.id && (after?.approvalHistory ?? []).isEmpty,
                    "the card stays pending, nothing recorded")
        _ = try await host.decideApproval(task.id, submission: CodexApprovalSubmission(approval: approval, decision: .accept))
        try require(await fileAppears(directory.appendingPathComponent("effect")), "a one-time allow still works")
    }

    private static func claudeNextCardRace(root: URL) async throws {
        let directory = root.appendingPathComponent("next-card")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let real = realpath(directory.path, nil) else { throw CheckError.failed("temp dir path") }
        let dir = URL(fileURLWithPath: String(cString: real)); free(real)
        let script = dir.appendingPathComponent("fixture.py")
        try Data(claudeWaitFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: dir.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [dir], claudeExecutable: script,
                              approvalDirectory: dir.appendingPathComponent("store"), keepGoing: false, claudeApprovalWindow: .milliseconds(1500))
        let task = try await host.submit(claudeRequest("relapse", project: dir))
        defer { Task { _ = try? await host.cancel(task.id) } }
        let first = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let cardA = first.pendingApproval else { throw CheckError.failed("no first card: \(first.error ?? "")") }
        let seen = RaceNotes()
        TimingFaults.shared.setHooks(hold: { point, id in
            guard point == "host.approval.resolve", id == cardA.id else { return }
            _ = await seen.waitOther("host.approval.answered", than: cardA.id, seconds: 2.5)
        }, note: { point, id in Task { await seen.add(point, id) } })
        var cardB: CodexApprovalRequest?
        for _ in 0..<1000 {
            if let current = await store.get(task.id) {
                if let pending = current.pendingApproval, pending.id != cardA.id { cardB = pending; break }
                if current.status.isTerminal { break }
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let unshown = await seen.contains("host.approval.unshown")
        guard let cardB else {
            throw CheckError.failed("the second card was never shown (backstop deny: \(unshown); \(await store.get(task.id)?.status.rawValue ?? "missing"))")
        }
        try require(cardB.command == "touch " + dir.appendingPathComponent("marker").path + "2", "the second card is Claude Code's second ask")
        _ = try await host.decideApproval(task.id, submission: CodexApprovalSubmission(approval: cardB, decision: .decline))
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try require(done.status == .completed && done.result == "FINAL relapse", "the task finishes (\(done.status.rawValue) \(done.error ?? ""))")
    }
}

private func fileAppears(_ file: URL) async -> Bool {
    for _ in 0..<250 {
        if FileManager.default.fileExists(atPath: file.path) { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

private actor RaceNotes {
    private var seen: [(String, UUID)] = []
    func add(_ point: String, _ id: UUID) { seen.append((point, id)) }
    func contains(_ point: String, _ id: UUID? = nil) -> Bool { seen.contains { $0.0 == point && (id == nil || $0.1 == id) } }
    func wait(_ point: String, _ id: UUID, seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if contains(point, id) { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return false
    }
    func waitOther(_ point: String, than id: UUID, seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if seen.contains(where: { $0.0 == point && $0.1 != id }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
