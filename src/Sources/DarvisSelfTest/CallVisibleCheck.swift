import Foundation
import DarvisCore
import DarvisHost

@MainActor
func callVisibleCheck() async throws {
    try require(CallVisible.countdown == 2, "the routing card counts 2 seconds")
    try require(CallDeskUndo.undoDelay == .seconds(2), "the card uses the existing 2 second cancel window")
    try require(CallVisible.laneLabel(.coding) == "코딩", "coding lane label")
    try require(CallVisible.laneLabel(.research) == "조사" && CallVisible.laneLabel(nil) == "조사", "research and an unnamed lane say 조사")

    let now = Date()
    let research = CallVisible.makeSend(kind: .newJob("가격 조사해 줘"), jobs: [], nextID: "3", say: "가격을 알아볼게요")
    try require(
        CallVisible.route(research, riskyHeld: false) == .countdown
            && research.recipient.contains("조사")
            && research.recipient.contains("기다리는 중")
            && !research.risky,
        "a research request counts down"
    )
    let sending = CallVisible.makeSend(kind: .newJob("보고서 보내기"), jobs: [], nextID: "4", say: "보낼게요")
    try require(sending.risky && CallVisible.route(sending, riskyHeld: false) == .immediate, "보내기 does not count down")
    let spokenSend = CallVisible.makeSend(kind: .newJob("보고서 보내줘"), jobs: [], nextID: "5", say: "보낼게요")
    try require(!spokenSend.risky, "보내줘 is not the classifying word 보내기")
    for word in ["지워", "결제", "머지"] {
        let steer = CallVisible.makeSend(kind: .steer(jobID: "2", text: word), jobs: [], nextID: "9", say: "그쪽으로 보낼게요")
        try require(steer.risky && CallVisible.route(steer, riskyHeld: true) == .held, "\(word) waits for a tap")
    }

    let session = CallVisibleSession()
    session.present(.countdown(research), jobs: [], decidedAt: now, now: now)
    try require(session.fire(now: now.addingTimeInterval(1.9)) == nil && session.phase == .waiting, "1.9 seconds does not send")
    let fired = session.fire(now: now.addingTimeInterval(2))
    try require(fired?.say == research.say && session.phase == .sent, "2 seconds sends once")
    if case .closed(let line) = session.face { try require(line == "보냄", "a finished countdown says 보냄") }
    else { try require(false, "a finished countdown closes") }
    try require(session.fire(now: now.addingTimeInterval(2)) == nil, "a second fire sends nothing")
    try require(!session.blocksUtterance, "the closed flash does not hold the next line")

    session.present(.countdown(research), jobs: [], decidedAt: now, now: now)
    let sentNow = session.hear("지금 보내기", typed: false, now: now)
    if case .commit = sentNow { try require(session.phase == .sentNow && session.face == .sent, "지금 보내기 sends at once") }
    else { try require(false, "지금 보내기 commits") }
    try require(session.fire(now: now.addingTimeInterval(3)) == nil, "send now leaves nothing to fire")

    session.present(.countdown(research), jobs: [], decidedAt: now, now: now)
    try require(session.hear("3번", typed: false, now: now) == .pass && session.phase == .waiting, "3번 on a routing card is not cancel")
    for word in ["취소", "아니야"] {
        session.present(.countdown(research), jobs: [], decidedAt: now, now: now)
        try require(session.hear(word, typed: false, now: now) == .taken, "\(word) cancels the card")
        if case .closed(let line) = session.face { try require(line == "취소됨" && session.phase == .cancelled, "\(word) shows 취소됨") }
        else { try require(false, "\(word) closes the card") }
        try require(session.fire(now: now.addingTimeInterval(2)) == nil, "\(word) sends nothing")
    }

    let held = CallVisible.makeSend(kind: .steer(jobID: "2", text: "보고서 보내기"), jobs: [], nextID: "2", say: "보낼게요")
    session.present(.held(held), jobs: [], decidedAt: now, now: now)
    try require(session.sendNow(now: now) == nil && session.phase == .held, "지금 보내기 does nothing on a held card")
    if case .routing(let card) = session.face {
        try require(!card.showsTimer && card.countdown == SpokenApprovalGate.tapLine, "a held card has no countdown")
    } else { try require(false, "a held send shows a card") }
    try require(session.blocksUtterance && session.pending == held && session.countdownStarted == nil, "a held send owns the next words")
    try require(session.fire(now: now.addingTimeInterval(5)) == nil, "a held send never fires by itself")
    try require(session.confirmHeld(now: now) == held && session.face == .sent && session.phase == .sentNow
                && session.pending == nil && session.flashUntil != nil, "보내기 on the held card sends it once")
    try require(session.confirmHeld(now: now) == nil, "a second 보내기 sends nothing")
    session.tick(now: now.addingTimeInterval(CallVisible.sentHold + 0.1))
    try require(session.face == .none && session.phase == .idle && session.flashUntil == nil && !session.blocksUtterance,
                "the sent flash ends and nothing is held")
    session.present(.countdown(research), jobs: [], decidedAt: now, now: now)
    try require(session.confirmHeld(now: now) == nil && session.phase == .waiting, "보내기 is only for a held card")
    session.present(.held(held), jobs: [], decidedAt: now, now: now)
    session.cancel(now: now)
    try require(session.confirmHeld(now: now) == nil && session.pending == nil && !session.blocksUtterance,
                "a cancelled held card cannot be confirmed afterwards")

    let jobs = pickerJobs(now: now)
    func showPicker(_ text: String) {
        session.present(.picker(kind: .steer(jobID: "", text: text), say: "어느 작업이요?"), jobs: jobs, decidedAt: now, now: now)
    }
    showPicker("그거 이어서")
    if case .picker(let card) = session.face {
        try require(card.rows.count == 5 && card.rows[0].jobID == "9" && card.rows[0].line.contains("방금"), "the newest job is row 1")
        try require(card.rows[1].line.contains("8번") && card.rows[1].line.contains("조사") && card.rows[1].line.contains("3분 전"), "row 2 names the job, the lane, and the age")
        try require(card.rows[2].jobID == "2", "display row 3 is not chosen by the job id")
    } else { try require(false, "five jobs open a picker") }
    try require(session.fire(now: now.addingTimeInterval(2)) == nil, "a picker does not send at 2 seconds")
    if case .arm(let send) = session.hear("첫 번째", typed: false, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == "9" && send.say == "9번에 보낼게요", "첫 번째 arms the first row") }
        else { try require(false, "첫 번째 steers") }
    } else { try require(false, "첫 번째 arms a card") }

    showPicker("그거 이어서")
    if case .arm(let send) = session.hear("2번", typed: false, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == "8", "2번 is the second row, not job 2") }
        else { try require(false, "2번 steers") }
    } else { try require(false, "2번 arms a card") }

    showPicker("그거 이어서")
    if case .arm(let send) = session.hear("3번", typed: false, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == "2", "3번 on a picker is row 3") }
        else { try require(false, "3번 steers") }
    } else { try require(false, "3번 arms a card") }

    showPicker("그거 이어서")
    if case .arm(let send) = session.hear("3", typed: true, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == "2", "typed 3 is row 3") }
        else { try require(false, "typed 3 steers") }
    } else { try require(false, "typed 3 arms a card") }

    showPicker("그거 이어서")
    if case .arm(let send) = session.hear("5", typed: true, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == "5", "typed 5 is row 5") }
        else { try require(false, "typed 5 steers") }
    } else { try require(false, "typed 5 arms a card") }

    showPicker("그거 이어서")
    if case .arm(let send) = session.hear("4번", typed: false, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == "4", "spoken 4번 is row 4") }
        else { try require(false, "spoken 4번 steers") }
    } else { try require(false, "spoken 4번 arms a card") }

    showPicker("그거 이어서")
    if case .arm(let send) = session.hear("다섯 번째", typed: false, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == "5", "spoken 다섯 번째 is row 5") }
        else { try require(false, "spoken 다섯 번째 steers") }
    } else { try require(false, "spoken 다섯 번째 arms a card") }

    showPicker("그거 이어서")
    session.tick(now: now.addingTimeInterval(8))
    if case .closed(let line) = session.face { try require(line == CallVisible.pickerClosed && session.phase == .sent, "8 seconds of silence closes the picker") }
    else { try require(false, "8 seconds closes the picker") }
    try require(session.fire(now: now.addingTimeInterval(8)) == nil, "a closed picker sends nothing")

    let done = CallJobSnapshot(id: "1", state: .done, text: "끝", usesScreen: false, summary: nil)
    session.present(.picker(kind: .steer(jobID: "", text: "그거"), say: "어느 작업이요?"), jobs: [done], decidedAt: now, now: now)
    if case .closed(let line) = session.face { try require(line == CallVisible.pickerClosed, "no active job closes the picker") }
    else { try require(false, "an empty picker closes") }

    showPicker("보고서 보내기")
    if case .blocked(let line) = session.hear("첫 번째", typed: false, now: now) {
        try require(line == SpokenApprovalGate.tapLine && session.phase == .held, "a risky pick waits for a tap")
        if case .routing(let card) = session.face {
            try require(card.phase == .held && !card.showsTimer && card.countdown == SpokenApprovalGate.tapLine, "a risky pick shows the held card")
        } else { try require(false, "a risky pick shows a card") }
    } else { try require(false, "a risky pick is blocked") }
    try require(session.hear("보내줘", typed: false, now: now) == .taken && session.phase == .held, "말만으로는 보내기를 확정하지 않아요")
    if case .commit(let send) = session.hear("1", typed: true, now: now) {
        try require(session.face == .sent, "typed 1 commits a held send")
        if case .steer(let id, _) = send.kind { try require(id == "9", "the tap keeps the picked job") }
        else { try require(false, "the tap steers") }
    } else { try require(false, "typed 1 commits") }

    showPicker("보고서 보내기")
    _ = session.hear("첫 번째", typed: false, now: now)
    try require(session.hear("응 해줘", typed: false, now: now) == .taken && session.phase == .held, "응 해줘 does not send a held card")

    showPicker("그거 이어서")
    guard case .picker(let oldPicker) = session.face else { throw CheckError.failed("five jobs open a picker") }
    let pay = CallVisible.makeSend(kind: .steer(jobID: "2", text: "결제하기"), jobs: [], nextID: "2", say: "결제할게요")
    session.present(.held(pay), jobs: [], decidedAt: now, now: now)
    try require(session.pick(1, token: oldPicker.token, now: now) == .pass && session.phase == .held && session.pending == pay,
                "an old picker's row tap sends nothing and the held pay card stays")
    showPicker("그거 이어서")
    guard case .picker(let livePicker) = session.face else { throw CheckError.failed("the picker shows again") }
    if case .arm(let send) = session.pick(2, token: livePicker.token, now: now) {
        if case .steer(let id, _) = send.kind { try require(id == livePicker.rows[1].jobID, "a live picker row picks its job") }
        else { try require(false, "a live picker row steers") }
    } else { try require(false, "a live picker row arms a card") }

    let firstHeld = CallVisible.makeSend(kind: .steer(jobID: "2", text: "결제하기 3만 원"), jobs: [], nextID: "2", say: "결제할게요")
    let secondHeld = CallVisible.makeSend(kind: .steer(jobID: "2", text: "결제하기 30만 원"), jobs: [], nextID: "2", say: "결제할게요")
    session.present(.held(firstHeld), jobs: [], decidedAt: now, now: now)
    guard case .routing(let firstFace) = session.face else { throw CheckError.failed("a held send shows a card") }
    session.present(.held(secondHeld), jobs: [], decidedAt: now, now: now)
    guard case .routing(let secondFace) = session.face else { throw CheckError.failed("the second held send shows a card") }
    try require(firstFace.token != secondFace.token, "two held cards get different tokens")
    try require(session.confirmHeld(token: firstFace.token, now: now) == nil && session.pending == secondHeld,
                "the first card's 보내기 sends nothing once the second replaced it")
    try require(session.confirmHeld(token: secondFace.token, now: now) == secondHeld, "the second card's own 보내기 sends it")

    let other = CallVisible.makeSend(kind: .newJob("날씨 찾아줘"), jobs: [], nextID: "6", say: "찾아볼게요")
    session.present(.countdown(research), jobs: [], decidedAt: now, now: now)
    guard case .routing(let countdownA) = session.face else { throw CheckError.failed("a countdown shows") }
    session.present(.countdown(other), jobs: [], decidedAt: now, now: now)
    guard case .routing(let countdownB) = session.face else { throw CheckError.failed("the second countdown shows") }
    try require(session.sendNow(token: countdownA.token, now: now) == nil && session.pending == other,
                "an old countdown's 지금 보내기 sends nothing")
    session.tick(now: now.addingTimeInterval(1))
    try require(session.token == countdownB.token, "a timer tick keeps the countdown's token")
    try require(session.sendNow(token: countdownB.token, now: now.addingTimeInterval(1)) == other, "the live countdown's 지금 보내기 sends it")

    for (text, phrase) in [("삭제 목록 보내기", "삭제해줘"), ("결제 영수증 보내기", "결제해줘")] {
        let mixed = CallVisible.makeSend(kind: .steer(jobID: "2", text: text), jobs: [], nextID: "2", say: "보낼게요")
        session.present(.held(mixed), jobs: [], decidedAt: now, now: now)
        try require(session.hear(phrase, typed: false, now: now) == .taken && session.phase == .held && session.pending == mixed,
                    "voice \(phrase) does not send a held \(text)")
        if case .commit(let sent) = session.hear("1", typed: true, now: now) { try require(sent == mixed, "typed 1 commits a held \(text)") }
        else { try require(false, "typed 1 commits a held \(text)") }
        session.present(.held(mixed), jobs: [], decidedAt: now, now: now)
        if case .commit(let sent) = session.hear("보내줘", typed: true, now: now) { try require(sent == mixed, "typed 보내줘 commits a held \(text)") }
        else { try require(false, "typed 보내줘 commits a held \(text)") }
    }

    let running = CallJobSnapshot(id: "2", state: .running, text: "경쟁사 가격", usesScreen: false, summary: "경쟁사 가격 조사", lane: .research, startedAt: now)
    let steer = CallVisible.makeSend(kind: .steer(jobID: "2", text: "이어서"), jobs: [running], nextID: "9", say: "이어서 볼게요")
    try require(steer.recipient.contains("일하는 중") && !steer.recipient.contains("진행 중"), "a running steer uses 일하는 중")
    session.present(.status(jobID: "2", say: "가격을 모으고 있어요"), jobs: [running], decidedAt: now, now: now)
    if case .status(let card) = session.face {
        try require(card.body == "가격을 모으고 있어요", "a short status is kept")
        try require(card.head.contains("2번") && card.head.contains("경쟁사 가격 조사") && card.head.contains("일하는 중"), "the status head names the job")
    } else { try require(false, "a known job shows a status card") }
    try require(CallVisible.clipStatus("하나예요. 둘이에요. 셋이에요.") == "하나예요. 둘이에요.", "a status keeps two sentences")
    try require(CallVisible.clipStatus(String(repeating: "가", count: 80)).count == 60, "a long status stops at 60 characters")

    let late = now.addingTimeInterval(-0.4)
    session.present(.countdown(research), jobs: [], decidedAt: late, now: now)
    try require(session.cardLate && session.decisionToCardMs == 400, "0.4 seconds is late and the card still shows")
    if case .routing = session.face { } else { try require(false, "a late decision still shows the card") }
    session.present(.countdown(research), jobs: [], decidedAt: now.addingTimeInterval(-0.1), now: now)
    try require(!session.cardLate && session.decisionToCardMs == 100, "0.1 seconds is inside the card budget")
    session.reset()
    try require(!session.blocksUtterance && session.phase == .idle && session.face == .none, "reset clears the card")

    try require(CallShortReply.lines.count == 30, "there are 30 short replies")
    let hangul = CallShortReply.lines.allSatisfy { line in
        line.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } && !line.localizedCaseInsensitiveContains("merge")
    }
    try require(hangul, "every short reply is Korean and none says merge")
    CallShortReply.forget()
    try require(CallShortReply.lookup("1") == "네, 보냈어요", "1 is the first short reply, warmed on an empty cache")
    try require(CallShortReply.lookup("없는 문장") == nil, "an unknown line is not invented")
    try require(CallShortReply.lookup("1", started: Date().addingTimeInterval(-1)) == nil, "a lookup past 0.3 seconds returns nothing")

    var latency = CallLatency()
    let start = Date()
    latency.noteTranscript(at: start.addingTimeInterval(0.2))
    try require(latency.textMs == nil && latency.line.isEmpty, "a transcript before speech end is not a measurement")
    latency.noteSpeechEnded(at: start)
    try require(latency.line.isEmpty, "speech end alone logs nothing")
    latency.noteTranscript(at: start.addingTimeInterval(0.8))
    latency.noteSound(at: start.addingTimeInterval(1.6))
    latency.noteSound(at: start.addingTimeInterval(9))
    try require(latency.textMs == 800 && latency.soundMs == 1600, "speech to text is 800 ms and speech to sound is 1600 ms")
    try require(!latency.line.contains("가격"), "the latency line has no spoken words")
    latency.noteSpeechEnded(at: start.addingTimeInterval(3))
    try require(latency.textMs == nil && latency.soundMs == nil, "the next utterance clears the previous timings")
    latency.noteCard(elapsed: 0.4)
    try require(latency.cardMs == 400 && latency.cardLate && latency.line.contains("late"), "0.4 seconds to a card is late")
    latency.noteCard(elapsed: 0.1)
    try require(latency.cardMs == 100 && !latency.cardLate, "0.1 seconds to a card is on time")
}

private func pickerJobs(now: Date) -> [CallJobSnapshot] {
    func job(_ id: String, summary: String?, lane: CallJobLane, ago: TimeInterval) -> CallJobSnapshot {
        CallJobSnapshot(id: id, state: .running, text: summary ?? id, usesScreen: false, summary: summary, lane: lane, startedAt: now.addingTimeInterval(-ago))
    }
    return [
        job("4", summary: "넷", lane: .research, ago: 300),
        job("2", summary: "둘", lane: .coding, ago: 240),
        job("8", summary: "경쟁사 가격 조사", lane: .research, ago: 180),
        job("5", summary: "다섯", lane: .research, ago: 360),
        job("9", summary: "최근", lane: .coding, ago: 10)
    ]
}
