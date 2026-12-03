import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func claudeInactivityChecks() async throws {
        var failed: [String] = []
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        let script = try await claudeWarmFake(in: made)
        await claudeWaitCase(&failed, script, "stream") { context in
            try await context.waitEnd(30)
            let completed = await context.probe.completedAt
            try require(completed != nil, "long streaming: a task that keeps talking completes (ended with: \(await context.probe.failure?.message ?? "no result"))")
            try require(completed! - context.started >= 12, "long streaming: ran ≥12 s on a 1 s timeout")
        }
        await claudeWaitCase(&failed, script, "accept-continue", timeout: .seconds(2)) { context in
            let asked = try await context.holdApproval()
            try await claudeSleep(until: asked.at + 4)
            try await context.requirePending("accept-continue: still waiting 4 s into the approval")
            let decided = Date().timeIntervalSince1970
            try await context.session.decideApproval(.init(approvalID: asked.request.id, decision: .accept), gate: AppLaunchGate())
            try await context.waitEnd(15)
            try require(await context.probe.completedAt != nil,
                        "accept-continue: completes after a 4 s approval (ended with: \(await context.probe.failure?.message ?? "no result"))")
            try context.requireAllowLog(after: decided, label: "accept-continue")
        }
        await claudeWaitCase(&failed, script, "accept-silence") { context in
            let asked = try await context.holdApproval()
            try await claudeSleep(until: asked.at + 2)
            try await context.requirePending("accept-silence: still waiting 2 s into the approval")
            let decided = Date().timeIntervalSince1970
            try await context.session.decideApproval(.init(approvalID: asked.request.id, decision: .accept), gate: AppLaunchGate())
            try await context.requireTimeout(after: decided, label: "accept-silence: silence after the decision")
            try context.requireAllowLog(after: decided, label: "accept-silence")
        }
        await claudeWaitCase(&failed, script, "stream-approval") { context in
            let asked = try await context.holdApproval()
            try await claudeSleep(until: asked.at + 5)
            try await context.requirePending("stream-approval: no failure 5 s into the approval")
            let decided = Date().timeIntervalSince1970
            try await context.session.decideApproval(.init(approvalID: asked.request.id, decision: .accept), gate: AppLaunchGate())
            try await context.requireTimeout(after: decided, label: "stream-approval: lines during the wait did not leave a short countdown")
            try context.requireAllowLog(after: decided, label: "stream-approval")
        }
        await claudeWaitCase(&failed, script, "expire", approvalWindow: .seconds(2)) { context in
            let asked = try await context.holdApproval()
            try await context.waitFor(12, "expire: approval resolved") { await context.probe.resolvedAt != nil }
            let resolved = await context.probe.resolvedAt!
            try require(resolved - asked.at >= 1.5 && resolved - asked.at <= 10, "expire: approval expired 1.5-10 s after the request (\(resolved - asked.at))")
            try await context.waitFor(15, "expire: the deny reached the fake") { (try? context.wireLog().count) == 1 }
            try await context.requireLateAcceptRefused(asked.request.id, label: "expire")
            try await context.requireTimeout(after: resolved, label: "expire: silence after the expiry")
            let log = try context.wireLog()
            try require(log.count == 1 && log[0]["request_id"] as? String == "perm1" && log[0]["behavior"] as? String == "deny"
                        && (log[0]["t"] as? Double ?? 0) >= asked.at + 1.5, "expire: one deny for the request, sent after the window")
            try require(!context.markerExists, "expire: the tool did not run")
        }
        await claudeWaitCase(&failed, script, "cancel") { context in
            let asked = try await context.holdApproval()
            try await context.waitFor(12, "cancel: approval resolved") { await context.probe.resolvedAt != nil }
            let resolved = await context.probe.resolvedAt!
            try await context.requireLateAcceptRefused(asked.request.id, label: "cancel")
            try await context.requireTimeout(after: resolved, label: "cancel: silence after the withdrawn approval")
            try require(try context.wireLog().isEmpty && !context.markerExists, "cancel: nothing sent on cancel and the tool did not run")
        }
        await claudeWaitCase(&failed, script, "stream-gap", slowSecondText: true) { context in
            try await context.waitEnd(30)
            try require(await context.probe.completedAt != nil,
                        "slow handler: a streaming task completes although one event took 0.7 s (ended with: \(await context.probe.failure?.message ?? "no result"))")
        }
        let seed = claudeDispatchSeed()
        TimingFaults.shared.configure(seed: seed, maximumMilliseconds: 4000)
        await claudeWaitCase(&failed, script, "expire-race", approvalWindow: .seconds(2)) { context in
            let asked = try await context.holdApproval()
            do {
                try await context.session.decideApproval(.init(approvalID: asked.request.id, decision: .accept), gate: AppLaunchGate())
                throw CheckError.failed("expire-race: an accept that outlived the window was sent")
            } catch is CheckError { throw CheckError.failed("expire-race: an accept that outlived the window was sent") } catch {}
            try await context.requireTimeout(after: await context.probe.resolvedAt ?? 0, label: "expire-race: silence after the expiry")
            let log = try context.wireLog()
            try require(log.count == 1 && log[0]["behavior"] as? String == "deny" && !context.markerExists,
                        "expire-race: only the expiry's deny was sent and the tool did not run (\(context.wireSummary()))")
        }
        TimingFaults.shared.configure(seed: nil)
        await claudeWaitCase(&failed, script, "shown-expiry", approvalWindow: .seconds(2)) { context in
            let asked = try await context.holdApproval()
            let shown = asked.request.expiresAt.timeIntervalSince1970, due = asked.at + 2
            try require(shown >= due - 0.25 && shown <= due, "shown-expiry: the card's expiry is the real one (\(shown - due) s off)")
        }
        TimingFaults.shared.configure(seed: claudeLateAcceptSeed(), maximumMilliseconds: 4000)
        await claudeWaitCase(&failed, script, "late-accept", approvalWindow: .seconds(2)) { context in
            let asked = try await context.holdApproval()
            let due = asked.at + 2
            try await claudeSleep(until: due - 0.3)
            let called = Date().timeIntervalSince1970
            do {
                try await context.session.decideApproval(.init(approvalID: asked.request.id, decision: .accept), gate: AppLaunchGate())
                throw CheckError.failed("late-accept: an accept dispatched after the window was sent")
            } catch is CheckError { throw CheckError.failed("late-accept: an accept dispatched after the window was sent") } catch {}
            let threw = Date().timeIntervalSince1970
            try require(threw - called >= 0.6, "late-accept: refused at the dispatch, not at the entry check (\(threw - called) s)")
            try require(await context.probe.resolvedAt == nil, "late-accept: refused before the expiry ran")
            try require(try context.wireLog().isEmpty && !context.markerExists, "late-accept: nothing sent when it was refused")
            try await context.waitFor(10, "late-accept: approval resolved") { await context.probe.resolvedAt != nil }
            let resolved = await context.probe.resolvedAt!
            try await context.requireTimeout(after: resolved, label: "late-accept: silence after the expiry")
            let log = try context.wireLog()
            try require(log.count == 1 && log[0]["request_id"] as? String == "perm1" && log[0]["behavior"] as? String == "deny"
                        && (log[0]["t"] as? Double ?? 0) >= due - 0.25 && !context.markerExists,
                        "late-accept: only the expiry's deny was sent and the tool did not run (resolved at \(resolved), \(context.wireSummary()))")
        }
        TimingFaults.shared.configure(seed: nil)
        TimingFaults.shared.configure(seed: claudeWriteFreezeSeed(), maximumMilliseconds: 4000)
        await claudeWaitCase(&failed, script, "write-freeze", approvalWindow: .seconds(2), traced: true) { context in
            let asked = try await context.holdApproval()
            let due = asked.at + 2
            try await claudeSleep(until: due - 0.6)
            let called = Date().timeIntervalSince1970
            do {
                try await context.session.decideApproval(.init(approvalID: asked.request.id, decision: .accept), gate: AppLaunchGate())
                throw CheckError.failed("write-freeze: an accept whose window ended in the write path was sent")
            } catch is CheckError { throw CheckError.failed("write-freeze: an accept whose window ended in the write path was sent") } catch {}
            let threw = Date().timeIntervalSince1970
            try require(threw - called >= 0.8, "write-freeze: refused in the write path, not before it (\(threw - called) s)")
            try await context.waitFor(10, "write-freeze: approval resolved") { await context.probe.resolvedAt != nil }
            let resolved = await context.probe.resolvedAt!
            try await context.requireTimeout(after: resolved, label: "write-freeze: silence after the expiry")
            let log = try context.wireLog()
            try require(!log.contains { $0["behavior"] as? String == "allow" } && !context.markerExists, "write-freeze: no allow was written and the tool did not run")
            try require(log.count == 1 && log[0]["request_id"] as? String == "perm1" && log[0]["behavior"] as? String == "deny"
                        && (log[0]["t"] as? Double ?? 0) >= due - 0.25, "write-freeze: one deny for the request, sent after the window (\(context.wireSummary()))")
            let events = try context.traceEvents()
            try require(events.contains { $0.kind == .wireOut }, "write-freeze: the trace recorded the session's lines")
            try require(!events.contains { $0.kind == .approvalDispatch }
                        && !events.contains { $0.kind == .wireOut && ($0.text ?? "").contains("\"allow\"") && ($0.text ?? "").contains("perm1") },
                        "write-freeze: the trace records no dispatch and no allow line for the refused accept")
        }
        TimingFaults.shared.configure(seed: nil)
        await claudeWaitCase(&failed, script, "stream-silence") { context in
            try await context.waitEnd(15)
            guard let last = await context.probe.lastTextAt, let failure = await context.probe.failure else {
                throw CheckError.failed("stream-silence: the silent task was not ended")
            }
            try require(failure.message.contains("초과") && failure.at - last >= 0.8 && failure.at - last <= 10,
                        "stream-silence: \"초과\" 0.8-10 s after the last line (\(failure.at - last))")
        }
        await claudeWaitCase(&failed, script, "notices-only") { context in
            try await context.waitEnd(15)
            guard let last = await context.probe.lastTextAt, let failure = await context.probe.failure else {
                throw CheckError.failed("notices-only: a run sending only ui_invalidate notices was not ended")
            }
            try require(failure.message.contains("초과") && failure.at - last >= 0.8 && failure.at - last <= 10,
                        "notices-only: \"초과\" 0.8-10 s after the last text, notices did not extend it (\(failure.at - last))")
        }
        try require(failed.isEmpty, "inactivity timeout cases all pass (failed: \(failed.joined(separator: ", ")))")
    }

    private static func claudeDispatchSeed() -> UInt64 {
        let faults = TimingFaults()
        for seed in UInt64(1)... {
            faults.configure(seed: seed, maximumMilliseconds: 4000)
            if let delay = faults.delay("claude.dispatch"), delay >= .milliseconds(1300), delay <= .milliseconds(1700),
               faults.delay("claude.expire") == nil, faults.delay("claude.write") == nil { return seed }
        }
        return 0
    }

    private static func claudeLateAcceptSeed() -> UInt64 {
        let faults = TimingFaults()
        for seed in UInt64(1)... {
            faults.configure(seed: seed, maximumMilliseconds: 4000)
            if let dispatch = faults.delay("claude.dispatch"), dispatch >= .milliseconds(700), dispatch <= .milliseconds(900),
               let expire = faults.delay("claude.expire"), expire >= .milliseconds(1700), expire <= .milliseconds(2300),
               faults.delay("claude.write") == nil { return seed }
        }
        return 0
    }

    private static func claudeWriteFreezeSeed() -> UInt64 {
        let faults = TimingFaults()
        for seed in UInt64(1)... {
            faults.configure(seed: seed, maximumMilliseconds: 4000)
            if faults.delay("claude.dispatch") == nil, faults.delay("claude.expire") == nil,
               let write = faults.delay("claude.write"), write >= .milliseconds(900), write <= .milliseconds(1100) { return seed }
        }
        return 0
    }

    private static func claudeWarmFake(in dir: URL) async throws -> URL {
        let script = dir.appendingPathComponent("fixture.py")
        try Data(claudeWaitFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var warm = ChildProcess.Command(executable: script, arguments: ["--session-id", "warm"],
                                        environment: SealedEnvironment.build(for: .claude), input: Data())
        warm.directory = dir
        _ = await ChildProcess.executeLocal(warm, timeout: 60)
        return script
    }

    private static func claudeWaitCase(_ failed: inout [String], _ script: URL, _ mode: String, approvalWindow: Duration = .seconds(600),
                                       timeout: Duration = .seconds(1),
                                       slowSecondText: Bool = false, traced: Bool = false, _ body: (ClaudeWaitContext) async throws -> Void) async {
        for attempt in 1...3 {
            do {
                try await claudeWaitRun(script, mode, approvalWindow: approvalWindow, timeout: timeout, slowSecondText: slowSecondText,
                                        traced: traced, body)
                print("PASS: inactivity case \(mode)\(slowSecondText ? " (slow handler)" : "")")
                return
            } catch ClaudeWaitSlowLaunch.beforeInit where attempt < 3 {
                print("note: inactivity case \(mode) timed out before init on a loaded Mac; try \(attempt + 1) of 3")
            } catch {
                print("FAIL: inactivity case \(mode): \(error)")
                failed.append(mode)
                return
            }
        }
    }

    private static func claudeWaitRun(_ script: URL, _ mode: String, approvalWindow: Duration, timeout: Duration, slowSecondText: Bool, traced: Bool,
                                       _ body: (ClaudeWaitContext) async throws -> Void) async throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-wait-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        guard let real = realpath(made.path, nil) else { throw CheckError.failed("temp dir path") }
        defer { free(real) }
        let dir = URL(fileURLWithPath: String(cString: real))
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = ClaudeWaitProbe(slowSecondText: slowSecondText)
        let trace: UUID? = traced ? UUID() : nil
        if traced { TraceRecorder.shared.configure(directory: dir.appendingPathComponent("traces"), enabled: true) }
        defer { if traced { TraceRecorder.shared.flush(); TraceRecorder.shared.configure(directory: nil, enabled: nil) } }
        let session = ClaudeSession(executable: script, project: dir, prompt: mode, sessionID: UUID().uuidString.lowercased(), resume: false,
                                    timeout: timeout, approvalWindow: approvalWindow, logDirectory: dir, trace: trace) { await probe.accept($0) }
        let context = ClaudeWaitContext(dir: dir, probe: probe, session: session, started: Date().timeIntervalSince1970, trace: trace)
        await session.start()
        do { try await body(context) } catch {
            await session.cancel(); _ = try? await context.waitEnd(10)
            if await probe.startedAt == nil, await probe.failure?.message.contains("초과") == true { throw ClaudeWaitSlowLaunch.beforeInit }
            throw error
        }
        await session.cancel()
        try await context.waitEnd(10)
    }
}

