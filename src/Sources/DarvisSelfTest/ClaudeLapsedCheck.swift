import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func claudeLapsedAcceptChecks() async throws {
        var failed: [String] = []
        await claudeLapsedCase(&failed, "host-expired") { context in
            try await claudeSleep(until: context.due - 0.5)
            let dir = context.dir, held = ClaudeLapsedFlag()
            await context.host.setAfterApprovalClaimed {
                for _ in 0..<500 {
                    if (try? claudeWireLog(dir))?.contains(where: { $0["behavior"] as? String == "deny" }) == true { await held.set(); return }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            let decision = await context.decide()
            await context.host.setAfterApprovalClaimed(nil)
            try require(await held.value, "host-expired: the accept reached the session only after the expiry's deny")
            try await context.requireLapsed(decision, label: "host-expired")
        }
        await claudeLapsedCase(&failed, "host-held", seed: claudeLapsedSeed(dispatch: 1100...1300), reaches: "claude.dispatch") { context in
            try await claudeSleep(until: context.due - 0.7)
            let decision = await context.decide()
            try requireReached("claude.dispatch", decision, due: context.due)
            try require(decision.ended - decision.called >= 0.6, "host-held: refused after the dispatch hold, not at the first check (\(decision.ended - decision.called) s)")
            try await context.requireLapsed(decision, label: "host-held")
            let deny = (try claudeWireLog(context.dir).first?["t"] as? Double) ?? 0
            try require(deny >= context.due - 0.25 && deny <= decision.ended,
                        "host-held: the deny came from the expiry, during the hold (\(deny - context.due) s after the window)")
        }
        await claudeLapsedCase(&failed, "host-write-gap", seed: claudeLapsedSeed(write: 2000...2400), reaches: "claude.write") { context in
            try await claudeSleep(until: context.due - 1.7)
            let decision = await context.decide()
            try requireReached("claude.write", decision, due: context.due)
            try require(decision.ended - decision.called >= 1.9, "host-write-gap: refused in the write path, not before it (\(decision.ended - decision.called) s)")
            try await context.requireLapsed(decision, label: "host-write-gap")
            let deny = (try claudeWireLog(context.dir).first?["t"] as? Double) ?? 0
            try require(deny >= decision.called + 1.9, "host-write-gap: the deny came from the expiry after the stall (\(deny - decision.called) s)")
        }
        try require(failed.isEmpty, "lapsed accept cases all pass (failed: \(failed.joined(separator: ", ")))")
    }

    private static func claudeLapsedSeed(dispatch: ClosedRange<Int>? = nil, write: ClosedRange<Int>? = nil) -> UInt64 {
        let faults = TimingFaults()
        func fits(_ point: String, _ range: ClosedRange<Int>?) -> Bool {
            let delay = faults.delay(point)
            guard let range else { return delay == nil }
            return delay.map { $0 >= .milliseconds(range.lowerBound) && $0 <= .milliseconds(range.upperBound) } ?? false
        }
        for seed in UInt64(1)... {
            faults.configure(seed: seed, maximumMilliseconds: 4000)
            if faults.delay("host.decide") == nil, faults.delay("claude.expire") == nil,
               fits("claude.dispatch", dispatch), fits("claude.write", write) { return seed }
        }
        return 0
    }

    private static func claudeLapsedCase(_ failed: inout [String], _ name: String, seed: UInt64? = nil, reaches point: String? = nil,
                                         _ body: (ClaudeLapsedContext) async throws -> Void) async {
        defer { if seed != nil { TimingFaults.shared.configure(seed: nil) } }
        for attempt in 1...3 {
            if let seed { TimingFaults.shared.configure(seed: seed, maximumMilliseconds: 4000) }
            do {
                try await claudeLapsedRun(body)
                print("PASS: lapsed accept \(name)")
                return
            } catch let missed as ClaudeLapsedMissed where attempt < 3 {
                print("note: lapsed accept \(name): \(missed.text) on a loaded Mac; try \(attempt + 1) of 3")
            } catch {
                print("FAIL: lapsed accept \(name): \(error)")
                failed.append(name)
                return
            }
        }
    }

    private static func requireReached(_ point: String, _ decision: ClaudeLapsedContext.Decision, due: Double) throws {
        guard TimingFaults.shared.visits(point) == 0 else { return }
        try require(decision.ended >= due, "an accept refused before \(point) is refused only once its window has ended (refused \(String(format: "%.2f", due - decision.ended)) s before the end)")
        throw ClaudeLapsedMissed(text: "the accept was refused \(String(format: "%.2f", decision.ended - decision.called)) s after the tap, "
                                 + "before reaching \(point) (\(decision.error.map { "\($0)" } ?? "no error"))")
    }

    private static func claudeLapsedRun(_ body: (ClaudeLapsedContext) async throws -> Void) async throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-lapsed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        guard let real = realpath(made.path, nil) else { throw CheckError.failed("temp dir path") }
        defer { free(real) }
        let dir = URL(fileURLWithPath: String(cString: real))
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("fixture.py")
        try Data(claudeWaitFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: dir.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [dir], claudeExecutable: script,
                              approvalDirectory: dir.appendingPathComponent("store"), keepGoing: false, claudeApprovalWindow: .seconds(2))
        let task = try await host.submit(claudeRequest("lapsed", project: dir))
        defer { Task { _ = try? await host.cancel(task.id) } }
        var shown: CodexApprovalRequest?, seenAt = 0.0
        for _ in 0..<500 {
            if let current = await store.get(task.id), current.status == .awaitingApproval, let approval = current.pendingApproval {
                shown = approval; seenAt = Date().timeIntervalSince1970; break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let shown else { throw CheckError.failed("approval card shown: \(await store.get(task.id)?.status.rawValue ?? "missing")") }
        try require(shown.command == "touch " + dir.appendingPathComponent("marker").path, "the card shows the requested command")
        let sent = try claudeWireLog(dir)
        let expiryOnly = sent.isEmpty || (sent.count == 1 && sent[0]["request_id"] as? String == "perm1" && sent[0]["behavior"] as? String == "deny")
        if seenAt >= shown.expiresAt.timeIntervalSince1970, expiryOnly {
            throw ClaudeLapsedMissed(text: "the card was first seen \(String(format: "%.2f", seenAt - shown.expiresAt.timeIntervalSince1970)) s "
                                     + "after its window ended (\(sent.isEmpty ? "nothing sent yet" : "the expiry's deny sent"))")
        }
        try require(sent.isEmpty, "while the card is shown nothing was sent")
        let context = ClaudeLapsedContext(dir: dir, store: store, host: host, task: task.id, approval: shown,
                                          due: shown.expiresAt.timeIntervalSince1970, watch: ClaudeStatusWatch())
        try await body(context)
    }
}

private struct ClaudeLapsedMissed: Error, CustomStringConvertible {
    let text: String
    var description: String { text }
}

private actor ClaudeLapsedFlag {
    var value = false
    func set() { value = true }
}

private actor ClaudeStatusWatch {
    var seen: [TaskStatus] = []
    func add(_ status: TaskStatus) { if seen.last != status { seen.append(status) } }
}

private struct ClaudeLapsedContext {
    let dir: URL, store: TaskStore, host: HostClient, task: UUID, approval: CodexApprovalRequest, due: Double, watch: ClaudeStatusWatch
    var markerExists: Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("marker").path) }

    struct Decision { let called: Double, ended: Double, error: Error?, submission: CodexApprovalSubmission }

    func decide() async -> Decision {
        let store = store, task = task, watch = watch
        Task {
            for _ in 0..<2000 {
                guard let status = await store.get(task)?.status else { return }
                await watch.add(status)
                if status.isTerminal { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        let called = Date().timeIntervalSince1970
        let submission = CodexApprovalSubmission(approval: approval, decision: .accept)
        do {
            _ = try await host.decideApproval(task, submission: submission)
            return Decision(called: called, ended: Date().timeIntervalSince1970, error: nil, submission: submission)
        } catch {
            return Decision(called: called, ended: Date().timeIntervalSince1970, error: error, submission: submission)
        }
    }

    func requireLapsed(_ decision: Decision, label: String) async throws {
        guard let error = decision.error else { throw CheckError.failed("\(label): the late accept was not refused") }
        guard case DarvisError.approvalLapsed = error else { throw CheckError.failed("\(label): refused as a lapsed decision, not \(error)") }
        var record: TaskRecord?
        while Date().timeIntervalSince1970 < decision.called + 15 {
            if let current = await store.get(task), current.status.isTerminal { record = current; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(50))
        let seen = await watch.seen
        try require(!seen.contains(.cancelled) && !seen.contains(.cancelling), "\(label): the task was never cancelled (seen \(seen.map(\.rawValue)))")
        guard let record else { throw CheckError.failed("\(label): the task did not end within 15 s (\(seen.map(\.rawValue)))") }
        try require(record.status == .completed && record.result == "FINAL lapsed",
                    "\(label): the task completed with Claude Code's final answer (\(record.status.rawValue) \(record.error ?? ""))")
        let log = try claudeWireLog(dir)
        try require(log.count == 1 && log[0]["request_id"] as? String == "perm1" && log[0]["behavior"] as? String == "deny",
                    "\(label): Claude Code got exactly one answer, a deny for perm1 (\(log.map { $0["behavior"] as? String ?? "?" }))")
        try require(!markerExists, "\(label): the tool did not run")
        let exchange = record.approvalHistory?.first { $0.submission.requestID == decision.submission.requestID }
        try require(exchange?.lapsed == true && exchange?.sentAt == nil,
                    "\(label): the history records the allow as not sent (lapsed \(exchange?.lapsed.map { "\($0)" } ?? "nil"), sent \(exchange?.sentAt != nil))")
        do { _ = try await host.decideApproval(task, submission: decision.submission); throw CheckError.failed("\(label): a resend was accepted") }
        catch DarvisError.approvalLapsed {}
        try require(TaskStore.settledForMigration(record), "\(label): the task is not left busy for a migration")
    }
}
