import Foundation
import DarvisCore

@MainActor
func callResultsCheck() async throws {
    try require(!CallSpeakRouter.worthSaying(.progress), "a routine progress line stays quiet")
    try require(CallSpeakRouter.worthSaying(.failure) && CallSpeakRouter.worthSaying(.decision)
        && CallSpeakRouter.worthSaying(.result), "a failure, a decision, and a result are worth saying")
    try require(CallSpeakRouter.route(kind: .progress, live: true, listening: false, voiceOn: true) == .silent,
                "progress is silent even while the call is open")
    try require(CallSpeakRouter.route(kind: .result, live: false, listening: false, voiceOn: true) == .push,
                "a result after the call closed goes to the phone")
    try require(CallSpeakRouter.route(kind: .result, live: true, listening: true, voiceOn: true) == .notch,
                "a result while the user is talking stays in the notch")
    try require(CallSpeakRouter.route(kind: .result, live: true, listening: false, voiceOn: false) == .notch,
                "voice replies off keeps the result in the notch")
    try require(CallSpeakRouter.route(kind: .failure, live: true, listening: false, voiceOn: true) == .voice,
                "a failure during a quiet call is spoken")

    let secret = "sk-" + "live-key"
    let body = CallJobPush.phoneSafe(jobID: "3", result: "답은 \(secret)")
    try require(body == "3번 끝났어요" && !body.contains(secret), "the phone line names the job and drops the result")
    try require(CallJobPush.phoneSafe(jobID: "", result: nil) == "통화가 끝났어요", "a wrap-up with no job says the call ended")

    let pool = CallJobRegistry()
    let job = pool.add(text: "서울 날씨 알려줘")
    let task = UUID()
    let request = UUID()
    pool.bind(id: job.id, taskID: task, requestID: request)
    _ = pool.apply(TaskRecord(
        id: task, requestID: request, kind: .conversation, title: "날씨", prompt: job.text, target: "Darvis",
        status: .awaitingApproval
    ))
    guard let asking = pool.job(job.id) else { throw CheckError.failed("the job is missing after the ask") }
    try require(asking.state == .needsApproval && CallJobDelivery.shouldSend(asking),
                "an approval ask is sent once")
    pool.markPushed(job.id, state: .needsApproval)
    guard let pushed = pool.job(job.id) else { throw CheckError.failed("the job is missing after the push") }
    try require(pushed.pushSent && !pushed.resultDelivered && !CallJobDelivery.shouldSend(pushed),
                "a push for the ask does not count as delivered and is not repeated")
    _ = pool.apply(TaskRecord(
        id: task, requestID: request, kind: .conversation, title: "날씨", prompt: job.text, target: "Darvis",
        status: .completed, result: "맑아요."
    ))
    guard let done = pool.job(job.id) else { throw CheckError.failed("the job is missing after the result") }
    try require(done.state == .done && !done.resultDelivered && CallJobDelivery.shouldSend(done),
                "the finished result is still sent after the ask was pushed")
    pool.markDelivered(job.id)
    guard let spoken = pool.job(job.id) else { throw CheckError.failed("the job is missing after delivery") }
    try require(spoken.resultDelivered && !CallJobDelivery.shouldSend(spoken), "a delivered result is not sent again")

    let other = pool.add(text: "로그인 버튼 고쳐 줘")
    pool.markDecisionNotified(other.id)
    pool.fail(other.id, "실패")
    guard let failed = pool.job(other.id) else { throw CheckError.failed("the failed job is missing") }
    try require(failed.state == .failed && CallJobDelivery.kind(for: failed.state) == .failure
        && CallJobDelivery.shouldSend(failed), "notifying a decision does not hide a later failure")
}
