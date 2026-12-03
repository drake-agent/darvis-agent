import Foundation
import DarvisCore
@_spi(SelfTest) import DarvisUI

private func expect(_ ok: Bool, _ label: String) throws {
    if !ok { throw CheckError.failed("dasks turns: \(label)") }
}

private let gateBoardJSON = #"""
{"tasks":[
 {"id":"darvis.t-gate","title":"gate","status":"blocked-on-user","needs_user":"허용할지 정해 주세요","version":4,"updated":"2026-11-25T01:00:00Z",
  "decision_request":{"card":"darvis.t-gate","revision":4,"scope":"card: darvis.t-gate\nrevision: 4\nasks: approve or reject\n","scope_hash":"x"}},
 {"id":"darvis.t-gate-2","title":"gate 2","status":"blocked-on-user","needs_user":"허용할지 정해 주세요","version":6,"updated":"2026-11-25T02:00:00Z",
  "decision_request":{"card":"darvis.t-gate-2","revision":6,"scope":"card: darvis.t-gate-2\nrevision: 6\nasks: approve or reject\n","scope_hash":"y"}}
]}
"""#

@MainActor func dasksRetapCommentCheck() async throws {
    let board = URL(string: "http://board-gate.test:4747")!
    let stored = DasksAnswered.key(for: board)
    UserDefaults.standard.removeObject(forKey: stored)
    defer { UserDefaults.standard.removeObject(forKey: stored) }
    let fake = FakeBoard()
    fake.tasksJSON = gateBoardJSON
    fake.revisions = ["darvis.t-gate": 4, "darvis.t-gate-2": 6]
    fake.decided = ["darvis.t-gate": "approve"]
    fake.comments = ["darvis.t-gate": ""]
    let model = DasksTurnsModel(client: DasksBoardClient(board: board, passphrases: .memory("right"), transport: { r in fake.handle(r) }))
    await model.refresh()
    guard let gate = model.turns.first(where: { $0.id == "darvis.t-gate" }), let decision = gate.decision else {
        throw CheckError.failed("dasks turns: the gate card is a signable decision (\(model.turns.map(\.id)))")
    }
    try expect(gate.card.status != "review", "the gate card shows the 답 field")
    let condition = "검증이 끝난 뒤에만 허용"
    model.drafts[gate.id] = condition
    await model.tap(.decide(decision, .approve, comment: condition), key: gate.answerKey)
    try expect(model.drafts[gate.id] == condition, "the 답 draft is kept after a same-choice 409 without it (\(model.drafts[gate.id] ?? "nil"))")
    try expect(model.notice?.id == gate.id && model.notice?.ok == false, "the notice is an error (\(String(describing: model.notice)))")
    try expect(model.notice?.text.contains("답은 기록되지 않았어요") == true, "the notice says the 답 was not recorded (\(model.notice?.text ?? "nil"))")
    try expect(fake.decided.count == 1 && fake.comments["darvis.t-gate"] == "", "the board still holds one decision, no comment")
    try expect(!DasksAnswered(board: board).keys.contains(gate.answerKey) && !model.answered.contains(gate.id), "no answered key is stored")
    try expect(model.turns.contains { $0.id == gate.id }, "the card stays listed")
    await model.refresh()
    try expect(model.notice?.ok == false && model.notice?.text.contains("답은 기록되지 않았어요") == true, "the notice survives a refresh")
    try expect(model.listNotice == nil, "the card shows the notice while it is listed")
    let listed = fake.tasksJSON
    fake.tasksJSON = #"{"tasks":[]}"#
    await model.refresh()
    try expect(model.turns.isEmpty && model.listNotice?.contains("답은 기록되지 않았어요") == true, "the list shows the notice after the card left")
    try expect(model.drafts[gate.id] == condition, "the draft is still kept")
    fake.tasksJSON = listed
    await model.refresh()

    guard let gate2 = model.turns.first(where: { $0.id == "darvis.t-gate-2" }), let decision2 = gate2.decision else {
        throw CheckError.failed("dasks turns: the second gate card is a signable decision")
    }
    fake.decided["darvis.t-gate-2"] = "approve"
    fake.comments["darvis.t-gate-2"] = condition
    model.drafts[gate2.id] = condition
    await model.tap(.decide(decision2, .approve, comment: condition), key: gate2.answerKey)
    try expect(model.notice?.ok == true && model.drafts[gate2.id] == nil, "a retap with the recorded 답 reads as done and clears the draft")
    try expect(fake.decided.count == 2, "no new decision")
    func conflict(_ comment: Any?) -> Data {
        var decision: [String: Any] = ["card": "c", "choice": "approve"]
        if let comment { decision["comment"] = comment }
        return try! JSONSerialization.data(withJSONObject: ["error": "already decided", "decision": decision])
    }
    try expect(DasksBoardClient.sameComment(conflict(nil), sent: nil) && DasksBoardClient.sameComment(conflict(""), sent: "  "), "empty both ways matches")
    try expect(!DasksBoardClient.sameComment(conflict(NSNull()), sent: nil) && !DasksBoardClient.sameComment(conflict(3), sent: nil), "a non-string comment never matches")
    try expect(DasksBoardClient.sameComment(conflict("허용"), sent: " 허용 ") && !DasksBoardClient.sameComment(conflict("허용"), sent: nil), "trimmed text matches; a held comment is not an empty send")
}
