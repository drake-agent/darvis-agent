import Foundation
import DarvisCore

@MainActor
func callPoolCheck() async throws {
    let research = CallJobPool.lane("서울 날씨 알려줘") == .research
        && CallJobPool.lane("로그인 버튼이 어디 있어?") == .research
        && CallJobPool.lane("메모 열어줘") == .research
        && CallJobPool.lane("크롬 열어줘") == .research
    let coding = CallJobPool.lane("로그인 버튼 고쳐 줘") == .coding
        && CallJobPool.lane("테스트 추가해 줘") == .coding
        && CallJobPool.lane("버그 수정해 줘") == .coding
        && CallJobPool.lane("함수 고쳐 줘") == .coding
    try require(research && coding, "questions and app opens stay research; a change to code is coding")
    try require(CallJobPool.cap(.research) == 1 && CallJobPool.cap(.coding) == 2, "research cap 1, coding cap 2")

    let pool = CallJobRegistry()
    let weather = pool.add(text: "서울 날씨 알려줘")
    let news = pool.add(text: "부산 뉴스 알려줘")
    let button = pool.add(text: "로그인 버튼 고쳐 줘")
    let tests = pool.add(text: "테스트 추가해 줘")
    let extra = pool.add(text: "함수 고쳐 줘")
    let waiting = weather.state == .running && weather.lane == .research
        && news.state == .queued && news.lane == .research
    let beside = button.state == .running && button.lane == .coding
        && tests.state == .running && tests.lane == .coding
        && extra.state == .queued && extra.lane == .coding
    try require(waiting && beside, "one research line runs, a second waits, and two coding lines run beside it")
    try require(pool.startPlan(for: button.id) == .coding, "a coding line goes to the coding lane")
    try require(pool.startPlan(for: weather.id) == .freshResearch, "the first research line opens a thread")

    let thread = UUID()
    pool.bind(id: weather.id, taskID: thread, requestID: UUID())
    let done = TaskRecord(
        id: thread,
        kind: .conversation,
        title: "날씨",
        prompt: "서울 날씨",
        target: "Darvis",
        status: .completed,
        result: "맑아요. 오후에도 좋아요."
    )
    let first = pool.apply(done)
    let second = pool.apply(done)
    try require(first && !second && pool.researchFollowUpID == thread, "finishing a research line records its thread once")
    let promoted = pool.releaseNext()
    try require(promoted == news.id && pool.job(news.id)?.state == .running, "the waiting research line starts when the first ends")
    try require(pool.startPlan(for: news.id) == .followUpResearch(thread), "that line continues the same thread")
    try require(pool.finishCoding(button.id, summary: "고쳤어요") && !pool.finishCoding(button.id, summary: "또"), "coding finishes once")

    let kept = CallJobCheckpoint(
        id: "1", phase: "start", lane: .research, kind: "conversation",
        text: "서울 날씨 알려줘", usesScreen: false, state: .running
    )
    let finished = CallJobCheckpoint(
        id: "2", phase: "done", lane: .research, kind: "conversation",
        text: "부산 뉴스 알려줘", usesScreen: false, state: .done
    )
    let replayed = CallJobJournal.replay([kept, finished, kept])
    try require(replayed == [kept] && kept.idempotencyKey == "1:start", "a finished row is not resumed, and the key is id:phase")
    try require(CallJobJournal.resumeLine("1") == "1번 작업 이어서 하는 중", "resume says which job continues")

    let log = CallJobMemoryLog()
    log.save(kept)
    log.save(finished)
    log.save(CallJobCheckpoint(
        id: "1", phase: "start", lane: .research, kind: "conversation",
        text: "서울 날씨 알려줘", usesScreen: false, state: .queued
    ))
    let open = log.unfinished()
    try require(open.count == 1 && open[0].id == "1" && open[0].state == .queued, "the log keeps the latest unfinished row")

    let parent = UUID()
    let resumed = CallJobRegistry()
    resumed.restore([CallJobCheckpoint(
        id: "7", phase: "queued", lane: .research, kind: "conversation",
        text: "이어서", usesScreen: false, state: .running, parentTaskID: parent
    )])
    let back = resumed.job("7")
    try require(
        back?.state == .queued && back?.lane == .research && resumed.researchFollowUpID == parent,
        "relaunch queues the unfinished job and keeps its thread"
    )
    try require(resumed.startPlan(for: "7") == .followUpResearch(parent), "a resumed research line continues that thread")
    try require(resumed.add(text: "하나 더").id == "8", "a restored number is not reused")

    let report = CallJobReport.make(id: "1", text: "맑아요. 오후에도 좋아요.")
    let lines = CallJobReport.make(id: "1", text: "하나\n둘\n셋\n넷")
    try require(
        report.sentence == "맑아요." && report.detailPath == "call-jobs/1.txt" && lines.notchLines == ["하나", "둘", "셋"],
        "a helper report is one sentence, three notch lines, and a detail path"
    )
}
