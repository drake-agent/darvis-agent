import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func codingFanInCheck() async throws {
        setbuf(stdout, nil)
        let cases: [(String, (URL) async throws -> Void)] = [
            ("FI-1", fanInWaitsForAll), ("FI-2", fanInOnce), ("FI-3", fanInClosedApp), ("FI-4", fanInOwnCards),
            ("FI-5", fanInModelLine), ("FI-6", fanInConversationGone), ("FI-7", fanInMixed), ("FI-8", fanInNeedsLook),
        ]
        var failed = 0
        for (name, run) in cases {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-fan-in-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            do { try await run(root); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
        }
        print("CODING-FAN-IN-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("coding fan-in: \(failed) failed") }
        print("CODING_FAN_IN_OK")
    }

    private static func fanInHost(_ root: URL) throws -> (TaskStore, HostClient) {
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        return (store, HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: root))
    }

    private static func fanInTurn(_ store: TaskStore, prompt: String = "두 작업 맡겨 줘", parent: UUID? = nil) async throws -> TaskRecord {
        let request = TaskRequest(kind: .conversation, prompt: prompt, target: "Darvis", parentTaskID: parent)
        let record = try await store.submit(request)
        return try await store.update(record.id, generation: record.generation, status: .running)
    }

    private static func fanInAnswer(_ store: TaskStore, _ turn: TaskRecord, _ text: String = "두 작업을 맡겼어요.") async throws {
        _ = try await store.update(turn.id, generation: turn.generation, status: .completed, result: text, message: .init(role: .assistant, text: text))
    }

    private static func fanInTask(_ store: TaskStore, turn: UUID?, kind: TaskKind = .codex, brief: String) async throws -> TaskRecord {
        var request = TaskRequest(kind: kind, prompt: brief, target: kind.agentTitle, projectPath: "/tmp/fan-in-project")
        request.codexPrompt = CodexPromptDraft(original: brief, text: brief)
        request.dispatchedBy = turn
        let record = try await store.submit(request)
        return try await store.update(record.id, generation: record.generation, status: .running)
    }

    private static func fanInEnd(_ store: TaskStore, _ task: TaskRecord, _ status: TaskStatus = .completed, outcome: AgentOutcome? = .succeeded) async throws {
        _ = try await store.finishExecution(task.id, generation: task.generation, status: status, result: "했어요", outcome: outcome)
    }

    private static func fanInReview(_ store: TaskStore, _ task: TaskRecord, _ state: CrossReviewState.State) async throws {
        _ = try await store.markCrossReview(task.id, expected: nil, state: .init(state: .pending))
        _ = try await store.markCrossReview(task.id, expected: .pending, state: .init(state: state))
    }

    private static func fanInLines(_ store: TaskStore) async -> [(UUID, String)] {
        await store.all().flatMap { record in (record.contextNotes ?? []).map { (record.id, $0.text) } }
    }

    static func fanInWaitsForAll(_ root: URL) async throws {
        let (store, host) = try fanInHost(root)
        let turn = try await fanInTurn(store)
        let one = try await fanInTask(store, turn: turn.id, brief: "첫 작업")
        let two = try await fanInTask(store, turn: turn.id, kind: .claude, brief: "둘째 작업")
        try await fanInEnd(store, one, outcome: .failed)
        await host.checkFanIn()
        try require(ResultCard.summaries(in: await store.all()).isEmpty, "task 1 ended, the turn still runs: no summary")
        try await fanInAnswer(store, turn)
        await host.checkFanIn()
        try require(ResultCard.summaries(in: await store.all()).isEmpty, "the turn ended, task 2 still runs: no summary")
        try await fanInEnd(store, two)
        await host.checkFanIn()
        try require(ResultCard.summaries(in: await store.all()).isEmpty, "task 2 succeeded, its review not set yet: no summary")
        _ = try await store.markCrossReview(two.id, expected: nil, state: .init(state: .pending))
        await host.checkFanIn()
        try require(ResultCard.summaries(in: await store.all()).isEmpty, "task 2's review pending: no summary")
        _ = try await store.markCrossReview(two.id, expected: .pending, state: .init(state: .clean))
        await host.checkFanIn()
        let summaries = ResultCard.summaries(in: await store.all())
        try require(summaries.count == 1 && summaries[0].turn == turn.id, "review set: one summary for the turn")
        let card = ResultCard.Card(group: summaries[0], turnExists: true)
        try require(card.rows.map(\.taskID) == [one.id, two.id], "both rows, in dispatch order")
        try require(card.taskID == turn.id && !card.success, "the card opens the turn; one failure makes it ✗")
        try require(card.rows[1].review == "Codex 리뷰 · 문제 없음", "the build's review state is on its row: \(card.rows[1].detail)")
        try require(await fanInLines(store).count == 1, "one line in the conversation")
    }

    static func fanInOnce(_ root: URL) async throws {
        do {
            let (store, host) = try fanInHost(root)
            let turn = try await fanInTurn(store)
            let task = try await fanInTask(store, turn: turn.id, brief: "한 작업")
            try await fanInAnswer(store, turn)
            try await fanInEnd(store, task, outcome: nil)
            await host.checkFanIn()
            await host.checkFanIn()
            try require(await fanInLines(store).count == 1, "a group of one gets one line, also when looked at twice")
            try require(ResultCard.summaries(in: await store.all()).count == 1, "and one card waiting")
        }
        do {
            let (store, host) = try fanInHost(root)
            await host.checkFanIn()
            try require(await fanInLines(store).count == 1, "a restart writes no second line")
            let waiting = ResultCard.summaries(in: await store.all())
            try require(waiting.count == 1, "the card not yet shown still waits after the restart")
            await host.fanInShown(waiting[0].turn)
            await host.fanInShown(waiting[0].turn)
            try require(ResultCard.summaries(in: await store.all()).isEmpty, "shown: no card waits")
        }
        let (store, host) = try fanInHost(root)
        await host.checkFanIn()
        let lines = await fanInLines(store), all = await store.all()
        try require(lines.count == 1 && ResultCard.summaries(in: all).isEmpty, "after the card showed, a restart shows nothing and writes nothing")
    }

    static func fanInClosedApp(_ root: URL) async throws {
        do {
            let (store, _) = try fanInHost(root)
            let turn = try await fanInTurn(store)
            _ = try await fanInTask(store, turn: turn.id, brief: "작업 하나")
            _ = try await fanInTask(store, turn: turn.id, kind: .claude, brief: "작업 둘")
        }
        let (store, host) = try fanInHost(root)
        let records = await store.all()
        try require(records.allSatisfy { $0.status == .unknown }, "the restart left every record unknown")
        await host.checkFanIn()
        let summaries = ResultCard.summaries(in: await store.all())
        try require(summaries.count == 1 && summaries[0].tasks.count == 2, "summary at the next launch, both rows")
        try require(ResultCard.Card(group: summaries[0], turnExists: true).rows.allSatisfy { $0.outcome == .failed }, "unknown ends count as 실패")
    }

    static func fanInOwnCards(_ root: URL) async throws {
        let (store, _) = try fanInHost(root)
        let turn = try await fanInTurn(store)
        let grouped = try await fanInTask(store, turn: turn.id, brief: "묶인 작업")
        let lone = try await fanInTask(store, turn: nil, brief: "혼자 작업")
        let before = ResultCard.statuses(await store.all())
        try await fanInEnd(store, grouped)
        try await fanInEnd(store, lone)
        var all = await store.all()
        let own = ResultCard.ungrouped(all, in: all)
        let finished = ResultCard.finished(in: own, previous: before)
        try require(finished.map(\.id) == [lone.id], "only the lone task gets a card, even when the grouped one ended in the same update")
        var review = TaskRequest(requestID: CrossReview.requestID(for: grouped.id), kind: .claude, prompt: "리뷰", target: "Claude Code",
                                 projectPath: "/tmp/fan-in-project")
        review.reviewOf = grouped.id
        _ = try await store.submit(review)
        all = await store.all()
        try require(ResultCard.ungrouped(all, in: all).allSatisfy { $0.dispatchedBy == nil && ($0.reviewOf == nil || $0.reviewOf == lone.id) },
                    "a grouped build's review is grouped too")
        try await fanInReview(store, lone, .clean)
        _ = try await store.markCrossReview(grouped.id, expected: nil, state: .init(state: .pending))
        let pending = ResultCard.reviewStates(await store.all())
        _ = try await store.markCrossReview(grouped.id, expected: .pending, state: .init(state: .findings))
        all = await store.all()
        try require(ResultCard.reviewed(in: ResultCard.ungrouped(all, in: all), previous: pending).isEmpty, "no after-review card for a grouped build")
        try require(ResultCard.reviewed(in: all, previous: pending).map(\.id) == [grouped.id], "(the unfiltered path would have shown it)")
    }

    static func fanInModelLine(_ root: URL) async throws {
        let (store, host) = try fanInHost(root)
        let turn = try await fanInTurn(store)
        let task = try await fanInTask(store, turn: turn.id, brief: "만들기")
        try await fanInAnswer(store, turn)
        let later = try await fanInTurn(store, prompt: "그동안 날씨는?", parent: turn.id)
        try await fanInAnswer(store, later, "맑아요.")
        try await fanInEnd(store, task)
        try await fanInReview(store, task, .findings)
        await host.checkFanIn()
        let lines = await fanInLines(store)
        try require(lines.count == 1 && lines[0].0 == turn.id, "the line is on the dispatching turn")
        try require(lines[0].1 == "이 대화에서 맡긴 코딩 작업 1개가 모두 끝났어요 · 성공 1 · 실패 0 · 보고 없음 0 · 리뷰 지적 있음 1",
                    "counts only: \(lines[0].1)")
        let row = await store.get(turn.id)?.messages.contains { $0.role == .system && $0.text == lines[0].1 }
        try require(row == true, "and it shows as a row")
        let next = try await store.submit(TaskRequest(kind: .conversation, prompt: "결과 어땠어?", target: "Darvis", parentTaskID: later.id))
        let context = try await host.conversationContext(for: next)
        try require(context.count == 6, "two turns and the line's pair: \(context.count)")
        try require(context[2].role == .user && context[2].text == CodingFanIn.contextPrompt && context[3].role == .assistant
                    && context[3].text == lines[0].1, "the line follows the dispatching turn, marked as Darvis's record")
        try require(context.map(\.role) == [.user, .assistant, .user, .assistant, .user, .assistant], "pairs stay user, assistant")
        let fork = try await store.submit(TaskRequest(kind: .conversation, prompt: "맡긴 작업 결과 알려 줘", target: "Darvis", parentTaskID: turn.id))
        let forked = try await host.conversationContext(for: fork)
        try require(forked.last?.text == lines[0].1, "a follow-up of the dispatching turn itself reads it too")
        let ledger = ConversationChainLedger.shared
        let first = ledger.begin(chain: turn.id, engine: .claude, history: Array(context.prefix(2)) + Array(context.suffix(2)))
        ledger.accepted(chain: turn.id, engine: .claude, request: first)
        let caught = ledger.begin(chain: turn.id, engine: .claude, history: context)
        try require(caught.catchUp.messages.last?.text == lines[0].1, "the session catches up on the line")
    }

    static func fanInConversationGone(_ root: URL) async throws {
        func ended(_ created: Date) -> TaskRecord {
            var task = TaskRecord(kind: .codex, title: "작업", prompt: "작업", target: "Codex", status: .failed, createdAt: created, updatedAt: created)
            task.dispatchedBy = UUID()
            return task
        }
        try require(CodingFanIn.ready([ended(CodingFanIn.since.addingTimeInterval(-60))]).isEmpty, "a group from before the rule stays as it was")
        try require(CodingFanIn.ready([ended(CodingFanIn.since.addingTimeInterval(60))]).count == 1,
                    "a group that ended long ago (app closed since) is still summarized")
        let (store, host) = try fanInHost(root)
        let other = try await fanInTurn(store, prompt: "다른 대화")
        try await fanInAnswer(store, other)
        let task = try await fanInTask(store, turn: UUID(), brief: "주인 없는 작업")
        try await fanInEnd(store, task, .failed, outcome: nil)
        await host.checkFanIn()
        let summaries = ResultCard.summaries(in: await store.all())
        try require(summaries.count == 1, "the card still shows")
        try require(ResultCard.Card(group: summaries[0], turnExists: false).taskID == task.id, "it opens its task")
        let lines = await fanInLines(store), otherMessages = await store.get(other.id)?.messages.count
        try require(lines.isEmpty && otherMessages == 2, "no line anywhere else")
    }

    static func fanInMixed(_ root: URL) async throws {
        let (store, host) = try fanInHost(root)
        let turn = try await fanInTurn(store)
        let split = try await fanInTask(store, turn: turn.id, brief: "따로 만들기")
        let plain = try await fanInTask(store, turn: turn.id, kind: .claude, brief: "그냥 만들기")
        let silent = try await fanInTask(store, turn: turn.id, brief: "말 없는 작업")
        let stopped = try await fanInTask(store, turn: turn.id, kind: .claude, brief: "멈춘 작업")
        _ = try await store.setBuildStart(split.id, generation: split.generation,
                                          start: BuildStart(directory: "/tmp/w", head: "abc", dirty: [], worktree: true, branch: "darvis/1a2b3c4d"))
        _ = try await store.setBuildStart(plain.id, generation: plain.generation,
                                          start: BuildStart(directory: "/tmp/fan-in-project", head: "abc", dirty: [], worktree: false))
        try await fanInAnswer(store, turn)
        try await fanInEnd(store, split)
        try await fanInReview(store, split, .clean)
        try await fanInEnd(store, plain, outcome: .failed)
        try await fanInEnd(store, silent, outcome: nil)
        try await fanInEnd(store, stopped, .cancelled, outcome: nil)
        await host.checkFanIn()
        let summaries = ResultCard.summaries(in: await store.all())
        try require(summaries.count == 1, "one summary")
        let card = ResultCard.Card(group: summaries[0], turnExists: true)
        try require(card.rows.map(\.outcome) == [.succeeded, .failed, .noReport, .failed], "row outcomes: \(card.rows.map(\.outcome))")
        try require(card.reviewLine == "성공 1 · 실패 2 · 보고 없음 1", "card counts match the rows: \(card.reviewLine ?? "")")
        try require(await fanInLines(store).first?.1 == "이 대화에서 맡긴 코딩 작업 4개가 모두 끝났어요 · 성공 1 · 실패 2 · 보고 없음 1",
                    "line counts match the rows")
        try require(card.rows.map(\.branch) == ["darvis/1a2b3c4d", nil, nil, nil], "branch only on the worktree task")
        try require(card.rows[0].detail == "완료 · 성공 · Claude Code 리뷰 · 문제 없음 · 브랜치 darvis/1a2b3c4d", "row: \(card.rows[0].detail)")
        try require(card.rows[3].detail.hasPrefix("멈춤 · 실패"), "a stop: \(card.rows[3].detail)")
        try require(card.height == ResultCard.summaryHeading + 4 * ResultCard.rowHeight + ResultCard.summaryBottom, "the card grows with its rows")
        let six = CodingFanIn.Group(turn: turn.id, tasks: (1...6).map { TaskRecord(kind: .codex, title: "작업 \($0)", prompt: "작업", target: "Codex", status: .completed) })
        try require(ResultCard.Card(group: six, turnExists: true).rows.count == 6, "a group of six shows all six rows")
    }

    static func fanInNeedsLook(_ root: URL) async throws {
        let turnID = UUID()
        func makeTask(outcome: AgentOutcome? = .succeeded, review: CrossReviewState? = .init(state: .clean),
                      receipt: WorkReceipt? = WorkReceipt(count: 2, added: 20, removed: 5, paths: ["a.swift"], whole: true)) -> TaskRecord {
            var task = TaskRecord(kind: .codex, title: "작업", prompt: "작업", target: "Codex", status: .completed)
            task.dispatchedBy = turnID
            task.codexPrompt = CodexPromptDraft(original: "작업", text: "작업")
            task.agentOutcome = outcome
            task.crossReview = review
            task.workReceipt = receipt
            return task
        }
        let quiet = CodingFanIn.Group(turn: turnID, tasks: [makeTask(), makeTask()])
        try require(!CodingFanIn.needsLook(quiet), "all-clean whole small tasks are quiet")
        let withFinding = CodingFanIn.Group(turn: turnID, tasks: [makeTask(), makeTask(review: .init(state: .findings))])
        try require(CodingFanIn.needsLook(withFinding), "review findings require look")
        let withPartial = CodingFanIn.Group(turn: turnID, tasks: [makeTask(review: .init(state: .clean, partial: true))])
        try require(CodingFanIn.needsLook(withPartial), "partial review requires look")
        let withFailure = CodingFanIn.Group(turn: turnID, tasks: [makeTask(outcome: .failed)])
        try require(CodingFanIn.needsLook(withFailure), "failure requires look")
        let withBig = CodingFanIn.Group(turn: turnID, tasks: [makeTask(receipt: WorkReceipt(count: 10, added: 500, removed: 10, paths: ["a.swift"], whole: true))])
        try require(CodingFanIn.needsLook(withBig), "big change (>400 lines) requires look")
        let withUnwhole = CodingFanIn.Group(turn: turnID, tasks: [makeTask(receipt: WorkReceipt(count: 1, added: 5, removed: 0, paths: nil, whole: false))])
        try require(CodingFanIn.needsLook(withUnwhole), "unwhole receipt requires look")
        let riskProject = root.appendingPathComponent("risk-proj")
        try FileManager.default.createDirectory(at: riskProject, withIntermediateDirectories: true)
        try Data("Secrets/*.swift\n".utf8).write(to: riskProject.appendingPathComponent(Attention.riskFileName))
        var riskyTask = makeTask(receipt: WorkReceipt(count: 1, added: 5, removed: 1, paths: ["Secrets/Key.swift"], whole: true))
        riskyTask.projectPath = riskProject.path
        try require(CodingFanIn.needsLook(CodingFanIn.Group(turn: turnID, tasks: [riskyTask])),
                    "per-project risk-paths.txt triggers look")
    }
}
