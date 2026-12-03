import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

func callWorkCheck() async throws {
    let plan = try ConversationTools.parse("set_plan", arguments: ["title": "장바구니 비교표 만들기", "steps": [
        ["step": "화면 읽기", "status": "completed"], ["step": "표 만들기", "status": "in_progress"], ["step": "짚어 주기", "status": "pending"]]],
                                           allowComputer: true)
    guard case .setPlan(let title, let steps) = plan else { throw CheckError.failed("set_plan did not parse") }
    try require(title == "장바구니 비교표 만들기" && steps.map(\.status) == [.completed, .inProgress, .pending], "set_plan parses title and step statuses")
    let secret = try ConversationTools.parse("set_plan", arguments: ["title": "로그인 password=hunter2abc 넣기", "steps": [["step": "token: sk-abcdefghijklmnop12 입력", "status": "pending"]]],
                                             allowComputer: true)
    guard case .setPlan(let cutTitle, let cutSteps) = secret else { throw CheckError.failed("set_plan with secrets did not parse") }
    try require(!cutTitle.contains("hunter2") && cutTitle.contains("(가림)") && !cutSteps[0].text.contains("sk-abc"), "set_plan title and steps are credential-cut")
    for bad: Any in [["title": "x"], ["title": "", "steps": [["step": "a", "status": "pending"]]], ["title": "x", "steps": [[String: Any]]()],
                     ["title": "x", "steps": [["step": "a", "status": "pending", "extra": 1]]], ["title": "x", "steps": [["step": "a"]], "more": true]] {
        do { _ = try ConversationTools.parse("set_plan", arguments: bad, allowComputer: true); throw CheckError.failed("bad set_plan accepted: \(bad)") }
        catch is CheckError { throw CheckError.failed("bad set_plan accepted: \(bad)") } catch {}
    }
    do { _ = try ConversationTools.parse("set_plan", arguments: ["title": "x", "steps": [["step": "a", "status": "pending"]]]); throw CheckError.failed("set_plan without computer") }
    catch is CheckError { throw CheckError.failed("set_plan offered without the computer tools") } catch {}
    try require(!ConversationTools().lunaDefinitions.contains { $0["name"] as? String == "set_plan" }
                && !ConversationTools.openAIChatDefinitions.contains { (($0["function"] as? [String: Any])?["name"] as? String) == "set_plan" },
                "set_plan is not offered without the computer tools, nor to DS4")
    try require(ConversationPrompting.instructions(computer: true).contains("set_plan으로 단계") && !ConversationPrompting.instructions(computer: false).contains("set_plan"),
                "ChatGPT and Claude are told to announce steps with set_plan before screen work")

    let typed = ConversationWork.step(for: .computer(.type("비밀 메모 내용")), tool: "type_text")
    try require(typed.verb == "입력" && typed.target == "8자 입력" && typed.acts && typed.usesScreen, "type_text logs only its length")
    try require(ConversationWork.resultLine(for: .computer(.type("비밀 메모 내용")), text: "입력했어요: 비밀 메모 내용", success: true) == "8자 입력했어요",
                "type_text's result line never repeats the text")
    let opened = ConversationWork.step(for: .computer(.openApp("Numbers")), tool: "open_any_app")
    try require(opened.verb == "앱 열기" && opened.target == "Numbers" && opened.acts, "open_any_app logs the app and acts")
    let looked = ConversationWork.step(for: .computer(.look), tool: "look_at_screen")
    try require(!looked.acts && looked.usesScreen, "look_at_screen uses the screen without acting")
    try require(!ConversationWork.resultLine(for: .weather("서울"), text: "api_key=abcdef123456 응답", success: true).contains("abcdef123456"),
                "result lines are credential-cut")
    try require(ConversationWork.step(for: .readPage(URL(string: "https://example.com/a?token=abcdefghijkl")!), tool: "read_page").target == "example.com",
                "read_page logs only the host")

    let marked = [AgentPlanItem(text: "열기", status: .completed), AgentPlanItem(text: "입력", status: .inProgress), AgentPlanItem(text: "확인", status: .inProgress)]
    try require(ConversationPlan.shown(marked, running: true).map(\.status) == [.completed, .inProgress, .pending], "only the first marked step shows as in progress")
    let unmarked = [AgentPlanItem(text: "열기", status: .completed), AgentPlanItem(text: "입력", status: .pending), AgentPlanItem(text: "확인", status: .pending)]
    try require(ConversationPlan.shown(unmarked, running: true).map(\.status) == [.completed, .inProgress, .pending]
                && ConversationPlan.shown(unmarked, running: false).map(\.status) == [.completed, .pending, .pending],
                "with none marked, the first step not done is in progress while the turn runs")
    let typing = ConversationStep(tool: "type_text", verb: "입력", target: "12자 입력", state: .running, acts: true)
    let appOpened = ConversationStep(tool: "open_any_app", verb: "앱 열기", target: "TextEdit", result: "열었어요", state: .done, acts: true)
    try require(ConversationPlan.nowLine(steps: [appOpened, typing], plan: nil, running: true) == "입력 · 12자 입력"
                && ConversationPlan.nowLine(steps: [appOpened], plan: ConversationPlan(title: "t", steps: unmarked), running: true) == "입력"
                && ConversationPlan.nowLine(steps: [appOpened, typing], plan: nil, running: false) == nil,
                "the line under the face is the running tool, else the step in progress (not the first tool's chip)")

    var record = TaskRecord(kind: .conversation, title: "대화", prompt: "x", target: "Darvis", status: .running)
    try require(CallLayout.layout(for: record) == .call, "no plan, no tools: the plain call")
    record.conversationPlan = ConversationPlan(title: "t", steps: [AgentPlanItem(text: "a", status: .inProgress)])
    try require(CallLayout.layout(for: record) == .work, "a plan opens the work panel")
    record.conversationSteps = [looked]
    try require(CallLayout.layout(for: record) == .column && CallLayout.showsFrame(for: record), "screen work folds the window to the edge, frame on")
    record.status = .awaitingApproval
    try require(CallLayout.layout(for: record) == .column && !CallLayout.showsFrame(for: record), "waiting for the user: column stays, frame off")
    record.status = .completed
    try require(CallLayout.layout(for: record) == .work, "the turn ended: back to the centred window with the log")

    func gated(_ command: String, standing: String?) -> CodexApprovalRequest {
        var request = CodexApprovalRequest(kind: .browser, command: command, cwd: CallApproval.screenTarget, reason: "r")
        request.standing = standing
        return request
    }
    let numbers = "com.apple.iWork.Numbers"
    let screen = gated("앱 버튼 누르기: Numbers · 새 문서", standing: CallApproval.binding(action: "press", bundleID: numbers, label: "새 문서"))
    let sameAgain = gated("앱 버튼 누르기: Numbers · 새 문서", standing: CallApproval.binding(action: "press", bundleID: numbers, label: "새 문서"))
    let otherButton = gated("앱 버튼 누르기: Numbers · 표 붙여넣기", standing: CallApproval.binding(action: "press", bundleID: numbers, label: "표 붙여넣기"))
    let send = gated("앱 버튼 누르기: Mail · 보내기", standing: CallApproval.binding(action: "press", bundleID: "com.apple.mail", label: "보내기"))
    let unknownClick = gated("화면 클릭: (412, 230)", standing: nil)
    let unlabelled = CallApproval.binding(action: "press", bundleID: numbers, label: " ")
    let unverified = CallApproval.binding(action: "press", bundleID: nil, label: "새 문서")
    let enter = gated("키 누르기: return (보내기·확정일 수 있어요)", standing: nil)
    var textEdit = CodexApprovalRequest(kind: .browser, command: "텍스트 편집기에 입력: 안녕", cwd: "텍스트 편집기", reason: "r")
    textEdit.standing = "press|com.apple.TextEdit|안녕"
    try require(CallApproval.offersStanding(screen) && CallApproval.standingKey(screen) == "press|\(numbers)|새 문서",
                "option 2 binds to the action, the verified app and the button")
    try require(!CallApproval.offersStanding(unknownClick) && unlabelled == nil && unverified == nil,
                "an unknown or unlabelled target, or one without a verified app, gets no option 2")
    try require(send.standing == nil && !CallApproval.offersStanding(send) && !CallApproval.offersStanding(enter) && !CallApproval.offersStanding(textEdit),
                "no option 2 for send/pay/delete-class actions or outside the screen gate")
    try require(CallApproval.standingKey(otherButton) != CallApproval.standingKey(screen), "계속 for one button never covers another")
    let encoded = try JSONEncoder().encode(screen)
    try require(try JSONDecoder().decode(CodexApprovalRequest.self, from: encoded).standing == screen.standing,
                "the binding survives the task store")

    typealias Gate = SpokenApprovalGate
    let pay = gated("앱 버튼 누르기: 쿠팡 · 결제하기", standing: nil)
    let delete = gated("앱 버튼 누르기: Finder · 삭제", standing: nil)
    let ordinary: [(String, SpokenApprovalAnswer.Heard)] = [
        ("응 해줘", .answer(.init(choice: 1))), ("네, 해 주세요.", .answer(.init(choice: 1))), ("이번만", .answer(.init(choice: 1))),
        ("이번만 허용", .answer(.init(choice: 1))), ("첫 번째", .answer(.init(choice: 1))), ("1번", .answer(.init(choice: 1))),
        ("진행해 줘", .answer(.init(choice: 1))), ("두 번째", .answer(.init(choice: 2))), ("계속 허용", .answer(.init(choice: 2))),
        ("이 작업 동안 계속", .answer(.init(choice: 2))), ("계속해", .none),
        ("아니", .answer(.init(choice: 3))), ("아니 메모장에", .answer(.init(choice: 3, followUp: "메모장에"))),
        ("아니요, 메모장에 써 줘", .answer(.init(choice: 3, followUp: "메모장에 써 줘"))), ("안 돼", .answer(.init(choice: 3))),
        ("하지 마", .answer(.init(choice: 3))), ("취소", .answer(.init(choice: 3))), ("그만", .answer(.init(choice: 3))),
        ("말고 메모장", .answer(.init(choice: 3, followUp: "메모장"))), ("세 번째", .answer(.init(choice: 3))),
        ("네", .bareYes), ("응", .bareYes), ("어", .bareYes), ("좋아", .bareYes), ("잠깐만", .interrupted), ("잠시만요", .interrupted),
        ("네 하지 마", .none), ("응 취소", .none), ("오늘 날씨 어때?", .none), ("응 근데 메모장도 열어 줘", .none)]
    for (words, expected) in ordinary {
        try require(SpokenApprovalAnswer.hear(words, actionClass: nil) == expected, "ordinary approval: '\(words)' → \(expected)")
    }
    let sending: [(String, SpokenApprovalAnswer.Heard)] = [
        ("응 보내줘", .needsTap), ("보내줘", .needsTap), ("보내", .needsTap),
        ("네, 보내 주세요", .needsTap), ("안보내", .none), ("안 보내줘", .none), ("보낼까", .none), ("보낼까요?", .none),
        ("보내지 마", .none), ("아니 보내지 마", .answer(.init(choice: 3, followUp: "보내지 마"))), ("응 해줘", .needsTap),
        ("네", .needsTap), ("이번만", .needsTap), ("결제해 줘", .none)]
    for (words, expected) in sending {
        try require(SpokenApprovalAnswer.hear(words, actionClass: .send) == expected, "send approval: '\(words)' → \(expected)")
    }
    let deleting: [(String, SpokenApprovalAnswer.Heard)] = [
        ("삭제해 줘", .answer(.init(choice: 1))), ("응 지워 줘", .answer(.init(choice: 1))), ("삭제할까요?", .none), ("삭제할까", .none),
        ("안 지워", .none), ("못 지워", .none), ("보내줘", .none)]
    for (words, cls) in [("보내?", SpokenApprovalGate.ActionClass.send), ("보내？", .send), ("응 보내줘?", .send), ("보낼래", .send),
                         ("삭제해?", .delete), ("지워 줄래", .delete), ("결제해?", .pay)] as [(String, SpokenApprovalGate.ActionClass)] {
        try require(SpokenApprovalAnswer.hear(words, actionClass: cls) == .none && SpokenApprovalAnswer.hear(words, actionClass: cls, typed: true) == .none,
                    "question '\(words)' never approves")
    }
    try require(SpokenApprovalAnswer.hear("응 해줘?", actionClass: nil) == .none && SpokenApprovalAnswer.hear("이번만 할까", actionClass: nil) == .none
                && SpokenApprovalAnswer.hear("두 번째?", actionClass: nil) == .none, "ordinary questions never approve either")
    try require(SpokenApprovalAnswer.hear("아니 보낼까?", actionClass: .send) == .answer(.init(choice: 3, followUp: "보낼까")),
                "a leading 아니 still declines")
    for (words, expected) in deleting {
        try require(SpokenApprovalAnswer.hear(words, actionClass: .delete) == expected, "delete approval: '\(words)' → \(expected)")
    }
    try require(SpokenApprovalAnswer.hear("결제해줘", actionClass: .pay) == .answer(.init(choice: 1))
                && SpokenApprovalAnswer.hear("결제할까", actionClass: .pay) == .none, "pay approval needs '결제해 줘'")
    try require(SpokenApprovalAnswer.hear("네", actionClass: nil, typed: true) == .answer(.init(choice: 1))
                && SpokenApprovalAnswer.hear("3", actionClass: .send, typed: true) == .answer(.init(choice: 3))
                && SpokenApprovalAnswer.hear("안보내", actionClass: .send, typed: true) == .none,
                "typed in the call window: bare words and the digits count (like pressing them); 안보내 still does not")
    try require(SpokenApprovalAnswer.hear("삭제해줘", actionClass: .send, typed: true) == .none
                && SpokenApprovalAnswer.hear("응 해줘", actionClass: .send, typed: true) == .needsActionWord
                && SpokenApprovalAnswer.hear("보내줘", actionClass: .send, typed: true) == .answer(.init(choice: 1))
                && SpokenApprovalAnswer.hear("1", actionClass: .send, typed: true) == .answer(.init(choice: 1)),
                "typed on a send card: another class's phrase and a plain yes do not approve; the send phrase and 1 do")
    try require(SpokenApprovalAnswer.hear("이번번", actionClass: nil) == .none && !SpokenApprovalAnswer.standingYes.contains("이번번"),
                "이번번 is not option 2")
    let hidden = String(repeating: "가", count: 60) + "삭제"
    let hiddenCard = gated("앱 버튼 누르기: Finder · \(CallApproval.gateText(hidden))", standing: nil)
    try require(CallApproval.gateText(hidden).hasSuffix(" · 삭제") && Gate.actionClass(hiddenCard) == .delete
                && SpokenApprovalAnswer.hear("응 해줘", actionClass: Gate.actionClass(hiddenCard)) == .needsActionWord,
                "a delete word past 60 characters still classes the card")
    try require(CallApproval.gateText("삭제") == "삭제" && CallApproval.gateText("지우개") == "지우개",
                "a short label is unchanged, and 지우개 is not a delete word")
    try require(MacPresence.needsApproval(UIElementInfo(role: "AXButton", title: "지우기"))
                && !MacPresence.needsApproval(UIElementInfo(role: "AXButton", title: "지우개"))
                && ComputerControl.isSendControl([ComputerElement(role: "AXButton", texts: ["지우기"])])
                && !ComputerControl.isSendControl([ComputerElement(role: "AXButton", texts: ["지우개"])]),
                "지우기 opens the gate; 지우개 does not")
    let erase = gated("앱 버튼 누르기: Finder · \(CallApproval.gateText("지우기"))", standing: nil)
    try require(Gate.actionClass(erase) == .delete, "지우기 is delete-class on the card")
    let when = Date(timeIntervalSince1970: 1_800_000_000)
    let sameLine = MacPresence.eventLine(CalendarEventInfo(title: "치과", start: when, end: when.addingTimeInterval(3_600)))
    let plain = MacPresence.calendarGate(line: sameLine, notes: nil)
    let withNote = MacPresence.calendarGate(line: sameLine, notes: "사랑니")
    let otherNote = MacPresence.calendarGate(line: sameLine, notes: "임플란트")
    try require(plain.command == "캘린더에 일정 추가: \(sameLine)" && plain.label == sameLine
                && withNote.command.contains("메모: 사랑니") && withNote.label != otherNote.label
                && withNote.label != plain.label,
                "calendar notes are on the card, and different notes are not the same standing target")

    func heard(_ approval: CodexApprovalRequest, voiced: Double = 0.6, id: UUID? = nil) -> Gate.Spoken {
        Gate.Spoken(approvalID: id ?? approval.id, voiced: voiced)
    }
    try require(Gate.evaluate("응 해줘", approval: screen, spoken: heard(screen)) == .decide(.init(choice: 1)), "gate: 응 해줘 for this approval is 1")
    try require(Gate.evaluate("네", approval: screen, spoken: heard(screen)) == .bareYes, "gate: a bare 네 by voice asks for '응 해줘'")
    try require(Gate.evaluate("응 해줘", approval: screen, spoken: heard(screen, id: UUID())) == .notForThisApproval
                && Gate.evaluate("응 해줘", approval: screen, spoken: Gate.Spoken(approvalID: nil, voiced: 0.8)) == .notForThisApproval,
                "gate: audio that began under another approval or none is not an answer")
    try require(Gate.evaluate("응 해줘", approval: screen, spoken: heard(screen, voiced: 0.4)) == .tooShort, "gate: an answer needs 0.45 s of voice")
    try require(Gate.evaluate("응 해줘", approval: send, spoken: heard(send)) == .needsTap
                && Gate.evaluate("응 보내줘", approval: send, spoken: heard(send)) == .needsTap
                && Gate.evaluate("안보내", approval: send, spoken: heard(send)) == .unclear
                && Gate.evaluate("삭제할까요?", approval: delete, spoken: heard(delete)) == .unclear
                && Gate.evaluate("결제해줘", approval: pay, spoken: heard(pay)) == .decide(.init(choice: 1)),
                "gate: voice cannot confirm a send; pay still accepts its phrase; 안보내 and questions never approve")
    let merge = gated("브랜치 머지", standing: nil)
    try require(Gate.actionClass(merge) == .merge
                && SpokenApprovalAnswer.hear("머지해줘", actionClass: .merge) == .needsTap
                && SpokenApprovalAnswer.hear("머지해줘", actionClass: .merge, typed: true) == .answer(.init(choice: 1))
                && SpokenApprovalAnswer.hear("1", actionClass: .merge, typed: true) == .answer(.init(choice: 1))
                && !Gate.acceptsOnSilence(),
                "voice merge needs a tap; typed 머지해줘 and 1 accept; silence never confirms")
    for phrase in SpokenApprovalAnswer.standingYes {
        for cls in [Gate.ActionClass.send, .merge] {
            try require(SpokenApprovalAnswer.hear(phrase, actionClass: cls) == .needsTap, "voice \(phrase) on a \(cls) card asks for a tap")
        }
    }
    let chromeMerge = gated("앱 버튼 누르기: Chrome · Merge pull request",
                            standing: CallApproval.binding(action: "press", bundleID: "com.google.Chrome", label: "Merge pull request"))
    try require(chromeMerge.standing == nil && !CallApproval.offersStanding(chromeMerge) && Gate.actionClass(chromeMerge) == .merge,
                "a Merge pull request button gets no standing binding and no option 2")
    try require(Gate.evaluate("두 번째", approval: chromeMerge, spoken: heard(chromeMerge)) == .needsTap
                && Gate.evaluate("계속 허용", approval: chromeMerge, spoken: heard(chromeMerge)) == .needsTap
                && DarvisViewModel.decision(for: 2, approval: chromeMerge) == nil,
                "두 번째 / 계속 허용 by voice on a Merge button asks for a tap, and choice 2 gives no decision")
    let handBuiltMerge = gated("앱 버튼 누르기: Chrome · 병합", standing: "press|com.google.Chrome|병합")
    try require(!CallApproval.offersStanding(handBuiltMerge)
                && CallApproval.binding(action: "press", bundleID: "com.google.Chrome", label: "머지") == nil,
                "a merge-word standing is never offered, and 머지 gets no binding")
    try require(ComputerControl.isSendControl([ComputerElement(role: "AXButton", texts: ["Merge pull request"])])
                && MacPresence.needsApproval(UIElementInfo(role: "AXButton", title: "머지")),
                "merge buttons open the click gate")
    try require(Gate.evaluate("두 번째", approval: screen, spoken: heard(screen)) == .decide(.init(choice: 2))
                && SpokenApprovalAnswer.hear("두 번째", actionClass: nil) == .answer(.init(choice: 2))
                && SpokenApprovalAnswer.hear("2", actionClass: .merge, typed: true) == .answer(.init(choice: 2))
                && SpokenApprovalAnswer.hear("1", actionClass: .merge, typed: true) == .answer(.init(choice: 1))
                && SpokenApprovalAnswer.hear("두 번째", actionClass: .pay) == .answer(.init(choice: 2)),
                "controls: ordinary screen cards take 두 번째 by voice; typed digits and pay are unchanged")
    let mergeDelete = gated("앱 버튼 누르기: Chrome · \(CallApproval.gateText("Merge and delete source branch"))", standing: nil)
    let mergeDeleteCommand = gated("gh pr merge 12 --squash --delete-branch", standing: nil)
    let paySend = gated("앱 버튼 누르기: Mail · 결제 영수증 보내기", standing: nil)
    for (card, name) in [(mergeDelete, "Merge and delete source branch"), (mergeDeleteCommand, "gh pr merge --delete-branch"),
                         (paySend, "결제 영수증 보내기")] {
        for phrase in ["삭제해줘", "지워줘", "결제해줘", "응 해줘", "두 번째"] {
            let outcome = Gate.evaluate(phrase, approval: card, spoken: heard(card))
            try require(outcome == .needsTap || outcome == .unclear, "voice \(phrase) on \(name) is not a decision (got \(outcome))")
        }
        try require(Gate.evaluate("1", approval: card, spoken: nil) == .decide(.init(choice: 1)), "typed 1 on \(name) decides 1")
    }
    try require(Gate.evaluate("머지해줘", approval: mergeDelete, spoken: nil) == .decide(.init(choice: 1))
                && Gate.evaluate("머지해줘", approval: mergeDeleteCommand, spoken: nil) == .decide(.init(choice: 1))
                && Gate.evaluate("보내줘", approval: paySend, spoken: nil) == .decide(.init(choice: 1)),
                "the typed phrase of the tap-only class still decides 1")
    let deleteOnly = gated("앱 버튼 누르기: Finder · 파일 삭제", standing: nil)
    try require(Gate.evaluate("삭제해줘", approval: deleteOnly, spoken: heard(deleteOnly)) == .decide(.init(choice: 1)),
                "voice 삭제해줘 on a delete-only card still decides 1")
    print("CALL_MERGE_VOICE_TAP_OK")
    try require(Gate.actionClass(send) == .send && Gate.actionClass(enter) == .send && Gate.actionClass(pay) == .pay
                && Gate.actionClass(delete) == .delete && Gate.actionClass(screen) == nil, "send / pay / delete classes come from the gate's own words")
    try require(Gate.actionWordLine == "보내기·결제·삭제: 말로 '보내줘' · 키 1" && Gate.bareYesLine == "말로 '응 해줘' · 키 1"
                && Gate.unclearLine == "다시 말해 주세요 · '응 해줘' 또는 '아니'", "status lines")
    try require(DarvisViewModel.decision(for: 3, approval: screen) == .decline && DarvisViewModel.decision(for: 1, approval: screen) == .accept
                && DarvisViewModel.decision(for: 2, approval: screen) == .acceptForSession, "spoken choices map onto the card's decisions")
    try require(DarvisViewModel.decision(for: 2, approval: send) == nil && DarvisViewModel.decision(for: 2, approval: unknownClick) == nil,
                "두 번째 when option 2 is not offered gives no decision (never this-time permission)")

    var timeline = ApprovalTimeline()
    timeline.note(nil, at: 99)
    timeline.note(screen.id, at: 100)
    try require(timeline.approval(at: 99.8) == nil && timeline.approval(at: 100.3) == screen.id, "timeline: the approval pending at a given audio time")
    timeline.note(nil, at: 105)
    try require(timeline.approval(at: 106) == nil, "timeline: a cleared approval is no longer pending")
    let listener = await MainActor.run { () -> HandsFreeListener in
        let listener = HandsFreeListener(transcriber: { NoTranscriber() }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
        listener.engineEnabled = false
        return listener
    }
    let ids = await MainActor.run { () -> (UUID?, UUID?) in
        let now = HandsFreeClock.now()
        listener.noteApproval(nil as UUID?, at: now - 5)
        listener.noteApproval(screen.id, at: now - 0.8)
        listener.audioStarted(at: now - 1.0, bargeIn: false)
        let early = listener.approvalTimeline.approval(at: now - 1.0)
        listener.audioStarted(at: now - 0.3, bargeIn: false)
        let late = listener.approvalTimeline.approval(at: now - 0.3)
        return (early, late)
    }
    try require(ids.0 == nil && ids.1 == screen.id, "host-time ordering: speech that began 0.2 s before the approval appeared is not its answer, even when handled 0.8 s late")

    var latched = TaskRecord(kind: .conversation, title: "대화", prompt: "x", target: "Darvis", status: .awaitingApproval)
    latched.pendingApproval = screen
    try require(CallLayout.approvalLatchHolds(task: latched.id, approval: screen.id, listed: latched), "the latch holds while the same approval is listed")
    latched.pendingApproval = otherButton
    try require(!CallLayout.approvalLatchHolds(task: latched.id, approval: screen.id, listed: latched), "a different approval releases the latch")
    latched.status = .running; latched.pendingApproval = nil
    try require(!CallLayout.approvalLatchHolds(task: latched.id, approval: screen.id, listed: latched)
                && !CallLayout.approvalLatchHolds(task: UUID(), approval: screen.id, listed: latched), "the task moving on, or another task, releases it")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-work-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let probe = WorkProbe()
    let conversation = LocalConversation(responder: { _, _, _, _ in
        guard let work = ConversationTools.work, let confirm = ConversationTools.confirmation else { return "no reporter" }
        await work.plan("비교표 만들기", [AgentPlanItem(text: "읽기", status: .inProgress), AgentPlanItem(text: "만들기", status: .pending)])
        let step = ConversationWork.step(for: .computer(.type("password=hunter2abc")), tool: "type_text")
        await work.started(step)
        await work.finished(step.id, ConversationWork.resultLine(for: .computer(.type("password=hunter2abc")), text: "입력했어요: password=hunter2abc", success: true), true, nil)
        let first = try await confirm(screen)
        let again = try await confirm(sameAgain)
        await probe.note("first \(first) again \(again)")
        let other = try await confirm(otherButton)
        await probe.note("other \(other)")
        let click = try await confirm(unknownClick)
        await probe.note("click \(click)")
        let sending = try await confirm(send)
        await probe.note("send \(sending)")
        return "다 했어요."
    })
    let store = try TaskStore(directory: root.appendingPathComponent("store"))
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root.appendingPathComponent("store"))
    let submitted = try await host.submit(.init(kind: .conversation, prompt: "비교표 만들어 줘", target: "Darvis"))
    let waiting = try await awaitRecord(host, submitted.id) { $0.status == .awaitingApproval && $0.pendingApproval?.id == screen.id }
    try require(waiting.conversationPlan?.title == "비교표 만들기" && waiting.conversationPlan?.steps.count == 2, "the host lists the turn's plan live")
    let logged = waiting.conversationSteps ?? []
    try require(logged.count == 1 && logged[0].target == "19자 입력" && logged[0].result == "19자 입력했어요" && logged[0].state == .done
                && !logged.contains { ($0.result ?? "").contains("hunter2") || $0.target.contains("hunter2") }, "the host lists steps live; typed secrets never appear")
    _ = try await host.decideApproval(submitted.id, submission: CodexApprovalSubmission(approval: waiting.pendingApproval!, decision: .acceptForSession))
    let otherWait = try await awaitRecord(host, submitted.id) { $0.status == .awaitingApproval && $0.pendingApproval?.id == otherButton.id }
    try require(await probe.notes == ["first accepted again accepted"], "이 작업 동안 계속: the same button in the same app is not asked again this turn")
    try require((otherWait.conversationSteps ?? []).contains { $0.tool == "approval" && $0.result == "허락 받음 (이 작업 동안 계속)" },
                "the decision is logged in the work panel")
    _ = try await host.decideApproval(submitted.id, submission: CodexApprovalSubmission(approval: otherWait.pendingApproval!, decision: .accept))
    let clickWait = try await awaitRecord(host, submitted.id) { $0.status == .awaitingApproval && $0.pendingApproval?.id == unknownClick.id }
    try require(await probe.notes.last == "other accepted", "another button in the same app is asked again")
    do {
        _ = try await host.decideApproval(submitted.id, submission: CodexApprovalSubmission(approval: clickWait.pendingApproval!, decision: .acceptForSession))
        throw CheckError.failed("계속 accepted for an unknown click")
    } catch is CheckError { throw CheckError.failed("계속 accepted for an unknown click") } catch {}
    _ = try await host.decideApproval(submitted.id, submission: CodexApprovalSubmission(approval: clickWait.pendingApproval!, decision: .accept))
    let sendWait = try await awaitRecord(host, submitted.id) { $0.status == .awaitingApproval && $0.pendingApproval?.id == send.id }
    try require(sendWait.pendingApproval != nil, "the host refuses 이 작업 동안 계속 for an unknown click and still asks")
    do {
        _ = try await host.decideApproval(submitted.id, submission: CodexApprovalSubmission(approval: sendWait.pendingApproval!, decision: .acceptForSession))
        throw CheckError.failed("계속 accepted for a send action")
    } catch is CheckError { throw CheckError.failed("계속 accepted for a send action") } catch {}
    try require(true, "the host refuses 이 작업 동안 계속 for a send/pay/delete-class action")
    _ = try await host.decideApproval(submitted.id, submission: CodexApprovalSubmission(approval: sendWait.pendingApproval!, decision: .decline))
    let done = try await awaitRecord(host, submitted.id) { $0.status.isTerminal }
    let finalNotes = await probe.notes
    try require(done.status == .completed && finalNotes.last == "send declined", "3 (아니요) declines; the turn goes on and ends")
    try require(done.conversationPlan != nil && (done.conversationSteps ?? []).count >= 4, "the log stays listed after the turn (result card in the log)")
    print("CALL_WORK_OK")
}

private actor WorkProbe {
    var notes: [String] = []
    func note(_ text: String) { notes.append(text) }
}

private func awaitRecord(_ host: HostClient, _ id: UUID, _ condition: (TaskRecord) -> Bool) async throws -> TaskRecord {
    for _ in 0..<600 {
        if let record = try await host.listTasks().first(where: { $0.id == id }), condition(record) { return record }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("timed out waiting for the conversation record")
}

@MainActor
private final class NoTranscriber: HandsFreeTranscribing {
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {}
    func cancel() {}
}
