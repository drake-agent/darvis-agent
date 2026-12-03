import Foundation
import DarvisCore
import DarvisHost

func frontDeskCheck() async throws {
    let numbered = [CallJobSnapshot(id: "13", state: .running, text: "code", usesScreen: false, summary: nil),
                    CallJobSnapshot(id: "23", state: .running, text: "research", usesScreen: false, summary: nil)]
    for (text, id, say) in [("13번에 추가해", "13", "13번 작업에 추가할게요"),
                            ("23 번 작업으로 별 추가해", "23", "23번 작업에 별 추가할게요"),
                            ("0013번에 별 추가해", "13", "13번 작업에 별 추가할게요")] {
        let reply = CallFrontDesk.rules(text, jobs: numbered)
        try require(reply.intent == .steer(jobID: id, text: text) && reply.say == say,
                    "expanded numeric correction has exact acknowledgement: \(text)")
    }
    for token in ["0번", "-13번", "+13번", "1.13번", "x13번", "13번째", "13번2", "\(Int.max)0번"] {
        let text = "\(token)에 별 추가해"
        let reply = CallFrontDesk.rules(text, jobs: [numbered[0]])
        try require(reply.say == "13번 작업에 \(token)에 별 추가할게요",
                    "acknowledgement preserves text outside valid job-number boundaries: \(token)")
    }
    let two = [
        CallJobSnapshot(id: "1", state: .running, text: "서울 날씨", usesScreen: false, summary: nil),
        CallJobSnapshot(id: "2", state: .running, text: "부산 뉴스", usesScreen: false, summary: nil),
    ]
    let vague = CallFrontDesk.rules("그거 해줘", jobs: two)
    let vagueSteer: Bool
    let vagueID: String?
    if case .steer(let jobID, _) = vague.intent {
        vagueSteer = true
        vagueID = jobID
    } else {
        vagueSteer = false
        vagueID = ""
    }
    let vagueAsks = vague.say.contains("어느 작업")
    let decided = CallFrontDesk.decide(vague, jobs: two)
    let decidedAsk: Bool
    if case .ask(let line) = decided {
        decidedAsk = line.contains("어느 작업")
    } else {
        decidedAsk = false
    }
    try require(vagueSteer && vagueID == nil && vagueAsks && decidedAsk, "an ambiguous steer asks which job")

    let stop = CallFrontDesk.rules("1번 멈춰", jobs: two)
    let stoppedOne: Bool
    if case .cancel(let jobID) = stop.intent {
        stoppedOne = jobID == "1"
    } else {
        stoppedOne = false
    }
    let stopLine = stop.say.contains("1번 멈출게요")
    try require(stoppedOne && stopLine, "1번 멈춰 cancels job 1")

    let none = CallFrontDesk.rules("그거 해줘", jobs: [])
    let freshJob: Bool
    if case .newJob(let body) = none.intent {
        freshJob = body.contains("그거")
    } else {
        freshJob = false
    }
    let freshSay = none.say.contains("바로")
    try require(freshJob && freshSay, "그거 with no job starts a new one")

    let complexText = "아바타 치아랑 피부 정리해서 맥에서 다시 렌더해줘"
    let complex = CallFrontDesk.rules(complexText, jobs: [])
    let complexJob: Bool
    if case .newJob(let body) = complex.intent {
        complexJob = body.contains("아바타") && body.contains("렌더")
    } else {
        complexJob = false
    }
    let complexExpected = "아바타 치아랑 피부 정리해서 맥에서 다시 렌더할게요"
    let complexWords = complex.say.split(whereSeparator: { $0.isWhitespace }).count
    let complexSay = complex.say == complexExpected && complexWords <= 15
        && complex.say != complexText && !complex.say.contains("해줘")
    try require(complexJob && complexSay, "a complex request is restated in one short sentence")

    let thanks = CallFrontDesk.rules("고마워", jobs: [])
    let thanksChat = thanks.intent == .chat && thanks.say == "네" && !thanks.say.contains("할게요")
    let clock = CallFrontDesk.rules("지금 몇 시야", jobs: [])
    let clockJob: Bool
    if case .newJob = clock.intent {
        clockJob = true
    } else {
        clockJob = false
    }
    let clockSay = clock.say == "바로 볼게요" && !clock.say.contains("몇")
    try require(thanksChat && clockJob && clockSay, "chat and a trivial ask skip the restatement")

    let attach = CallFrontDesk.rules("2번에 나시티 추가해", jobs: two)
    let attachSteer: Bool
    if case .steer(let attachID, let attachBody) = attach.intent {
        attachSteer = attachID == "2" && attachBody.contains("나시티")
    } else {
        attachSteer = false
    }
    let attachExpected = "2번 작업에 나시티 추가할게요"
    let attachWords = attach.say.split(whereSeparator: { $0.isWhitespace }).count
    let attachSay = attach.say == attachExpected && attachWords <= 15
        && attach.say.contains("2번") && attach.say.contains("나시티")
    let attachDecided = CallFrontDesk.decide(attach, jobs: two)
    let attachAction: Bool
    if case .steer(let decidedID, _, _) = attachDecided {
        attachAction = decidedID == "2"
    } else {
        attachAction = false
    }
    try require(attachSteer && attachSay && attachAction, "a steer names the job it attaches to")

    let one = [CallJobSnapshot(id: "2", state: .running, text: "부산 뉴스", usesScreen: false, summary: nil)]
    let fix = CallFrontDesk.rules("아니 그거 말고", jobs: one)
    let fixSteer: Bool
    if case .steer(let fixID, _) = fix.intent {
        fixSteer = fixID == "2"
    } else {
        fixSteer = false
    }
    let fixSay = fix.say.contains("2번") && !fix.say.contains("나시티")
    let fixDecided = CallFrontDesk.decide(fix, jobs: one)
    let fixAction: Bool
    if case .steer(let fixDecidedID, _, _) = fixDecided {
        fixAction = fixDecidedID == "2"
    } else {
        fixAction = false
    }
    let fixMany = CallFrontDesk.rules("아니 그거 말고", jobs: two)
    let fixManyDecided = CallFrontDesk.decide(fixMany, jobs: two)
    let fixManyAsk: Bool
    if case .ask(let askLine) = fixManyDecided {
        fixManyAsk = askLine.contains("어느 작업")
    } else {
        fixManyAsk = false
    }
    try require(fixSteer && fixSay && fixAction && fixManyAsk, "a correction is a steer, and two jobs ask which one")

    let session = CallFrontDeskSession()
    session.setDeadline(.milliseconds(30))
    let slow: OneShotWriter = { _, _ in
        try await Task.sleep(for: .seconds(30))
        return #"{"to":"other","why":"옆 사람에게 한 말","say":"그냥 대화","intent":"chat","job":"","text":""}"#
    }
    session.setWriter(slow)
    let late = await session.judgeLine("서울 날씨 알려줘", context: AddresseeContext())
    let lateWords = late.say.split(whereSeparator: { $0.isWhitespace }).count
    let lateSay = late.say == "서울 날씨 알려볼게요" && lateWords <= 15
    let lateJob: Bool
    if case .newJob(let body) = late.intent {
        lateJob = body.contains("날씨")
    } else {
        lateJob = false
    }
    let lateSent = late.addressee == .toDarvis
    try require(lateSay && lateJob && lateSent, "a missed deadline restates the job title and keeps the line for Darvis")

    let parsed = CallFrontDesk.parseModel(
        #"{"to":"darvis","why":"","say":"바로 볼게요","intent":"newJob","job":"","text":"서울 날씨"}"#)
    let parsedOK: Bool
    if let parsed, case .newJob(let body) = parsed.intent {
        parsedOK = parsed.say.contains("바로") && body.contains("날씨") && parsed.addressee == .toDarvis
    } else {
        parsedOK = false
    }
    try require(parsedOK, "a fused front-desk line parses say, intent and addressee")
}
