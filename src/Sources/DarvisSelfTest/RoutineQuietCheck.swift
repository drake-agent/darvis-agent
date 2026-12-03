import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func routineQuietCheck() async throws {
        setbuf(stdout, nil)
        try await routineChangeFlagCases()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-routine-quiet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            let (rig, host) = await quietRig(root, "q1", status: .completed, text: "새 PR 없음\n\nroutine_no_update\n")
            let routine = try await rig.scheduler.create(title: "PR 확인", schedule: .daily(hour: 9, minute: 0), action: .ask(prompt: "새 PR 있나 봐 줘"), delivery: .notch)
            try await rig.scheduler.test(routine.id)
            try await idle(rig)
            let run = try need(await runs(rig, routine.id).last)
            try require(rig.delivered.all.isEmpty, "Q1 a no-update run delivers nothing")
            try require(run.outcome == .ok && run.detail == RoutineQuiet.noUpdateDetail && run.endedAt != nil, "Q1 it is stored ok with detail 알릴 것 없음: \(run.detail)")
            let prompt = host.prompts.first ?? ""
            try require(prompt.contains(RoutineQuiet.noUpdate) && prompt.contains(RoutineQuiet.failurePrefix), "Q1 the routine prompt tells the model both lines")
        }
        do {
            let (rig, _) = await quietRig(root, "q2", status: .completed, text: "확인 못 함\nroutine_report_failure: CI 러너 없음")
            let routine = try await rig.scheduler.create(title: "셀프테스트", schedule: .daily(hour: 9, minute: 0),
                                                         action: .ask(prompt: "셀프테스트 돌려"), delivery: .notch)
            try await rig.scheduler.test(routine.id)
            try await idle(rig)
            let run = try need(await runs(rig, routine.id).last)
            try require(run.outcome == .failed && run.detail.contains("CI 러너 없음") && !run.detail.contains("routine_report_failure"),
                        "Q2 a report-failure run is stored failed with its reason: \(run.detail)")
            try require(rig.delivered.all.count == 1 && rig.delivered.all[0].contains("CI 러너 없음"), "Q2 it is delivered once: \(rig.delivered.all)")
        }
        do {
            let (rig, _) = await quietRig(root, "q3", status: .completed, text: "routine_no_update", approval: true)
            let routine = try await rig.scheduler.create(title: "정리", schedule: .daily(hour: 9, minute: 0), action: .ask(prompt: "정리해"), delivery: .notch)
            try await rig.scheduler.test(routine.id)
            try await idle(rig)
            let run = try need(await runs(rig, routine.id).last)
            try require(run.outcome == .needsYou && rig.delivered.all.count == 1, "Q3 an approval-seen no-update run stays needsYou and is delivered")
        }
        do {
            let (rig, _) = await quietRig(root, "q3-twin", status: .completed, text: "새 PR 2개: #12, #13")
            let routine = try await rig.scheduler.create(title: "PR 확인", schedule: .daily(hour: 9, minute: 0), action: .ask(prompt: "새 PR 있나 봐 줘"), delivery: .notch)
            try await rig.scheduler.test(routine.id)
            try await idle(rig)
            let run = try need(await runs(rig, routine.id).last)
            try require(run.outcome == .ok && rig.delivered.all == ["PR 확인|새 PR 2개: #12, #13"], "Q3 twin a plain answer is delivered as before: \(rig.delivered.all)")
        }
        do {
            let (rig, _) = await quietRig(root, "q4", status: .failed, text: "빌드 실패\nroutine_no_update")
            let routine = try await rig.scheduler.create(title: "빌드", schedule: .daily(hour: 9, minute: 0), action: .ask(prompt: "빌드해"), delivery: .notch)
            try await rig.scheduler.test(routine.id)
            try await idle(rig)
            let run = try need(await runs(rig, routine.id).last)
            try require(run.outcome == .failed && rig.delivered.all.count == 1 && rig.delivered.all[0].contains("루틴 실패"),
                        "Q4 a failed task ending routine_no_update is delivered as a failure: \(rig.delivered.all)")
        }
        print("ROUTINE QUIET OK")
    }

    final class QuietHost: @unchecked Sendable {
        private let lock = NSLock()
        private var records: [UUID: TaskRecord] = [:]
        private var seen: [String] = []
        var prompts: [String] { lock.withLock { seen } }

        func host(status: TaskStatus, text: String, approval: Bool) -> RoutineHost {
            RoutineHost(submit: { [self] request, _ in
                var record = TaskRecord(kind: request.kind, title: "routine", prompt: request.prompt, target: request.target, status: status)
                if status == .completed { record.result = text } else { record.error = text }
                if approval {
                    record.pendingApproval = CodexApprovalRequest(kind: .command, command: "git push", cwd: "/tmp/darvis", reason: "push",
                                                                  expiresAt: Date().addingTimeInterval(60))
                }
                lock.withLock { records[record.id] = record; seen.append(request.prompt) }
                return record
            }, cancel: { _ in }, record: { [self] id in lock.withLock { records[id] } },
               changes: { AsyncStream { _ in } }, allowedProjects: { [] })
        }
    }

    static func quietRig(_ root: URL, _ name: String, status: TaskStatus, text: String, approval: Bool = false) async -> (RoutineRig, QuietHost) {
        let quiet = QuietHost()
        let host = quiet.host(status: status, text: text, approval: approval)
        let executor = RoutineExecutor(host: host, pollInterval: .milliseconds(20))
        let clock = RoutineClock(at("2026-11-11T08:00:00+09:00"), zone: seoul)
        let rig = await rig(root, name, clock: clock, host: host, run: { routine, onTask in await executor.run(routine, onTask: onTask) })
        return (rig, quiet)
    }
}
