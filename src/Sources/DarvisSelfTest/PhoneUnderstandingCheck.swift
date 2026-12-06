import Foundation
import DarvisCore
import DarvisUI

@MainActor
func phoneUnderstandingCheck() async throws {
    setbuf(stdout, nil)
    let preview = PhoneCallController.preview("understanding", model: DarvisViewModel())
    try require(preview.line == PhoneCallController.understandingLine && preview.characterState == .thinking,
                "the understanding preview shows 알아듣는 중… (\(preview.line))")
    let model = DarvisViewModel(client: UnderstandingClient())
    model.isDemo = false
    model.isConnected = true
    let release = UnderstandingGate()
    let host = PhoneCallJudgeHost(supportsAddressee: { true }, judge: { _, _ in await release.wait(); return .toDarvis })
    let call = PhoneCallController(model: model, host: host)
    var sent: [String] = []
    call.send = { text, _ in sent.append(text) }
    await call.start()
    try require(call.gateOn, "the phone call's gate is on")
    try require(call.line == "듣는 중", "idle: 듣는 중 (\(call.line))")
    call.heard(HandsFreeUtterance(text: "README 고쳐 줘", approvalID: nil, startedAt: Date(), voiced: 1))
    try require(call.line == PhoneCallController.understandingLine, "while the Mac judges the line the phone shows 알아듣는 중… (\(call.line))")
    await release.open()
    try await understandingSettle("judged") { sent == ["README 고쳐 줘"] }
    try require(call.line != PhoneCallController.understandingLine, "once sent it no longer shows 알아듣는 중…")
    _ = call.end()
    let gateRelease = UnderstandingGate()
    let sideHost = PhoneCallJudgeHost(supportsAddressee: { await gateRelease.wait(); return true },
                                      judge: { _, _ in .notForDarvis(AddresseeReason.person) })
    let early = PhoneCallController(model: model, host: sideHost)
    early.awaitingGate = true
    var earlySent: [String] = []
    early.send = { text, _ in earlySent.append(text) }
    let startTask = Task { await early.start() }
    early.heard(HandsFreeUtterance(text: "여보 저녁 뭐 먹을까", approvalID: nil, startedAt: Date(), voiced: 1))
    try require(earlySent.isEmpty && early.understanding, "utterance during awaitingGate waits instead of sending directly")
    await gateRelease.open()
    await startTask.value
    try await understandingSettle("side talk ignored") { early.ignored?.text == "여보 저녁 뭐 먹을까" }
    try require(earlySent.isEmpty, "side talk heard while awaitingGate was ignored after gate opened")
    _ = early.end()
    let hangupGate = UnderstandingGate()
    let neverFinish = UnderstandingGate()
    let slowHost = PhoneCallJudgeHost(supportsAddressee: { await hangupGate.wait(); return true },
                                      judge: { _, _ in await neverFinish.wait(); return .toDarvis })
    let hungUp = PhoneCallController(model: model, host: slowHost)
    hungUp.awaitingGate = true
    let hungStart = Task { await hungUp.start() }
    hungUp.heard(HandsFreeUtterance(text: "지금 커밋해 줘", approvalID: nil, startedAt: Date(), voiced: 1))
    await hangupGate.open()
    await hungStart.value
    try await understandingSettle("judging started") { hungUp.judgingLines == 1 }
    let summary = hungUp.end()
    await neverFinish.open()
    try require(summary.ignored == ["지금 커밋해 줘"], "hanging up mid-judge keeps gate-queued utterance in ignored (\(summary.ignored))")
    print("PASS: the phone shows 알아듣는 중… while it recognises and judges")
    print("DARVIS_PHONE_UNDERSTANDING_OK")
}

@MainActor
private func understandingSettle(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<500 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("phone understanding did not settle: \(label)")
}

private actor UnderstandingGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

@MainActor
private final class UnderstandingClient: DarvisClient {
    nonisolated func listTasks() async throws -> [TaskRecord] { [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        TaskRecord(requestID: request.requestID, kind: .conversation, title: request.prompt, prompt: request.prompt,
                   target: "Darvis", status: .running)
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
    }
    nonisolated func cancel(_ id: UUID) async throws -> TaskRecord {
        TaskRecord(id: id, kind: .conversation, title: "cancelled", prompt: "", target: "Darvis", status: .cancelled)
    }
}
