import Foundation
import DarvisCore
@_spi(SelfTest) import DarvisUI

@MainActor func dasksQuestionsCheck() async throws {
    try dasksQuestionsDecodeCheck()
    try dasksHoldTurnCheck()
    try await dasksChainCheck()
    try await dasksChainSkipAndCancelCheck()
    try await dasksProgressCheck()
    try await dasksQuestionRowTapCheck()
    try await dasksOneAnswerSurfaceCheck()
    try await dasksChainDraftCheck()
    try await dasksVoiceSkipsPRTurnCheck()
    try await dasksVoiceTargetCheck()
    try await dasksVoiceOnScreenCheck()
    try await dasksVoiceTargetCollapsedRowCheck()
    try await dasksQuestionsDownCheck()
    try await dasksQuestionsGuestCheck()
    print("DASKS_QUESTIONS_OK")
}

private func expect(_ ok: Bool, _ label: String) throws {
    if !ok { throw CheckError.failed("dasks questions: \(label)") }
}

private func request(_ card: String, _ revision: Int) -> String {
    #"{"card":"\#(card)","revision":\#(revision),"scope":"card: \#(card)\nrevision: \#(revision)\nstatus: review\nasks: approve or reject\n","scope_hash":"h","choices":["approve","reject"]}"#
}

