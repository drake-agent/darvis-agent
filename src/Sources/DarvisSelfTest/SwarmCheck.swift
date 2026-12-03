import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func swarmCheck() async throws {
    let jobs = CallJobRegistry()
    func route(_ text: String) throws -> CallJob {
        let snapshots = jobs.snapshots(activeOnly: false)
        let reply = CallFrontDesk.rules(text, jobs: snapshots)
        guard case .newJob(let body, _) = CallFrontDesk.decide(reply, jobs: snapshots) else {
            throw CheckError.failed("front desk did not route a new job")
        }
        return jobs.add(text: body)
    }

    let research = try route("서울 날씨 알려줘")
    let queued = try route("부산 날씨 알려줘")
    let coding = try route("테스트 수정해 줘")
    let secondCoding = try route("함수 수정해 줘")
    let queuedCoding = try route("버그 수정해 줘")
    try require([research.id, queued.id, coding.id, secondCoding.id, queuedCoding.id] == ["1", "2", "3", "4", "5"],
                "front-desk work retains the existing spoken job numbers")
    try require(jobs.startPlan(for: "1") == .freshResearch && jobs.startPlan(for: "3") == .coding
                && jobs.swarm.messages.isEmpty, "plan inspection selects specialists without dispatching")
    let first = jobs.handoff(for: "1")
    try require(first?.specialist == .research && first?.plan == .freshResearch && first?.jobID == "1",
                "admitted research receives a typed fresh-thread handoff")
    try require(jobs.handoff(for: "2") == nil && jobs.handoff(for: "5") == nil,
                "queued work cannot pass either lane's admission limit")
    try require(jobs.handoff(for: "1") == nil && jobs.swarm.messages.count == 1,
                "a repeated dispatch cannot send the same opening twice")
    try require(jobs.handoff(for: "3")?.plan == .coding && jobs.handoff(for: "4")?.specialist == .coding,
                "two coding jobs use the coding specialist beside research")
    try require(jobs.swarm.research.id == .research && jobs.swarm.coding.id == .coding,
                "specialist identities are retained independently of job numbers")

    let completed = TaskRecord(kind: .conversation, title: "weather", prompt: "private prompt",
                               target: "Darvis", status: .completed, result: "private result")
    jobs.bind(id: "1", taskID: completed.id, requestID: completed.requestID)
    try require(jobs.apply(completed) && !jobs.apply(completed), "one host completion produces one accepted reply")
    try require(jobs.swarm.messages.last == .reply(jobID: "1", specialist: .research, state: .done, taskID: completed.id),
                "the specialist reply carries the current task reference and terminal state")
    try require(jobs.researchFollowUpID == completed.id && jobs.swarm.research.contextTaskID == completed.id,
                "the registry forwards the specialist's successful research context")
    try require(jobs.finishCoding("3", summary: "code result") && !jobs.finishCoding("3", summary: "duplicate"),
                "coding completes once through the existing result hook")
    try require(jobs.swarm.coding.lastCompletedJobID == "3" && jobs.swarm.coding.contextTaskID == nil
                && jobs.researchFollowUpID == completed.id, "coding success cannot replace research context")
    try require(jobs.releaseNext() == "5" && jobs.handoff(for: "5")?.plan == .coding,
                "the newer queued user request retains its existing priority")
    try require(jobs.releaseNext() == "2", "queued research is then admitted beside coding")
    try require(jobs.handoff(for: "2")?.plan == .followUpResearch(completed.id),
                "the next research handoff uses the same specialist context")

    let cancelled = TaskRecord(kind: .conversation, title: "late", prompt: "late", target: "Darvis",
                               status: .completed, result: "must not be retained")
    jobs.bind(id: "2", taskID: cancelled.id, requestID: cancelled.requestID)
    jobs.markCancelled("2")
    let afterCancel = jobs.swarm.messages
    jobs.markCancelled("2")
    try require(!jobs.apply(cancelled) && jobs.handoff(for: "2") == nil
                && jobs.swarm.messages == afterCancel && jobs.researchFollowUpID == completed.id,
                "cancellation is terminal and late success cannot change context or reply history")
    jobs.fail("4", "backend failed")
    let afterFailure = jobs.swarm.messages
    jobs.fail("4", "again")
    try require(jobs.swarm.messages == afterFailure && jobs.researchFollowUpID == completed.id,
                "failure emits once and preserves successful context")

    jobs.markDelivered("1")
    jobs.markDecisionNotified("1")
    jobs.markPushed("1", state: .done)
    let correction = jobs.steerPlan(for: "1")
    try require(correction == .followUp(completed.id), "a completed-job correction reads the same context owner")
    let reopened = jobs.reopen("1")
    try require(jobs.job("1")?.taskID == nil && jobs.job("1")?.requestID == nil,
                "reopening supersedes both old host bindings")
    try require(!jobs.apply(completed) && jobs.job("1")?.state == .running
                && jobs.job("1")?.result == nil, "an old completed record cannot finish the reopened turn before bind")
    try require(reopened?.plan == .followUpResearch(completed.id) && jobs.handoff(for: "1") == nil
                && jobs.swarm.messages.last == reopened.map(SwarmMessage.handoff),
                "reopening sends the new handoff once with its resolved follow-up parent")
    let followUp = TaskRecord(kind: .conversation, title: "follow-up", prompt: "correction", target: "Darvis",
                             status: .completed, result: "new answer")
    jobs.bind(id: "1", taskID: followUp.id, requestID: followUp.requestID)
    try require(!jobs.apply(completed) && jobs.apply(followUp) && jobs.researchFollowUpID == followUp.id,
                "only the current binding completes the follow-up and advances context")
    try require(jobs.job("1")?.result == "new answer" && jobs.job("1")?.resultDelivered == false
                && jobs.job("1")?.decisionNotified == false && jobs.job("1")?.pushSent == false
                && jobs.job("1")?.pushedState == nil, "the new result can be delivered after the previous result was delivered")

    let checkpoint = CallJobCheckpoint(id: "7", phase: "queued", lane: .research, kind: "conversation",
                                       text: "continue", usesScreen: false, state: .queued,
                                       parentTaskID: jobs.researchFollowUpID)
    let bytes = try JSONEncoder().encode(checkpoint)
    let restored = CallJobRegistry()
    restored.restore([try JSONDecoder().decode(CallJobCheckpoint.self, from: bytes)])
    try require(restored.researchFollowUpID == followUp.id && restored.swarm.research.contextTaskID == followUp.id
                && restored.handoff(for: "7") == nil, "checkpoint round-trip seeds the specialist without dispatching")
    try require(restored.releaseNext() == "7" && restored.handoff(for: "7")?.plan == .followUpResearch(followUp.id),
                "a restored queued job resumes through the same handoff path")
    try require(restored.add(text: "more research").id == "8", "restoration preserves the next spoken number")
    try require(CallJobRegistry().researchFollowUpID == nil, "a separate registry cannot read another registry's context")
    let unbound = jobs.add(text: "research with no host record")
    jobs.fail(unbound.id, "unbound")
    try require(jobs.steerPlan(for: unbound.id) == .followUp(followUp.id),
                "a correction without a bound task reads specialist context")
    try require(jobs.reopen("2", parent: followUp.id) == nil, "a cancelled job cannot be reopened by a late correction")

    let older = CallJobRegistry()
    let oldJob = older.add(text: "older research")
    older.bind(id: oldJob.id, taskID: completed.id, requestID: completed.requestID)
    _ = older.apply(completed)
    let newJob = older.add(text: "newer research")
    older.bind(id: newJob.id, taskID: followUp.id, requestID: followUp.requestID)
    _ = older.apply(followUp)
    try require(older.researchFollowUpID == followUp.id
                && older.reopen(oldJob.id, parent: completed.id)?.plan == .followUpResearch(completed.id),
                "correcting an older job keeps that job's parent instead of the latest specialist context")

    let screen = CallJobRegistry()
    let firstScreen = screen.add(text: "크롬 열어줘")
    let secondScreen = screen.add(text: "메모 열어줘")
    try require(screen.handoff(for: firstScreen.id) != nil && screen.handoff(for: secondScreen.id) == nil,
                "screen work still passes the existing exclusive admission check")
    screen.markCancelled(firstScreen.id)
    try require(screen.releaseNext() == secondScreen.id && screen.handoff(for: secondScreen.id) != nil,
                "releasing the screen allows the waiting job's handoff")

    let bounded = CallJobRegistry()
    for _ in 0..<100 {
        let job = bounded.add(text: "테스트 추가해 줘")
        try require(bounded.handoff(for: job.id)?.plan == .coding, "history eviction does not lose admitted work \(job.id)")
        _ = bounded.finishCoding(job.id, summary: "done")
    }
    try require(bounded.swarm.messages.count == 128 && bounded.swarm.coding.lastCompletedJobID == "100",
                "bus observation history stays bounded while the specialist persists")
    try require(bounded.swarm.messages.last == .reply(jobID: "100", specialist: .coding, state: .done, taskID: nil),
                "the newest reply survives history eviction")

    let model = DarvisViewModel()
    let dispatched = model.launchCallJob("테스트 추가해 줘")
    for _ in 0..<100 {
        if model.callJobs.job("1")?.state.isTerminal == true { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try require(dispatched == "1" && model.callJobs.job("1")?.state == .failed
                && model.callJobs.job("1")?.summary == "연결되지 않았어요",
                "the real view-model dispatcher ends a coding job it cannot start with a plain reason")
    try require(model.callJobs.swarm.messages.count == 2
                && model.callJobs.swarm.messages.last == .reply(jobID: "1", specialist: .coding, state: .failed, taskID: nil),
                "the ended coding job returns through the specialist bus")

    let disconnected = DarvisViewModel()
    disconnected.callJobLog = CallJobMemoryLog()
    let old = disconnected.callJobs.add(text: "weather")
    disconnected.callJobs.bind(id: old.id, taskID: completed.id, requestID: completed.requestID)
    _ = disconnected.callJobs.apply(completed)
    disconnected.noteCallSteer(old.id, "correction")
    for _ in 0..<100 {
        if disconnected.callJobs.job(old.id)?.state == .failed { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try require(disconnected.callJobs.job(old.id)?.state == .failed
                && disconnected.callJobs.runningCount(.research) == 0,
                "a disconnected correction fails instead of occupying the research lane forever")
    try require(disconnected.callJobs.swarm.messages.count == 3
                && disconnected.callJobs.swarm.messages.last == .reply(jobID: old.id, specialist: .research, state: .failed, taskID: nil),
                "a production correction records its handoff and failed reply")
    try require(disconnected.callJobs.researchFollowUpID == completed.id
                && disconnected.callJobLog?.unfinished().isEmpty == true,
                "a failed correction preserves context and persists its terminal checkpoint")
    try await swarmCorrectionAdmissionCheck()
    try await swarmSubmissionCheck()
    try await swarmPersistenceFailureCheck()
    try await swarmDurabilityCheck()
    try await swarmCommitBoundaryCheck()
}
