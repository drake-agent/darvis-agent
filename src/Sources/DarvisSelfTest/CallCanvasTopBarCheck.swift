import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callCanvasTopBarCheck() async throws {
    #if os(macOS)
    let since = Date(timeIntervalSince1970: 1_791_440_000)
    func job(_ status: TaskStatus, at seconds: Double, kind: TaskKind = .codex) -> TaskRecord {
        TaskRecord(kind: kind, title: "로그인 화면", prompt: "로그인 화면 만들어줘", target: "Codex", status: status,
                   createdAt: since.addingTimeInterval(seconds), updatedAt: since.addingTimeInterval(seconds + 1))
    }
    func turn(_ status: TaskStatus, at seconds: Double) -> TaskRecord {
        TaskRecord(kind: .conversation, title: "대화", prompt: "메일 보내줘", target: "Darvis", status: status,
                   createdAt: since.addingTimeInterval(seconds), updatedAt: since.addingTimeInterval(seconds + 1))
    }
    func bar(_ tasks: [TaskRecord]) -> CallCanvasTopBarState { CallCanvasTopBarState.make(in: tasks, since: since) }
    let now = since.addingTimeInterval(146)

    let busy = bar([job(.running, at: 10), job(.running, at: 20, kind: .claude), job(.awaitingApproval, at: 30)])
    try require(busy.stateWord == StatusWord.working, "two running + one approval: 일하는 중, got \(busy.stateWord)")
    try require(busy.counts == "에이전트 3 · 허용 1", "two running + one approval: 에이전트 3 · 허용 1, got \(busy.counts ?? "nil")")
    try require(busy.canStop, "two running + one approval: 전부 멈춤 enabled")
    try require(busy.chip(now: now) == "일하는 중 · 02:16", "the chip runs from the oldest job, got \(busy.chip(now: now))")

    let waiting = bar([job(.awaitingApproval, at: 10)])
    try require(waiting.stateWord == StatusWord.working, "approval only: 일하는 중")
    try require(waiting.counts == "에이전트 1 · 허용 1", "approval only: 에이전트 1 · 허용 1, got \(waiting.counts ?? "nil")")
    try require(waiting.canStop, "approval only: 전부 멈춤 enabled")
    try require(waiting.chip(now: now) != waiting.chip(now: now.addingTimeInterval(1)), "approval only: the elapsed text keeps running")

    let asked = bar([turn(.awaitingApproval, at: 5)])
    try require(asked.stateWord == StatusWord.working, "a turn waiting on approval: 일하는 중")
    try require(asked.counts == "허용 1", "a turn waiting on approval: 허용 1 alone, got \(asked.counts ?? "nil")")

    let question = bar([job(.awaitingInput, at: 5)])
    try require(question.stateWord == StatusWord.working, "awaiting input: 일하는 중")
    try require(question.counts == "에이전트 1", "awaiting input: 에이전트 1 with no 허용, got \(question.counts ?? "nil")")

    let idle = bar([job(.completed, at: 5), job(.failed, at: 6), job(.cancelled, at: 7), turn(.completed, at: 8)])
    try require(idle.stateWord == StatusWord.idle && idle.chip(now: now) == "쉬는 중", "nothing counted: 쉬는 중, got \(idle.chip(now: now))")
    try require(idle.counts == nil, "nothing counted: no counts")
    try require(!idle.canStop, "nothing counted: 전부 멈춤 disabled")

    try require(CallCanvasTopBarState.elapsedText(3599) == "59:59", "3599 s: 59:59")
    try require(CallCanvasTopBarState.elapsedText(3600) == "1:00:00", "3600 s: 1:00:00")
    let ahead = bar([job(.running, at: 200)])
    try require(ahead.chip(now: now) == "일하는 중 · 00:00", "a start after now: 00:00, got \(ahead.chip(now: now))")
    let two = bar([job(.running, at: 100), job(.running, at: 40)])
    try require(two.chip(now: now) == "일하는 중 · 01:46", "two records: elapsed from the older createdAt, got \(two.chip(now: now))")

    var runs = 0
    let route = CallStopRoute { runs += 1 }
    route.request(.button)
    try require(runs == 1, "the button runs the stop action once, ran \(runs)")
    route.request(.shortcut)
    try require(runs == 2, "⌃⌥S runs the stop action once, ran \(runs - 1)")
    print("canvas top bar: chip, elapsed, counts, enabled and the shared stop route as specified")
    #endif
}
