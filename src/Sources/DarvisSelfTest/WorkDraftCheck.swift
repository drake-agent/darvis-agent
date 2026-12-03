import Foundation
import DarvisCore
import DarvisHost

private actor DraftProbe {
    var inputs: [String] = []
    let outputs: [String]
    init(_ outputs: [String]) { self.outputs = outputs }
    func generate(_ input: String) -> String {
        inputs.append(input)
        return outputs[min(inputs.count - 1, outputs.count - 1)]
    }
}

func workDraftCheck(live: Bool = false) async throws {
    let goal = "한국어 본문 5문장으로 가상 출시 안내를 작성하고 출처 링크를 별도 줄에 적어 주세요."
    let valid = "[연습 시나리오]\n이 글은 가상의 출시 안내입니다. 예제 도메인을 소개합니다. 문서 예시에 사용할 수 있습니다. 별도의 허가가 필요하지 않습니다. 실제 서비스로 의존하면 안 됩니다.\n출처: https://example.com/"
    let invalid = "[연습 시나리오] 아래 내용은 가상의 출시 안내문입니다.\nExample Domain이 문서 예시에 활용할 수 있는 도메인으로 소개됩니다.\n별도의 허가 없이 사용할 수 있도록 마련된 도메인입니다.\n실제 서비스가 아니므로 테스트나 모니터링 용도로 의존하지 말아야 합니다.\n출처: https://example.com/"
    var source = WorkStepResult(id: 1); source.status = .completed
    source.output = "https://example.com/\nExample Domain. For documentation examples without permission. Not a service; do not rely on it for testing or monitoring."
    let requirements = WorkDraftRequirements(goal: goal, instruction: "초안 작성")
    try require(requirements.sentenceCounts == [5] && requirements.sourceRequired && requirements.practiceRequired,
                "draft checks preserve the explicit count, source and practice requirements")
    try require(requirements.issues(in: valid, sources: [source.output]).isEmpty && !requirements.issues(in: invalid, sources: [source.output]).isEmpty,
                "the actual four-sentence Studio draft fails; five body sentences plus metadata pass")
    try require(!requirements.issues(in: valid.replacingOccurrences(of: "https://example.com/", with: "https://invented.example/"), sources: [source.output]).isEmpty,
                "invented source links cannot pass")
    try require(WorkDraftRequirements(goal: "Write five body sentences", instruction: "").sentenceCounts == [5] && WorkDraftRequirements(goal: "Write five sentences", instruction: "5문장").sentenceCounts == [5], "English and Korean counts agree")
    try require(WorkDraftRequirements(goal: "최대 5문장", instruction: "").issues(in: invalid, sources: []).isEmpty && WorkDraftRequirements(goal: "at least five sentences", instruction: "").issues(in: invalid, sources: []).count == 1,
                "maximum and minimum counts do not become exact-count instructions")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-draft-check-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let plan = WorkPlan(goal: goal, steps: [
        .init(id: 1, title: "자료", kind: .readPage, instruction: "https://example.com"),
        .init(id: 2, title: "초안", kind: .draft, instruction: goal, dependencies: [1]),
        .init(id: 3, title: "저장", kind: .saveDocument, instruction: "저장", dependencies: [2])
    ])
    let artifacts = WorkArtifacts(directory: directory)
    let probe = DraftProbe([invalid, valid])
    let generator: WorkTextGenerator = live ? .codex(executable: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex"), logDirectory: directory.appendingPathComponent("logs")) : .init { _, input in await probe.generate(input) }
    let executor = WorkStepExecutor(generator: generator, artifacts: artifacts, confirm: { _ in .declined })
    var initial = WorkPlanState(plan: plan); initial.results[0] = source
    let finished = try await WorkPlanRunner(verify: { _ in }) { step, deps in
        try await executor.perform(step, dependencies: deps, goal: goal)
    }.run(plan, resuming: initial) { _ in }
    try require(finished.isComplete && requirements.issues(in: finished.results[1].output, sources: [source.output]).isEmpty,
                "validated draft reaches the real saved file")
    try require(try String(contentsOf: artifacts.location(step: 3), encoding: .utf8) == finished.results[1].output, "saved file contains only the accepted draft")
    if live { print("DARVIS_WORK_DRAFT_LIVE_OK"); return }
    let inputs = await probe.inputs
    try require(inputs.count == 2 && inputs[1].contains("현재 4문장") && finished.results[1].draftCheck?.repairs == 1,
                "repair receives the failing condition and stops as soon as it passes")

    let failureProbe = DraftProbe([invalid])
    let failureArtifacts = WorkArtifacts(directory: directory.appendingPathComponent("failed"))
    let failing = WorkStepExecutor(generator: .init { _, input in await failureProbe.generate(input) }, artifacts: failureArtifacts, confirm: { _ in .declined })
    let failed = try await WorkPlanRunner(verify: { _ in }) { step, deps in
        try await failing.perform(step, dependencies: deps, goal: goal)
    }.run(plan, resuming: initial) { _ in }
    let count = await failureProbe.inputs.count
    try require(count == 3 && failed.results[1].status == .unknown && failed.results[1].output == invalid && failed.results[2].status == .blocked && !FileManager.default.fileExists(atPath: failureArtifacts.location(step: 3).path),
                "two repairs exhaust into review-needed with draft preserved and storage blocked")
    let roundTrip = try JSONDecoder().decode(WorkPlanState.self, from: JSONEncoder().encode(failed))
    try require(roundTrip == failed, "check criteria and repair count survive persistence")
    var old = initial; old.results[1].status = .completed; old.results[1].output = invalid
    let recovered = try await WorkPlanRunner(verify: { _ in }) { _, _ in throw CheckError.failed("invalid old draft reached storage") }.run(plan, resuming: old) { _ in }
    try require(recovered.results[1].status == .unknown && recovered.results[2].status == .blocked, "resume rechecks legacy completed drafts before storage")
    print("DARVIS_WORK_DRAFT_OK")
}
