import Foundation
import DarvisCore
import DarvisHost

private actor ScreenDraftProbe {
    var calls = 0
    let answers: [String]
    init(_ answers: [String]) { self.answers = answers }
    func next() -> String { defer { calls += 1 }; return answers[min(calls, answers.count-1)] }
}

func screenGroundingCheck() async throws {
    let quote = "Only one writer at a time."
    let evidence = ScreenEvidence(url: "https://example.com/", title: "Fixture", regions: [
        .init(id: "S1R1", text: quote, method: "화면 텍스트", viewport: 1, x: 10, y: 10, width: 200, height: 20)
    ], viewports: 1, complete: true)
    var read = WorkStepResult(id: 1); read.status = .completed; read.screenEvidence = evidence; read.output = evidence.modelText
    let plan = WorkPlan(goal: "읽은 화면만 근거로 요약하고 출처 링크를 넣어 저장", steps: [
        .init(id: 1, title: "읽기", kind: .readPage, instruction: "https://example.com/"),
        .init(id: 2, title: "초안", kind: .draft, instruction: "근거로 요약", dependencies: [1]),
        .init(id: 3, title: "저장", kind: .saveDocument, instruction: "저장", dependencies: [2])
    ])
    let good = #"{"text":"동시에 쓰는 작업은 하나입니다. [S1R1]\n출처: https://example.com/","citations":[{"id":"S1R1","quote":"Only one writer at a time."}]}"#
    let invented = good.replacingOccurrences(of: "Only one writer at a time.", with: "Unlimited writers are supported.")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("screen-grounding-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let wrongID = good.replacingOccurrences(of: "S1R1", with: "S1R999")
    let probe = ScreenDraftProbe([wrongID, good, #"{"unsupported":[]}"#])
    let executor = WorkStepExecutor(generator: .init { _, _ in await probe.next() }, artifacts: .init(directory: directory), confirm: { _ in .declined })
    var initial = WorkPlanState(plan: plan); initial.results[0] = read
    let result = try await WorkPlanRunner(verify: { _ in }) { step, deps in try await executor.perform(step, dependencies: deps, goal: plan.goal) }.run(plan, resuming: initial) { _ in }
    try require(result.isComplete && result.results[1].draftCheck?.repairs == 1 && result.results[1].draftCheck?.groundingPassed == true, "invented region IDs fail before repair; observed quotation plus grounding pass reaches storage")
    let forgedProbe = ScreenDraftProbe([invented, #"{"unsupported":[]}"#])
    let forged = WorkStepExecutor(generator: .init { _, _ in await forgedProbe.next() }, confirm: { _ in .declined })
    let corrected = try await forged.perform(plan.steps[1], dependencies: [read], goal: plan.goal)
    try require(corrected.draftCheck?.screenQuotes == ["S1R1": quote], "model-supplied fake quotations are replaced with locally observed original text")
    let idsOnly = #"{"text":"동시에 쓰는 작업은 하나입니다. [S1R1]\n출처: https://example.com/","citations":[]}"#
    let formatProbe = ScreenDraftProbe(["not json", "```json\n" + idsOnly + "\n```", "```json\n{\"unsupported\":[]}\n```"])
    let formatExecutor = WorkStepExecutor(generator: .init { _, _ in await formatProbe.next() }, confirm: { _ in .declined })
    let formatRecovered = try await formatExecutor.perform(plan.steps[1], dependencies: [read], goal: plan.goal)
    try require(formatRecovered.draftCheck?.repairs == 1 && formatRecovered.draftCheck?.groundingPassed == true && formatRecovered.draftCheck?.screenQuotes == ["S1R1": quote], "malformed draft retries; fenced JSON still requires real quotes and a valid verdict")
    let verdictProbe = ScreenDraftProbe([idsOnly, "invalid verdict", idsOnly, #"{"unsupported":[]}"#])
    let verdictExecutor = WorkStepExecutor(generator: .init { _, _ in await verdictProbe.next() }, confirm: { _ in .declined })
    let verdictRecovered = try await verdictExecutor.perform(plan.steps[1], dependencies: [read], goal: plan.goal)
    try require(verdictRecovered.draftCheck?.repairs == 1 && verdictRecovered.draftCheck?.groundingPassed == true, "invalid semantic verdict is retried without treating it as approval")
    let brokenProbe = ScreenDraftProbe(["invalid JSON"])
    let brokenExecutor = WorkStepExecutor(generator: .init { _, _ in await brokenProbe.next() }, confirm: { _ in .declined })
    let exhausted = try await WorkPlanRunner(verify: { _ in }) { step, deps in try await brokenExecutor.perform(step, dependencies: deps, goal: plan.goal) }.run(plan, resuming: initial) { _ in }
    try require(exhausted.results[1].status == .unknown && exhausted.results[2].status == .blocked && exhausted.results[1].draftCheck?.groundingPassed != true, "repeated malformed responses never reach storage")
    let attachProbe = ScreenDraftProbe([idsOnly, #"{"unsupported":[]}"#])
    let attaching = WorkStepExecutor(generator: .init { _, _ in await attachProbe.next() }, confirm: { _ in .declined })
    let attached = try await attaching.perform(plan.steps[1], dependencies: [read], goal: plan.goal)
    try require(attached.draftCheck?.screenQuotes == ["S1R1": quote] && attached.draftCheck?.groundingPassed == true, "missing quotes are attached from actual observed regions before semantic validation")
    let missingProbe = ScreenDraftProbe([idsOnly.replacingOccurrences(of: "S1R1", with: "S1R999")])
    let missing = WorkStepExecutor(generator: .init { _, _ in await missingProbe.next() }, confirm: { _ in .declined })
    let unknown = try await WorkPlanRunner(verify: { _ in }) { step, deps in try await missing.perform(step, dependencies: deps, goal: plan.goal) }.run(plan, resuming: initial) { _ in }
    try require(unknown.results[1].status == .unknown && unknown.results[2].status == .blocked, "an invented region ID cannot be filled or saved")
    var rangedRead = read
    rangedRead.screenEvidence?.regions.append(.init(id: "S1R2", text: "Readers can run concurrently.", method: "화면 텍스트", viewport: 1, x: 10, y: 40, width: 240, height: 20))
    let rangeProbe = ScreenDraftProbe([idsOnly.replacingOccurrences(of: "[S1R1]", with: "[S1R1-S1R2]"), #"{"unsupported":[]}"#])
    let rangeExecutor = WorkStepExecutor(generator: .init { _, _ in await rangeProbe.next() }, confirm: { _ in .declined })
    let rangeResult = try await rangeExecutor.perform(plan.steps[1], dependencies: [rangedRead], goal: plan.goal)
    try require(rangeResult.draftCheck?.screenQuotes?.count == 2 && rangeResult.draftCheck?.groundingPassed == true, "short source ranges attach every actual region before claim validation")
    let broadProbe = ScreenDraftProbe([idsOnly.replacingOccurrences(of: "[S1R1]", with: "[S1R1-S1R999999999]")])
    let broadExecutor = WorkStepExecutor(generator: .init { _, _ in await broadProbe.next() }, confirm: { _ in .declined })
    let broad = try await WorkPlanRunner(verify: { _ in }) { step, deps in try await broadExecutor.perform(step, dependencies: deps, goal: plan.goal) }.run(plan, resuming: initial) { _ in }
    try require(broad.results[1].status == .unknown && broad.results[2].status == .blocked, "whole-page or oversized citation ranges are bounded and blocked")
    let bad = ScreenDraftProbe([wrongID])
    let reject = WorkStepExecutor(generator: .init { _, _ in await bad.next() }, confirm: { _ in .declined })
    let failed = try await WorkPlanRunner(verify: { _ in }) { step, deps in try await reject.perform(step, dependencies: deps, goal: plan.goal) }.run(plan, resuming: initial) { _ in }
    try require(failed.results[1].status == .unknown && failed.results[2].status == .blocked, "unobserved regions never reach storage after repairs exhaust")
    let wrong = good.replacingOccurrences(of: "동시에 쓰는 작업은 하나입니다.", with: "동시에 무제한으로 쓸 수 있습니다.")
    let unsupported = #"{"unsupported":["무제한 동시 쓰기는 one writer 인용문과 모순됩니다."]}"#
    let contradiction = ScreenDraftProbe([wrong, unsupported, wrong, unsupported, wrong, unsupported])
    let contradicting = WorkStepExecutor(generator: .init { _, _ in await contradiction.next() }, confirm: { _ in .declined })
    let blocked = try await WorkPlanRunner(verify: { _ in }) { step, deps in try await contradicting.perform(step, dependencies: deps, goal: plan.goal) }.run(plan, resuming: initial) { _ in }
    try require(blocked.results[1].status == .unknown && blocked.results[2].status == .blocked && blocked.results[1].draftCheck?.groundingPassed == false, "a real quotation with an unsupported claim still blocks storage")
    var old = initial; old.results[1].status = .completed; old.results[1].output = "추측한 결과. 출처: https://example.com/"
    let resumed = try await WorkPlanRunner(verify: { _ in }) { _, _ in throw CheckError.failed("unsafe resume") }.run(plan, resuming: old) { _ in }
    try require(resumed.results[1].status == .unknown && resumed.results[2].status == .blocked, "resume blocks a draft without observed supporting quotations")
    print("DARVIS_SCREEN_GROUNDING_OK")
}
