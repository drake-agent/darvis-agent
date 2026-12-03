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

        try await decisionLosesToCancelCheck(in: root.appendingPathComponent("lost-decision"))

        let seeds: [UInt64] = seed.map { [$0] } ?? Array(1...UInt64(max(1, count ?? 100)))
        var failures: [String] = []
        var outcomes: [String: Int] = [:]
        let started = Date()
        for seed in seeds {
            let folder = root.appendingPathComponent("seed-\(seed)")
            func fail(_ scenario: String, _ why: String) {
                failures.append("seed \(seed) \(scenario): \(why)  (rerun: darvis-selftest --trace-fuzz-seed \(seed))")
                print("FAIL seed \(seed) \(scenario): \(why)")
            }
            for (scenario, recorded) in [("replay", fixture), ("cancel-replay", cancelled)] {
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
        print("fuzz: \(seeds.count) seeds × 3 scenarios in \(seconds) s; race endings \(outcomes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        try require(failures.isEmpty, "every seed keeps the recorded steps and every rule (\(failures.count) failures)")
        if seeds.count >= 20 {
            try require(outcomes.keys.contains { $0.hasSuffix("(sent)") } && outcomes.keys.contains { !$0.hasSuffix("(sent)") },
                        "the approval/cancel race went both ways across seeds")
        }
        print("DARVIS_TRACE_FUZZ_OK")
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
