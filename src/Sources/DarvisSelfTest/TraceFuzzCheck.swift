import Foundation
import DarvisCore
import DarvisHost
import DarvisTraceKit

extension SelfTest {
    static func traceFuzzCheck(count: Int?, only seed: UInt64?) async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-fuzz-\(UUID())", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            TimingFaults.shared.configure(seed: nil)
            TraceRecorder.shared.configure(directory: nil, enabled: nil)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fixture = try TraceRecorder.read(replayFixture).events
        let cancelFile = root.appendingPathComponent("cancel.jsonl")
        try await recordCodexRun(mode: "cancel", to: cancelFile)
        let cancelled = try TraceRecorder.read(cancelFile).events
        let inactivity = try TraceRecorder.read(inactivityTraceFixture).events

        try await decisionLosesToCancelCheck(in: root.appendingPathComponent("lost-decision"))
        try await decisionPastExpiryCheck(in: root.appendingPathComponent("past-expiry"))
        try await sameSeedSameRunCheck(fixture, seed: seed ?? 7, in: root.appendingPathComponent("same-seed"))

        let seeds: [UInt64] = seed.map { [$0] } ?? Array(1...UInt64(max(1, count ?? 100)))
        var failures: [String] = []
        var outcomes: [String: Int] = [:]
        var edges: [String: Int] = [:]
        let started = Date()
        for seed in seeds {
            let folder = root.appendingPathComponent("seed-\(seed)")
            func fail(_ scenario: String, _ why: String) {
                failures.append("seed \(seed) \(scenario): \(why)  (rerun: darvis-selftest --trace-fuzz-seed \(seed))")
                print("FAIL seed \(seed) \(scenario): \(why)")
            }
            TimingFaults.shared.configure(seed: seed)
            do {
                let run = try await replayTrace(fixture, in: folder.appendingPathComponent("expiry-edge"), faultSeed: seed, expiryEdge: true)
                let dispatched = run.replayedEvents.contains { $0.kind == .approvalDispatch }
                edges[dispatched ? "in time" : "refused", default: 0] += 1
                let problems = run.violations.map(\.description)
                    + (dispatched ? run.differences : run.replayed["status"]?.last?.hasPrefix("completed") == true ? ["a refused decision ended completed"] : [])
                if !problems.isEmpty { fail("expiry-edge", problems.joined(separator: "; ")) }
            } catch { fail("expiry-edge", "\(error)") }
            for (scenario, recorded) in [("replay", fixture), ("cancel-replay", cancelled), ("inactivity-replay", inactivity)] {
                TimingFaults.shared.configure(seed: seed)
                do {
                    let run = try await replayTrace(recorded, in: folder.appendingPathComponent(scenario), faultSeed: seed)
                    let problems = run.differences + run.violations.map(\.description)
                        + (run.fake.contains("FAIL") || !run.fake.contains("DONE") ? ["fake: \(run.fake.split(separator: "\n").last ?? "")"] : [])
                    if !problems.isEmpty { fail(scenario, problems.joined(separator: "; ")) }
                } catch { fail(scenario, "\(error)") }
            }
            TimingFaults.shared.configure(seed: seed)
            do {
                let outcome = try await approvalCancelRace(seed: seed, in: folder.appendingPathComponent("race"), verbose: seeds.count == 1)
                outcomes[outcome.status + (outcome.dispatched ? " (sent)" : ""), default: 0] += 1
                let allowed = ["completed", "cancelled"].contains(outcome.status) || (outcome.status == "unknown" && outcome.dispatched)
                if !allowed { fail("race", "ended \(outcome.status)\(outcome.dispatched ? "" : " without the decision reaching the agent")") }
                if !outcome.violations.isEmpty { fail("race", outcome.violations.map(\.description).joined(separator: "; ")) }
                if seeds.count == 1 { print("race: decision \(outcome.order), ended \(outcome.status)") }
            } catch { fail("race", "\(error)") }
            TimingFaults.shared.configure(seed: nil)
            try? FileManager.default.removeItem(at: folder)
        }
        let seconds = Int(Date().timeIntervalSince(started))
        print("expiry edge: \(edges.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        print("fuzz: \(seeds.count) seeds × 5 scenarios in \(seconds) s; race endings \(outcomes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        try require(failures.isEmpty, "every seed keeps the recorded steps and every rule (\(failures.count) failures)")
        if seeds.count >= 20 {
            try require(outcomes.keys.contains { $0.hasSuffix("(sent)") } && outcomes.keys.contains { !$0.hasSuffix("(sent)") },
                        "the approval/cancel race went both ways across seeds")
            try require(edges.count == 2, "decisions at the expiry edge went both ways across seeds")
        }
        print("DARVIS_TRACE_FUZZ_OK")
    }

    static func decisionPastExpiryCheck(in root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("codex-fixture")
        try Data(approvalFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        TraceRecorder.shared.configure(directory: root.appendingPathComponent("traces"), enabled: true)
        defer { TraceRecorder.shared.configure(directory: nil, enabled: nil); TimingFaults.shared.setHooks(hold: nil, note: nil) }
        let project = root.appendingPathComponent("project")
        let store = try TaskStore(directory: project)
        let clock = SessionClock(manual: true)
        defer { clock.stopAll() }
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: project, sessionClock: clock)
        let task = try await host.submit(.init(kind: .codex, prompt: "command", target: "Codex", projectPath: project.path))
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("no approval: \(waiting.error ?? "")") }
        TimingFaults.shared.setHooks(hold: { point, _ in
            if point == "codex.dispatch.ready" { clock.shift(to: approval.expiresAt.addingTimeInterval(ApprovalDecide.claimGrace + 0.001)) }
        }, note: nil)
        _ = try? await host.decideApproval(task.id, submission: .init(approval: approval, decision: .accept))
        TimingFaults.shared.setHooks(hold: nil, note: nil)
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try await awaitEndOfWire(task.id)
        let events = try TraceRecorder.read(TraceRecorder.shared.file(for: task.id)).events
        let effect = FileManager.default.fileExists(atPath: project.appendingPathComponent("effect").path)
        try require(!events.contains { $0.kind == .approvalDispatch } && !effect && done.status != .completed
                    && events.contains { $0.kind == .timerFired && $0.name == "approval-expiry" },
                    "a decision held past its card's expiry is not sent, and the expiry is on the trace (\(done.status.rawValue), effect \(effect))")
        let entry = done.approvalHistory?.last { $0.submission.approvalID == approval.id }
        try require(entry?.sentAt == nil && entry?.lapsed == true && TaskStore.settledForMigration(done),
                    "the refusal past the session's wait is recorded as not sent and holds nothing for a migration")
        let run = try await replayTrace(events, in: root.appendingPathComponent("replay"))
        run.differences.forEach { print("     \($0)") }
        try require(run.fake.contains("DONE") && !run.fake.contains("FAIL") && run.differences.isEmpty && run.violations.isEmpty
                    && !run.replayedEvents.contains { $0.kind == .approvalDispatch },
                    "a decision that expired before it was sent replays unsent (\(run.fake.split(separator: "\n").last ?? ""))")
    }

