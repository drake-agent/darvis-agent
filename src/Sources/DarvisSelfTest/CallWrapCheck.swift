import Foundation
import DarvisCore

@MainActor
func callWrapCheck() async throws {
    try require(CallSpeakRouter.wrap() == [.notch, .push], "call end uses the notch and the phone, not voice")

    let pool = CallJobRegistry()
    var finished: [String] = []
    for text in ["하나 알려줘", "둘 알려줘", "셋 알려줘", "넷 알려줘"] {
        let job = pool.add(text: text)
        let task = UUID()
        let request = UUID()
        pool.bind(id: job.id, taskID: task, requestID: request)
        _ = pool.apply(TaskRecord(
            id: task, requestID: request, kind: .conversation, title: text, prompt: text, target: "Darvis",
            status: .completed, result: "\(text)."
        ))
        finished.append(job.id)
    }
    let still = pool.add(text: "다섯 알려줘")
    try require(pool.job(still.id)?.state == .running, "the next research line is still running")
    let pending = CallJobWrap.pending(pool.jobs)
    try require(pending.map(\.id) == finished, "wrap-up lists every finished line the user has not heard")
    try require(!pending.contains { $0.id == still.id }, "a running line is not wrapped")
    let lines = CallJobWrap.lines(from: pool.jobs)
    try require(lines.count == 3 && lines.allSatisfy { !$0.isEmpty }, "the notice keeps at most three sentences")
    pool.markPushed(finished[0], state: .done)
    try require(CallJobWrap.pending(pool.jobs).contains { $0.id == finished[0] },
                "a phone push does not count as heard")
    for id in finished { pool.markDelivered(id) }
    try require(CallJobWrap.pending(pool.jobs).isEmpty, "after the wrap, a second pass has nothing to send")
    try require(pool.job(still.id)?.state == .running, "wrapping does not stop the running line")
    try require(CallJobPush.phoneSafe(jobID: "", result: "비밀 문장") == "통화가 끝났어요",
                "the wrap-up phone line does not carry a result")
}