private enum ClaudeWaitSlowLaunch: Error { case beforeInit }

private struct ClaudeWaitContext {
    let dir: URL, probe: ClaudeWaitProbe, session: ClaudeSession, started: Double, trace: UUID?
    var markerExists: Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("marker").path) }

    func waitFor(_ seconds: Double, _ label: String, _ condition: () async -> Bool) async throws {
        let end = Date().timeIntervalSince1970 + seconds
        while Date().timeIntervalSince1970 < end {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("\(label) (waited \(seconds) s; failure: \(await probe.failure?.message ?? "none"))")
    }

    func waitEnd(_ seconds: Double) async throws { try await waitFor(seconds, "session ended") { await probe.ended } }

    func wireLog() throws -> [[String: Any]] { try claudeWireLog(dir) }

    func wireSummary() -> String {
        let entries = ((try? wireLog()) ?? []).map { "\($0["behavior"] as? String ?? "?") at \($0["t"] as? Double ?? 0)" }
        return "wire.log: [\(entries.joined(separator: ", "))], marker: \(markerExists)"
    }

    func traceEvents() throws -> [TraceEvent] {
        guard let trace else { throw CheckError.failed("trace events of an untraced case") }
        TraceRecorder.shared.flush()
        return try TraceRecorder.read(TraceRecorder.shared.file(for: trace)).events
    }

    func requirePending(_ label: String) async throws {
        let ended = await probe.ended, resolved = await probe.resolvedAt
        try require(!ended && resolved == nil, label)
    }

    func holdApproval() async throws -> (request: CodexApprovalRequest, at: Double) {
        try await waitFor(10, "approval card shown") { await probe.approval != nil }
        let asked = await probe.approval!
        try require(asked.request.command == "touch " + dir.appendingPathComponent("marker").path, "the card shows the requested command")
        try await claudeSleep(until: asked.at + 1)
        try await requirePending("1 s into the approval it is still pending")
        try require(try wireLog().isEmpty && !markerExists, "while pending nothing was sent and the tool did not run")
        return asked
    }

    func requireTimeout(after time: Double, label: String) async throws {
        try await waitFor(15, label) { await probe.ended }
        guard let failure = await probe.failure else { throw CheckError.failed("\(label): ended without a failure") }
        let gap = failure.at - time
        try require(failure.message.contains("초과") && gap >= 0.8 && gap <= 10, "\(label): \"초과\" 0.8-10 s later (\(gap))")
    }

    func requireAllowLog(after decided: Double, label: String) throws {
        let log = try wireLog()
        let input = log.first?["updatedInput"] as? [String: Any]
        try require(log.count == 1 && log[0]["request_id"] as? String == "perm1" && log[0]["behavior"] as? String == "allow"
                    && input?["command"] as? String == "touch " + dir.appendingPathComponent("marker").path && input?.count == 1
                    && (log[0]["t"] as? Double ?? 0) >= decided, "\(label): one allow with the original input, sent after the decision")
        try require(markerExists, "\(label): the approved tool ran")
    }

    func requireLateAcceptRefused(_ id: UUID, label: String) async throws {
        let before = try wireLog().count
        do {
            try await session.decideApproval(.init(approvalID: id, decision: .accept), gate: AppLaunchGate())
            throw CheckError.failed("\(label): a late accept was sent")
        } catch is CheckError { throw CheckError.failed("\(label): a late accept was sent") } catch {}
        try await Task.sleep(for: .milliseconds(300))
        try require(try wireLog().count == before, "\(label): a late accept throws and sends nothing")
    }
}

private actor ClaudeWaitProbe {
    var approval: (request: CodexApprovalRequest, at: Double)?
    var resolvedAt: Double?
    var failure: (message: String, at: Double)?
    var completedAt: Double?
    var cancelled = false
    var lastTextAt: Double?
    var startedAt: Double?
    private let slowSecondText: Bool
    private var texts = 0
    init(slowSecondText: Bool) { self.slowSecondText = slowSecondText }
    var ended: Bool { failure != nil || completedAt != nil || cancelled }
    func accept(_ event: ClaudeEvent) async {
        if case .text = event {
            texts += 1
            if slowSecondText, texts == 2 { try? await Task.sleep(for: .milliseconds(700)) }
        }
        let now = Date().timeIntervalSince1970
        switch event {
        case .needsApproval(let request): approval = (request, now)
        case .approvalResolved: resolvedAt = now
        case .failed(let message): failure = (message, now)
        case .completed: completedAt = now
        case .cancelled: cancelled = true
        case .text: lastTextAt = now
        case .started: startedAt = now
        default: break
        }
    }
}