    static func sameSeedSameRunCheck(_ recorded: [TraceEvent], seed: UInt64, in root: URL) async throws {
        var runs: [(draws: [String: Int64], lanes: [String: [String]])] = []
        for attempt in 0..<2 {
            TimingFaults.shared.configure(seed: seed)
            let run = try await replayTrace(recorded, in: root.appendingPathComponent("run-\(attempt)"), faultSeed: seed)
            runs.append((TimingFaults.shared.drawLog(), run.replayed))
            TimingFaults.shared.configure(seed: nil)
        }
        let (first, second) = (runs[0].draws, runs[1].draws)
        let differing = Set(first.keys).union(second.keys).filter { first[$0] != second[$0] }.sorted()
        differing.prefix(6).forEach { print("     draw \($0): \(first[$0].map(String.init) ?? "-") vs \(second[$0].map(String.init) ?? "-")") }
        try require(differing.isEmpty && runs[0].lanes == runs[1].lanes,
                    "seed \(seed) replays the same way twice (\(first.count) draws, \(differing.count) differ)")
    }

    static func decisionLosesToCancelCheck(in root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("codex-fixture")
        try Data(approvalFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        TraceRecorder.shared.configure(directory: root.appendingPathComponent("traces"), enabled: true)
        defer { TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let project = root.appendingPathComponent("project")
        let store = try TaskStore(directory: project)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: project)
        let task = try await host.submit(.init(kind: .codex, prompt: "command", target: "Codex", projectPath: project.path))
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("no approval: \(waiting.error ?? "")") }
        await host.setAfterApprovalClaimed { _ = try? await host.cancel(task.id) }
        _ = try? await host.decideApproval(task.id, submission: .init(approval: approval, decision: .accept))
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        TraceRecorder.shared.flush()
        let events = try TraceRecorder.read(TraceRecorder.shared.file(for: task.id)).events
        let interrupts = events.filter { $0.kind == .wireOut && $0.name == "turn/interrupt" }.count
        try require(done.status == .cancelled && interrupts == 1 && !events.contains { $0.kind == .approvalDispatch }
                    && TraceCheck.check(events).isEmpty,
                    "a decision that loses to a cancel is not sent and the task ends cancelled (\(done.status.rawValue), \(interrupts) interrupts)")
    }

    static func approvalCancelRace(seed: UInt64, in root: URL, verbose: Bool = false) async throws
        -> (status: String, order: String, dispatched: Bool, violations: [TraceCheck.Violation]) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("codex-fixture")
        try Data(approvalFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        TraceRecorder.shared.configure(directory: root.appendingPathComponent("traces"), enabled: true)
        defer { TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let project = root.appendingPathComponent("project")
        let store = try TaskStore(directory: project)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: project)
        let task = try await host.submit(.init(kind: .codex, prompt: "command", target: "Codex", projectPath: project.path))
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("no approval: \(waiting.error ?? "")") }

        let draw = TimingFaults.mix(seed ^ 0x5241_4345)
        let decideFirst = draw & 1 == 0
        let gap = Duration.microseconds(Int64((draw >> 1) % 15_000))
        let decide = Task {
            if !decideFirst { try? await Task.sleep(for: gap) }
            _ = try? await host.decideApproval(task.id, submission: .init(approval: approval, decision: .accept))
        }
        let cancel = Task {
            if decideFirst { try? await Task.sleep(for: gap) }
            _ = try? await host.cancel(task.id)
        }
        await decide.value
        await cancel.value
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        TraceRecorder.shared.flush()
        let events = try TraceRecorder.read(TraceRecorder.shared.file(for: task.id)).events
        if verbose {
            for event in events {
                print("  \(event.seq) \(event.kind.rawValue) \(event.source) \(event.status ?? "") \(event.text.map { String($0.prefix(140)) } ?? "")")
            }
            print("  final error: \(done.error ?? "-") progress: \(done.progress)")
        }
        return (done.status.rawValue, decideFirst ? "first" : "second", events.contains { $0.kind == .approvalDispatch }, TraceCheck.check(events))
    }
}