private func questionsJSON(bundle: [(String, Int, Bool)] = [("ember.t-a", 2580, true), ("ember.t-b", 2581, true), ("ember.t-c", 2582, true)]) -> String {
    let cards = bundle.map { id, pr, hasRequest in
        #"{"id":"\#(id)","title":"\#(id) 제목","pr":"https://github.com/acme-ax/ws/pull/\#(pr)","status":"review","decision_request":\#(hasRequest ? request(id, pr % 100) : "null"),"alex_ask":null,"progress_url":"/#/card/\#(id)"}"#
    }.joined(separator: ",")
    return #"""
    {"day":"2026-11-29","now":"2026-11-29T14:00:00.000Z","items":[
     {"key":"bundle1","text":"[머지 승인] Ember PR 3개를 #2580부터 순서대로 머지 (카드 3개)","first_seen":"2026-11-25T14:24:11.000Z","age_days":3.99,"bundle":true,"cards":[\#(cards)]},
     {"key":"single1","text":"[회사] PR 2799를 보고 머지해 주세요.","first_seen":"2026-11-29T13:00:00.000Z","age_days":0.04,"bundle":false,"cards":[{"id":"ember.t-single","title":"한 장","pr":"https://github.com/acme-ax/ws/pull/2799","status":"review","decision_request":\#(request("ember.t-single", 4)),"alex_ask":null,"progress_url":"/#/card/ember.t-single"}]},
     {"key":"ask1","text":"[취향] 가족방 안건 사본을 v1에 넣을까요?","age_days":1.5,"bundle":false,"cards":[{"id":"everest.t-halo-8","title":"Halo","pr":"","status":"blocked-on-user","decision_request":null,"alex_ask":{"q":"넣을까?"},"progress_url":"/#/card/everest.t-halo-8"}]},
     {"key":"plain1","text":"[기타] 선장이 합치거나 돌려보내요","age_days":2.7,"bundle":false,"cards":[{"id":"shared.t-plain","title":"plain","status":"review","decision_request":null}]},
     {"key":"broken"}
    ],"stale_count":0,"off_list_count":0}
    """#
}

private let cardJSON: String = {
    let rows = (1...10).map { i in
        #"{"at":"2026-11-29T2\#(i % 10):00:00+09:00","actor":"claude-code@macbook","action":"note","note":"단계 \#(i)"}"#
    }.joined(separator: ",")
    return #"{"id":"ember.t-a","title":"Ember apps: append-only version store","title_ko":"Ember 앱: 지울 수 없는 판 저장소","goal":"ember","status":"review","priority":"p1","version":"4","now":"PR 리뷰 끝, 머지 기다림","pr":"https://github.com/acme-ax/ws/pull/2580","result":"","activity":[\#(rows)]}"#
}()

private let conditionCard = "darvis.t-cond"
private let conditionQuestion = #"{"key":"cond1","text":"[결정] 배포할까요?","age_days":0.5,"bundle":false,"cards":[{"id":"darvis.t-cond","title":"조건","pr":"","status":"blocked-on-user","decision_request":\#(request("darvis.t-cond", 3)),"alex_ask":null}]}"#
private let conditionPairQuestion = #"{"key":"cond2","text":"[결정] 둘 다 볼까요?","age_days":0.5,"bundle":false,"cards":[{"id":"darvis.t-cond","title":"조건","pr":"","status":"blocked-on-user","decision_request":\#(request("darvis.t-cond", 3)),"alex_ask":null},{"id":"shared.t-plain2","title":"plain","status":"review","decision_request":null}]}"#
private let conditionTask = #"{"id":"darvis.t-cond","title":"조건","status":"blocked-on-user","needs_user":"배포할까요?","version":3,"decision_request":\#(request("darvis.t-cond", 3))},"#

private let tasksJSON = #"""
{"tasks":[
 {"id":"ember.t-single","title":"한 장","status":"review","pr":"https://github.com/acme-ax/ws/pull/2799","version":4,"decision_request":{"card":"ember.t-single","revision":4,"scope":"card: ember.t-single\nrevision: 4\nstatus: review\nasks: approve or reject\n","choices":["approve","reject"]}},
 {"id":"dash.t-blocked","title":"blocked","status":"blocked-on-user","needs_user":"정해 주세요","version":2}
]}
"""#

private final class QuestionsBoard: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []
    var questions = questionsJSON()
    var tasks = tasksJSON
    var questionsDown = false
    var decisionCodes: [Int] = []
    private var session: String?

    func handle(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        requests.append(r)
        let path = r.url?.path ?? ""
        func answer(_ code: Int, _ text: String, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            (Data(text.utf8), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
        }
        switch (r.httpMethod ?? "GET", path) {
        case ("GET", "/api/questions"): return questionsDown ? answer(500, #"{"error":"down"}"#) : answer(200, questions)
        case ("GET", "/api/tasks"): return answer(200, tasks)
        case ("GET", "/api/asks"): return answer(200, #"{"items":[]}"#)
        case ("GET", "/api/tasks/ember.t-a"): return answer(200, cardJSON)
        case ("POST", "/api/session"):
            session = "sid\(requests.count)"
            return answer(200, #"{"ok":true,"csrf":"csrf-\#(session!)"}"#, headers: ["Set-Cookie": "dasks_session=\(session!); Path=/"])
        case ("POST", "/api/decisions"):
            guard let session, r.value(forHTTPHeaderField: "Cookie") == "dasks_session=\(session)",
                  r.value(forHTTPHeaderField: "x-dasks-csrf") == "csrf-\(session)" else { return answer(401, #"{"error":"login"}"#) }
            let code = decisionCodes.isEmpty ? 201 : decisionCodes.removeFirst()
            return code == 409 ? answer(409, #"{"error":"the card changed since it was shown; reload it"}"#) : answer(code, #"{"ok":true}"#)
        default: return answer(404, #"{"error":"not found"}"#)
        }
    }

    var all: [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    var decisions: [[String: Any]] {
        all.filter { $0.httpMethod == "POST" && $0.url?.path == "/api/decisions" }
            .map { (try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]) ?? [:] }
    }
    var writes: [URLRequest] { all.filter { ($0.httpMethod ?? "GET") != "GET" && $0.url?.path != "/api/session" } }
}

private let questionsBoardURL = URL(string: "http://questions.test:4747")!

@MainActor private func questionsModel(_ fake: QuestionsBoard) -> DasksTurnsModel {
    UserDefaults.standard.removeObject(forKey: DasksAnswered.key(for: questionsBoardURL))
    return DasksTurnsModel(client: DasksBoardClient(board: questionsBoardURL, passphrases: .memory("right"), transport: { r in fake.handle(r) }))
}

private func dasksQuestionsDecodeCheck() throws {
    let doc = try JSONDecoder().decode(DasksQuestionsDoc.self, from: Data(questionsJSON().utf8))
    try expect(doc.items.count == 4, "4 questions, the broken item skipped (\(doc.items.count))")
    let bundle = doc.items[0], single = doc.items[1], ask = doc.items[2], plain = doc.items[3]
    try expect(bundle.bundle && bundle.cards.map(\.id) == ["ember.t-a", "ember.t-b", "ember.t-c"] && bundle.approvable.count == 3, "the bundle in PR order")
    try expect(bundle.cards.first?.prNumber == "#2580" && bundle.ageLabel == "3일째", "PR number and age (\(bundle.ageLabel ?? "nil"))")
    try expect(single.ageLabel == "오늘" && single.cards.first?.decision?.revision == 4, "a single decision")
    try expect(ask.cards.first?.hasAlexAsk == true && ask.cards.first?.pr == nil && ask.cards.first?.approveRequest == nil, "an open 질문 card, empty pr is nil")
    try expect(plain.cards.first?.pr == nil && plain.cards.first?.hasAlexAsk == false && plain.cards.first?.decision == nil, "missing alex_ask and pr decode")
    let key = single.cards[0].decisionKey!
    try expect(single.dropping([key]).cards.isEmpty && bundle.dropping([key]).cards.count == 3, "answered keys drop cards")
    try expect((try? JSONDecoder().decode(DasksQuestionsDoc.self, from: Data(#"{"questions":[]}"#.utf8))) == nil, "another shape fails")
}

private func dasksHoldTurnCheck() throws {
    let hold = DasksCard(id: "ember.t-x", title: "x", status: "review", pr: "https://github.com/acme-ax/ws/pull/1", version: 4,
                         decisionRequest: DasksDecisionRequest(card: "ember.t-x", revision: 4, scope: "asks: approve or reject"))
    try expect(DasksTurns.isTurn(hold), "review + PR + decision_request + empty needs_user is a turn")
    let draft = DasksCard(id: "ember.t-x", title: "x", status: "review", pr: "https://github.com/acme-ax/ws/pull/1", prDraft: true, version: 4,
                          decisionRequest: hold.decisionRequest)
    try expect(DasksTurns.isTurn(draft), "a draft PR the board still asks about is a turn too")
    try expect(!DasksTurns.isTurn(DasksCard(id: "ember.t-x", title: "x", status: "review", pr: "https://github.com/acme-ax/ws/pull/1", version: 4)),
               "no decision_request → no turn")
    try expect(!DasksTurns.isTurn(DasksCard(id: "ember.t-x", title: "x", status: "review", version: 4, decisionRequest: hold.decisionRequest)),
               "no PR → no turn")
    try expect(DasksTurns.turns([hold]).first?.decision != nil, "the hold is signable in the turns list")
}

@MainActor private func dasksChainCheck() async throws {
    let fake = QuestionsBoard()
    let model = questionsModel(fake)
    await model.refresh()
    try expect(model.questions.count == 4, "the model holds the questions (\(model.questions.count))")
    try expect(model.turns.contains { $0.id == "ember.t-single" }, "the hold card is in the turns list")
    let bundle = model.questions[0]
    model.confirmChain(bundle)
    guard let chain = model.pendingChain else { throw CheckError.failed("dasks questions: 모두 허용 opens a confirmation") }
    try expect(chain.requests.count == 3 && fake.decisions.isEmpty, "nothing sent before 허용")
    await model.approveChain(chain)
    let sent = fake.decisions
    try expect(sent.map { $0["card"] as? String ?? "" } == ["ember.t-a", "ember.t-b", "ember.t-c"], "3 POSTs in PR order (\(sent.map { $0["card"] ?? "" }))")
    for (body, (card, revision)) in zip(sent, [("ember.t-a", 80), ("ember.t-b", 81), ("ember.t-c", 82)]) {
        try expect(body["choice"] as? String == "approve" && body["revision"] as? Int == revision
                   && body["scope"] as? String == "card: \(card)\nrevision: \(revision)\nstatus: review\nasks: approve or reject\n"
                   && Set(body.keys) == ["card", "revision", "scope", "choice"], "\(card) signs its own revision and scope")
    }
    try expect(model.chainResult?.text == "3개 허용" && model.chainResult?.ok == true, "result line (\(model.chainResult?.text ?? "nil"))")
    try expect(model.chainCards.isEmpty, "the cards are free again")

    let stopFake = QuestionsBoard()
    stopFake.decisionCodes = [201, 409, 201]
    let stopModel = questionsModel(stopFake)
    await stopModel.refresh()
    stopModel.confirmChain(stopModel.questions[0])
    await stopModel.approveChain(stopModel.pendingChain!)
    try expect(stopFake.decisions.map { $0["card"] as? String ?? "" } == ["ember.t-a", "ember.t-b"], "2 POSTs, the third not sent")
    let line = stopModel.chainResult?.text ?? ""
    try expect(line.hasPrefix("1/3 허용 · ember.t-b에서 멈춤: ") && stopModel.chainResult?.ok == false, "stopped line (\(line))")
    try expect(stopModel.questions.first { $0.key == "bundle1" }?.cards.map(\.id) == ["ember.t-b", "ember.t-c"], "answered card left the row")
}

@MainActor private func dasksChainSkipAndCancelCheck() async throws {
    let fake = QuestionsBoard()
    let model = questionsModel(fake)
    await model.refresh()
    model.confirmChain(model.questions[0])
    model.cancelChain()
    try expect(model.pendingChain == nil && fake.writes.isEmpty, "cancel → 0 POSTs")

    let none = QuestionsBoard()
    none.questions = questionsJSON(bundle: [("ember.t-a", 2580, false), ("ember.t-b", 2581, false)])
    let noneModel = questionsModel(none)
    await noneModel.refresh()
    try expect(noneModel.questions[0].approvable.isEmpty, "a bundle with 0 requests shows no button")
    noneModel.confirmChain(noneModel.questions[0])
    try expect(noneModel.pendingChain == nil && none.writes.isEmpty, "and opens no confirmation")

    let some = QuestionsBoard()
    some.questions = questionsJSON(bundle: [("ember.t-a", 2580, true), ("ember.t-b", 2581, false), ("ember.t-c", 2582, true)])
    let someModel = questionsModel(some)
    await someModel.refresh()
    try expect(someModel.questions[0].approvable.count == 2 && someModel.questions[0].skipped == 1, "2 to sign, 1 skipped")
    someModel.confirmChain(someModel.questions[0])
    await someModel.approveChain(someModel.pendingChain!)
    try expect(some.decisions.map { $0["card"] as? String ?? "" } == ["ember.t-a", "ember.t-c"], "2 POSTs")
    try expect(someModel.chainResult?.text == "2개 허용 · 건너뜀 1개", "skip line (\(someModel.chainResult?.text ?? "nil"))")
}

@MainActor private func dasksProgressCheck() async throws {
    let fake = QuestionsBoard()
    let model = questionsModel(fake)
    let result = await model.progress("ember.t-a")
    guard case .success(let card) = result else { throw CheckError.failed("dasks questions: 진행 보기 reads the card (\(result))") }
    let sent = fake.all
    try expect(sent.count == 1 && sent[0].httpMethod == "GET" && sent[0].url?.path == "/api/tasks/ember.t-a"
               && sent[0].value(forHTTPHeaderField: "Cookie") == nil, "진행 보기 sends only GET api/tasks/<id>")
    try expect(card.title == "Ember 앱: 지울 수 없는 판 저장소" && card.status == "review" && card.now == "PR 리뷰 끝, 머지 기다림"
               && card.pr == "https://github.com/acme-ax/ws/pull/2580" && card.result == nil, "the card's fields")
    try expect(card.activity.count == 8 && card.activity.first?.detail == "단계 10" && card.activity.last?.detail == "단계 3", "last 8 activity, newest first")
    try expect(DasksProgressSheet.line(card.activity[0]) == "11-29 20:00 · claude-code@macbook · note · 단계 10", "activity line (\(DasksProgressSheet.line(card.activity[0])))")
    try expect((try? DasksCardProgress.decode(Data(cardJSON.utf8), id: "ember.t-b")) == nil, "a different card is refused")
    let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../DarvisUI/DasksQuestionsViews.swift").standardized, encoding: .utf8)
    guard let start = source.range(of: "public struct DasksProgressSheet") else { throw CheckError.failed("dasks questions: sheet source") }
    let sheet = source[start.lowerBound...]
    for write in ["tap(", "record(", "approveChain", "confirmChain", "answerAsk", ".decide("] {
        try expect(!sheet.contains(write), "the 진행 보기 sheet has no write path (\(write))")
    }
}

@MainActor private func dasksQuestionRowTapCheck() async throws {
    let fake = QuestionsBoard()
    fake.decisionCodes = [409, 201]
    let model = questionsModel(fake)
    await model.refresh()
    let card = model.questions[0].cards[0]
    guard case .choices(let request) = model.route(card) else { throw CheckError.failed("dasks questions: a card with no turn gets its choices") }
    await model.tap(.decide(request, .approve, comment: nil), key: request.answerKey)
    try expect(model.notice?.id == request.card && model.notice?.ok == false, "a refused row tap keeps its reason (\(String(describing: model.notice)))")
    await model.tap(.decide(request, .approve, comment: nil), key: request.answerKey)
    try expect(model.notice?.ok == true && fake.decisions.count == 2, "the second tap is recorded")
    try expect(model.questions.first { $0.key == "bundle1" }?.cards.map(\.id) == ["ember.t-b", "ember.t-c"], "the answered card left its row")
}

@MainActor private func dasksOneAnswerSurfaceCheck() async throws {
    let fake = QuestionsBoard()
    fake.questions = questionsJSON().replacingOccurrences(of: #"{"key":"broken"}"#, with: conditionQuestion)
    fake.tasks = tasksJSON.replacingOccurrences(of: #"{"tasks":["#, with: #"{"tasks":["# + conditionTask)
    let model = questionsModel(fake)
    await model.refresh()
    guard let card = model.questions.first(where: { $0.key == "cond1" })?.cards.first else { throw CheckError.failed("dasks questions: the condition row") }
    try expect(card.status == "blocked-on-user" && card.decision != nil, "a non-PR decision card")
    model.drafts[card.id] = "다음 주 배포 뒤에"
    guard case .turnCard(let turn) = model.route(card) else {
        throw CheckError.failed("dasks questions: the row answers through the turn card (\(model.route(card)))")
    }
    try expect(turn.id == card.id && turn.answerKey == card.decisionKey && turn.card.status != "review", "the same request's turn, with a 답 field")
    if case .turnCard = model.route(model.questions[1].cards[0]) {} else { try expect(false, "a PR decision turn takes the turn card") }
    let loose = model.questions[0].cards[0]
    if case .choices = model.route(loose) {} else { try expect(false, "a decision with no turn keeps its choices") }
    model.drafts[loose.id] = "  조건  "
    try expect(model.route(loose) == .draftHeld, "a decision with no turn and a 답 shows no choices")
    model.drafts[loose.id] = " "
    if case .choices = model.route(loose) {} else { try expect(false, "a blank 답 is no 답") }
    try expect(fake.decisions.isEmpty, "nothing sent before 허용")
    await model.decide(turn, .approve)
    let sent = fake.decisions
    try expect(sent.count == 1 && sent[0]["card"] as? String == conditionCard && sent[0]["choice"] as? String == "approve"
               && sent[0]["comment"] as? String == "다음 주 배포 뒤에", "one POST with the 답 as its comment (\(sent))")
    try expect(model.drafts[card.id] == nil && !model.questions.contains { $0.key == "cond1" }, "the 답 went with it, the row is gone")
}

@MainActor private func dasksChainDraftCheck() async throws {
    let fake = QuestionsBoard()
    let model = questionsModel(fake)
    await model.refresh()
    model.confirmChain(model.questions[0])
    guard let chain = model.pendingChain else { throw CheckError.failed("dasks questions: 모두 허용 opens a confirmation") }
    model.drafts["ember.t-b"] = "머지 전에 문구 확인"
    await model.approveChain(chain)
    try expect(fake.decisions.isEmpty, "a 답 on a captured card → 0 POSTs (\(fake.decisions.count))")
    try expect(model.chainResult?.key == "bundle1" && model.chainResult?.text == "초안 있음 · 카드에서 보내기" && model.chainResult?.ok == false,
               "the bundle's line (\(model.chainResult?.text ?? "nil"))")
    try expect(model.drafts["ember.t-b"] == "머지 전에 문구 확인" && model.chainCards.isEmpty, "the 답 stays, the cards are free")
    model.drafts["ember.t-b"] = nil
    await model.approveChain(chain)
    try expect(fake.decisions.map { $0["card"] as? String ?? "" } == ["ember.t-a", "ember.t-b", "ember.t-c"], "with the 답 cleared, one POST per card")
    try expect(model.chainResult?.text == "3개 허용", "result line (\(model.chainResult?.text ?? "nil"))")
}

@MainActor private func dasksVoiceSkipsPRTurnCheck() async throws {
    let fake = QuestionsBoard()
    fake.questions = questionsJSON(bundle: [("ember.t-a", 2580, true), ("ember.t-single", 2504, true)])
    let model = questionsModel(fake)
    await model.refresh()
    guard let turn = model.turns.first(where: { $0.id == "ember.t-single" }) else { throw CheckError.failed("dasks questions: the PR turn") }
    try expect(turn.card.status == "review" && turn.decision != nil && model.drafts[turn.id] == nil, "a review-status decision turn, no draft")
    model.focus(turn)
    let line = String(repeating: "가", count: 600)
    try expect(model.fillFromVoice(line, agentMode: true) == .skipped, "a 600-char line is not written")
    try expect(model.drafts[turn.id] == nil && !model.commentTooLong(turn.id) && !model.hasDraft(turn.id), "no draft entry, not too long, no draft")
    try expect(model.notice == nil, "no notice on a card without a 답 field")
    model.confirmChain(model.questions[0])
    guard let chain = model.pendingChain, chain.requests.contains(where: { $0.card == turn.id }) else {
        throw CheckError.failed("dasks questions: 모두 허용 over the PR turn")
    }
    await model.approveChain(chain)
    try expect(fake.decisions.map { $0["card"] as? String ?? "" } == ["ember.t-a", "ember.t-single"], "모두 허용 signs it (\(fake.decisions.count))")
    try expect(model.chainResult?.text == "2개 허용", "result line (\(model.chainResult?.text ?? "nil"))")
}

@MainActor private func voiceModel(row: String) async throws -> (DasksTurnsModel, a: DasksTurn, b: DasksQuestionCard, fake: QuestionsBoard) {
    let fake = QuestionsBoard()
    fake.questions = questionsJSON().replacingOccurrences(of: #"{"key":"broken"}"#, with: row)
    fake.tasks = tasksJSON.replacingOccurrences(of: #"{"tasks":["#, with: #"{"tasks":["# + conditionTask)
    let model = questionsModel(fake)
    await model.refresh()
    guard let a = model.turns.first(where: { $0.id == "dash.t-blocked" }),
          let b = model.questions.flatMap(\.cards).first(where: { $0.id == conditionCard }),
          case .turnCard(let turnB) = model.route(b) else { throw CheckError.failed("dasks questions: cards A and B") }
    try expect(model.showsAnswerField(a) && model.showsAnswerField(turnB) && turnB.card.status != "review", "A and B show a 답 field, B is no PR turn")
    model.listOpen = true
    return (model, a, b, fake)
}

@MainActor private func dasksVoiceTargetCheck() async throws {
    let (model, a, b, _) = try await voiceModel(row: conditionQuestion)
    model.focus(a)
    let before = model.notice.map { "\($0.id)|\($0.text)|\($0.ok)" }
    try expect(model.voiceTarget(agentMode: true) == nil, "(d) no row card open: no target, not the focused card")
    try expect(model.fillFromVoice("아무 데도 안 갈 말", agentMode: true) == .skipped, "(d) nothing written")
    try expect(model.drafts.isEmpty && model.notice.map { "\($0.id)|\($0.text)|\($0.ok)" } == before, "(d) no draft on any card, notice unchanged")
    model.drafts[a.id] = "조건 A"
    guard let turnB = model.route(b).turn else { throw CheckError.failed("dasks questions: B's turn") }
    model.answeringQuestion = b.id
    model.focus(turnB)
    model.focus(a)
    try expect(model.voiceTarget(agentMode: true) == nil, "B opened, its 답 field not yet reported in view: no target")
    model.answerFieldOnScreen = b.id
    try expect(model.focused?.id == a.id && model.voiceTarget(agentMode: true)?.id == b.id, "(c) the target is B, the card open on screen")
    try expect(model.fillFromVoice("B에 들어갈 말", agentMode: true) == .filled, "(c) B's blank 답 fills")
    try expect(model.drafts[b.id] == "B에 들어갈 말" && model.drafts[a.id] == "조건 A", "(c) B has the line, A is still 조건 A (\(model.drafts))")
    model.drafts[b.id] = nil
    model.answerFieldOnScreen = nil
    try expect(model.voiceTarget(agentMode: true) == nil, "B's 답 field scrolled out of view: no target")
    try expect(model.fillFromVoice("안 보이는 카드에 갈 말", agentMode: true) == .skipped && model.drafts[b.id] == nil, "scrolled away: nothing written")
    model.answerFieldOnScreen = b.id
    try expect(model.fillFromVoice("B에 들어갈 말", agentMode: true) == .filled && model.drafts[b.id] == "B에 들어갈 말", "scrolled back: B fills")
    model.answeringQuestion = nil
    let drafts = model.drafts
    try expect(model.voiceTarget(agentMode: true) == nil, "(e) 답하기 closed: no target")
    try expect(model.fillFromVoice("또 다른 말", agentMode: true) == .skipped && model.drafts == drafts, "(e) no draft changes")
    model.listOpen = false
    model.drafts[a.id] = nil
    try expect(model.voiceTarget(agentMode: true)?.id == a.id, "the list closed: the focused card is the target")
    try expect(model.voiceTarget(agentMode: false) == nil, "(f) agent mode off: no target")
    try expect(model.fillFromVoice("모드 꺼짐", agentMode: false) == .skipped && model.drafts[a.id] == nil, "(f) no draft is written")
}

@MainActor private func dasksVoiceOnScreenCheck() async throws {
    let (model, _, b, fake) = try await voiceModel(row: conditionQuestion)
    guard let turnB = model.route(b).turn else { throw CheckError.failed("dasks questions: B's turn") }
    model.answeringQuestion = b.id
    model.answerFieldOnScreen = b.id
    model.focus(turnB)
    try expect(model.fillFromVoice("B에 들어갈 말", agentMode: true) == .filled && model.drafts[b.id] == "B에 들어갈 말", "the card 답하기 opened fills")
    model.drafts[b.id] = "조건 B"
    fake.decisionCodes = [500]
    await model.decide(turnB, .approve)
    try expect(model.notice?.id == b.id && model.notice?.ok == false, "기록 failed on B (\(String(describing: model.notice)))")
    try expect(model.fillFromVoice("B를 덮을 말", agentMode: true) == .kept && model.drafts[b.id] == "조건 B", "B's 답 kept after the failure")
    try expect(model.notice?.id == b.id && model.notice?.text == DasksTurnsModel.voiceKeptNotice, "and the notice shows")
}

@MainActor private func dasksVoiceTargetCollapsedRowCheck() async throws {
    let (model, a, b, fake) = try await voiceModel(row: conditionPairQuestion)
    guard let turnB = model.route(b).turn else { throw CheckError.failed("dasks questions: B's turn") }
    model.drafts[a.id] = "조건 A"
    model.openQuestions.insert("cond2")
    model.answeringQuestion = b.id
    model.answerFieldOnScreen = b.id
    model.focus(turnB)
    model.focus(a)
    try expect(model.voiceTarget(agentMode: true)?.id == b.id, "the row open with B's 답하기: B is the target")
    model.openQuestions.remove("cond2")
    try expect(model.answeringQuestion == b.id && model.voiceTarget(agentMode: true) == nil, "(e) the row collapsed: no target")
    try expect(model.fillFromVoice("접힌 카드에 갈 말", agentMode: true) == .skipped && model.drafts == [a.id: "조건 A"], "(e) no draft changes")
    model.openQuestions.insert("cond2")
    try expect(model.fillFromVoice("B에 들어갈 말", agentMode: true) == .filled && model.drafts[b.id] == "B에 들어갈 말", "reopened: B fills")
    model.drafts[b.id] = nil
    fake.questions = questionsJSON()
    await model.refresh()
    try expect(!model.questions.contains { $0.key == "cond2" } && model.turns.contains { $0.id == b.id }, "the row left the list, B's turn stays")
    try expect(model.voiceTarget(agentMode: true) == nil && model.fillFromVoice("말", agentMode: true) == .skipped && model.drafts[b.id] == nil,
               "a row gone from the list: no target")
}

@MainActor private func dasksQuestionsDownCheck() async throws {
    let fake = QuestionsBoard()
    let model = questionsModel(fake)
    await model.refresh()
    try expect(model.questions.count == 4 && model.questionsError == nil, "first read")
    fake.questionsDown = true
    await model.refresh()
    try expect(model.turns.map(\.id).sorted() == ["dash.t-blocked", "ember.t-single"] && model.loadError == nil, "turns list kept (\(model.turns.map(\.id)))")
    try expect(model.questionsError == "질문 불러오기 실패" && model.questions.count == 4, "quiet line, the rows on screen stay")
}

private func dasksQuestionsGuestCheck() async throws {
    let fake = QuestionsBoard()
    let client = DasksBoardClient(board: questionsBoardURL, passphrases: .memory("right"), transport: { r in fake.handle(r) })
    DarvisProfile.setGuestForTesting(true)
    defer { DarvisProfile.setGuestForTesting(nil) }
    do { _ = try await client.questions(); try expect(false, "a guest build must not read questions") } catch is DasksBoardError {}
    do { _ = try await client.card(id: "ember.t-a"); try expect(false, "a guest build must not read a card") } catch is DasksBoardError {}
    try expect(fake.all.isEmpty, "a guest build sends nothing")
}
