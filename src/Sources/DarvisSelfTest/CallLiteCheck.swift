import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callLiteCheck() async throws {
    let suiteName = "darvis-call-lite-check-\(UUID().uuidString)"
    guard let suite = UserDefaults(suiteName: suiteName) else { throw CheckError.failed("isolated defaults suite") }
    defer { suite.removePersistentDomain(forName: suiteName) }

    try require(CallMode.styleKey == "darvis.call.style", "the style key is darvis.call.style")
    try require(CallMode.style(suite) == .full, "unset = full")
    suite.set("lite", forKey: CallMode.styleKey)
    try require(CallMode.style(suite) == .lite, "lite = lite")
    suite.set("pill", forKey: CallMode.styleKey)
    try require(CallMode.style(suite) == .full, "an unknown value = full")
    suite.set("full", forKey: CallMode.styleKey)
    try require(CallMode.style(suite) == .full, "full = full")
    try require(CallMode.Style.allCases.map(\.title) == ["기본", "라이트"], "Settings shows 기본 / 라이트")

    try require(CallLayout.opening(style: .full, desktop: false) == .call, "full opens the call card")
    try require(CallLayout.opening(style: .full, desktop: true) == .bubble, "full in desktop mode opens the bubble")
    try require(CallLayout.opening(style: .lite, desktop: false) == .pill && CallLayout.opening(style: .lite, desktop: true) == .pill,
                "lite opens the pill (desktop mode or not)")
    try require(CallLayout.opening(style: CallMode.style(suite), desktop: false) == .call, "the stored full style opens the card")

    try require(CallLayout.opening(request: .notch, style: CallMode.style(suite), desktop: false) == .pill
                && CallLayout.opening(request: .notch, style: .full, desktop: true) == .pill,
                "the header's 통화 opens the notch call even with darvis.call.style = full")
    try require(CallLayout.opening(request: .saved, style: .full, desktop: false) == .call
                && CallLayout.opening(request: .saved, style: .lite, desktop: false) == .pill,
                "⌃⌥C and the ⋯ item open the saved style")

    let moving = CallWindowState()
    let began = Date(timeIntervalSince1970: 1_791_440_000)
    moving.lite = true; moving.layout = .pill; moving.liteCard = .settings
    moving.startedAt = began; moving.since = began
    moving.mic = .muted
    try require(moving.move(to: .full, desktop: false, defaults: suite), "notch → 큰 창 moves the live call")
    try require(moving.startedAt == began && moving.since == began, "notch → 큰 창 keeps state.startedAt and state.since")
    try require(!moving.lite && moving.layout == .call && moving.liteCard == .none && moving.mic == .muted,
                "notch → 큰 창 shows the big window with the same mic")
    try require(CallMode.style(suite) == .full, "notch → 큰 창 saves full")
    try require(CallLayout.opening(request: .saved, style: CallMode.style(suite), desktop: false) == .call,
                "⌃⌥C after hang-up opens the big window")
    try require(!moving.move(to: .full, desktop: false, defaults: suite) && moving.startedAt == began,
                "큰 창 again changes nothing")
    try require(moving.move(to: .lite, desktop: false, defaults: suite), "큰 창 → 노치 moves the live call back")
    try require(moving.startedAt == began && moving.since == began && moving.lite && moving.layout == .pill && moving.mic == .muted,
                "큰 창 → 노치 keeps state.startedAt, state.since and the mic")
    try require(CallMode.style(suite) == .lite
                && CallLayout.opening(request: .saved, style: CallMode.style(suite), desktop: false) == .pill,
                "큰 창 → 노치 saves lite, so ⌃⌥C opens the notch")
    suite.set("full", forKey: CallMode.styleKey)

    let all: [CallLayout] = [.call, .work, .column, .bubble]
    for layout in all {
        for desktop in [false, true] {
            try require(CallLayout.resolved(layout, desktop: desktop, lite: false) == CallLayout.resolved(layout, desktop: desktop),
                        "full: \(layout) desktop=\(desktop) resolves as before")
            try require(CallLayout.resolved(layout, desktop: desktop, lite: true) == .pill, "lite: \(layout) desktop=\(desktop) stays the pill")
        }
    }

    try require(CallLayout.pill.size == CGSize(width: 400, height: 44), "the pill is 400 × 44 (five buttons fit beside the waveform)")
    try require(CallPillMetrics.cardHeight(.none) == 44 && CallPillMetrics.cardHeight(.settings) > 44
                && CallPillMetrics.cardHeight(.transcript) > CallPillMetrics.cardHeight(.settings),
                "the cards grow down from the strip (settings, then the taller transcript)")
    try require(CallPillMetrics.panelSize(.settings).width == CallPillMetrics.panelSize(.none).width, "the cards keep the pill's width")

    let notch = CGSize(width: 200, height: 32)
    let side = CallPillMetrics.islandSide
    let expectedSide: CGFloat = 140
    let expectedBody: CGFloat = 200 + 2 * expectedSide
    try require(side == expectedSide && CallPillMetrics.islandBody(notch: notch) == expectedBody,
                "each side of the camera fits the five 22 pt buttons; the body is the camera housing plus both sides")
    try require(CallPillMetrics.islandSize(.none, notch: notch).height == 32, "at rest the island is exactly the notch's height")
    try require(CallPillMetrics.islandSize(.settings, notch: notch).height == 32 + 1 + CallPillMetrics.settingsHeight
                && CallPillMetrics.islandSize(.transcript, notch: notch).height == 32 + 1 + CallPillMetrics.transcriptHeight,
                "an open card adds its height below the notch")
    let closed = CallPillMetrics.islandOutline(.none, notch: notch, p: 0)
    let rest = CallPillMetrics.islandOutline(.none, notch: notch, p: 1)
    let flare = CallPillMetrics.islandShoulder(height: 32, corner: CallPillMetrics.notchRadius)
    try require(closed.size == CGSize(width: 200 + 2 * flare, height: 32) && closed.radius == CallPillMetrics.notchRadius,
                "morph 0 is the hardware notch (its width plus the shoulders, its height, its corners)")
    try require(rest.size == CGSize(width: CallPillMetrics.islandBody(notch: notch) + 2 * flare, height: 32) && rest.radius == CallPillMetrics.notchRadius,
                "morph 1 at rest: wider, the same height, the notch's corners (it widened sideways only)")
    let grown = CallPillMetrics.islandOutline(.transcript, notch: notch, p: 1)
    try require(grown.size.height == CallPillMetrics.islandSize(.transcript, notch: notch).height && grown.radius == 22,
                "with a card it grows down with 22 pt bottom corners")

    let start = Date(timeIntervalSince1970: 1_791_440_000)
    func turn(_ prompt: String, _ result: String?, _ status: TaskStatus, at seconds: Double) -> TaskRecord {
        TaskRecord(kind: .conversation, title: "대화", prompt: prompt, target: "Darvis", status: status, result: result,
                   createdAt: start.addingTimeInterval(seconds), updatedAt: start.addingTimeInterval(seconds + 2))
    }
    let before = turn("어제 거", "어제 답", .completed, at: -60)
    let first = turn("오늘 일정", "세 시에 회의가 있어요.", .completed, at: 6)
    let second = turn("자료 열어줘", "열고 있어요 지금", .running, at: 71)
    let lines = CallLiteTranscript.lines(tasks: [second, before, first], since: start, startedAt: start,
                                         answerSeen: [first.id: start.addingTimeInterval(11)], hearing: false, now: start.addingTimeInterval(80))
    try require(lines.map(\.speaker) == [.me, .darvis, .me, .darvis], "나 / Darvis rows of this call's turns only, oldest first")
    try require(lines.map(\.text) == ["오늘 일정", "세 시에 회의가 있어요.", "자료 열어줘", "열고 있어요 지금"], "the turns' own words")
    try require(lines.map { CallLiteTranscript.stamp($0.at) } == ["0:06", "0:11", "1:11", "1:11"],
                "m:ss since the call started (an answer at its first words, else its turn's start)")
    try require(lines.map(\.streaming) == [false, false, false, true], "only the newest unfinished answer streams")
    let thinking = CallLiteTranscript.lines(tasks: [turn("음", nil, .running, at: 3)], since: start, startedAt: start, answerSeen: [:],
                                            hearing: true, now: start.addingTimeInterval(5))
    try require(thinking.map(\.text) == ["음", CallLiteTranscript.thinking, CallLiteTranscript.hearing]
                && thinking.last?.speaker == .me && thinking.last?.streaming == true,
                "a turn without words yet says 생각하는 중…; the user speaking now adds a 나 row still arriving")
    var asking = turn("보내줘", "보낼게요", .awaitingApproval, at: 3)
    asking.result = "보낼게요"
    try require(CallLiteTranscript.lines(tasks: [asking], since: start, startedAt: start, answerSeen: [:], hearing: false, now: start).last?.text
                == CallLiteTranscript.approval, "a turn waiting for a yes asks for it in the transcript")
    try require(CallLiteTranscript.lines(tasks: [], since: start, startedAt: start, answerSeen: [:], hearing: false, now: start).isEmpty,
                "no turns, no rows")
    try callLiteAnswerCheck(start: start)
    try callLiteLadderCheck(start: start)
    try callPillVoiceLevelCheck()
    print("DARVIS_CALL_LITE_OK")
}

private func callPillVoiceLevelCheck() throws {
    PlayedVoiceLevel.reset()
    defer { PlayedVoiceLevel.reset() }
    try require(PlayedVoiceLevel.read(now: 10) == 0, "nothing played reads 0")
    let loud = (0..<512).map { Float(sin(Double($0) / 4)) * 0.2 }
    let rms = loud.withUnsafeBufferPointer { PlayedVoiceLevel.write($0, now: 10) }
    try require(abs(rms - 0.2 / Float(2).squareRoot()) < 0.01, "the RMS of a 0.2 sine is about 0.14 (\(rms))")
    try require(PlayedVoiceLevel.read(now: 10.1) == rms, "a fresh buffer's level is read back")
    try require(PlayedVoiceLevel.read(now: 10 + PlayedVoiceLevel.stale + 0.01) == 0, "a stale reading is 0")
    let quiet = [Float](repeating: 0.001, count: 512)
    let hum = quiet.withUnsafeBufferPointer { PlayedVoiceLevel.write($0, now: 20) }
    let speaking = CallPillWave.speakingLevel(rms: rms), between = CallPillWave.speakingLevel(rms: hum)
    try require(speaking > 0.5 && speaking <= 1, "a voice lifts the bars (\(speaking))")
    try require(between == 0.3 && CallPillWave.speakingLevel(rms: 0) == 0.3, "between words the bar stays low, not flat at 0")
    try require(CallPillWave.speakingLevel(rms: 0.05) != CallPillWave.speakingLevel(rms: 0.12), "louder reads higher")
    print("PASS: the call pill's waveform follows the played voice")
}

@MainActor
func callLiteAnswerCheck(start: Date) throws {
    func turn(_ prompt: String, _ result: String?, _ status: TaskStatus, at seconds: Double, lasts: Double = 2) -> TaskRecord {
        TaskRecord(kind: .conversation, title: "대화", prompt: prompt, target: "Darvis", status: status, result: result,
                   createdAt: start.addingTimeInterval(seconds), updatedAt: start.addingTimeInterval(seconds + lasts))
    }
    func asking(_ prompt: String, at seconds: Double, digest: String = String(repeating: "ab", count: 32)) -> TaskRecord {
        var record = turn(prompt, nil, .awaitingApproval, at: seconds)
        var approval = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · \(prompt)", cwd: CallApproval.screenTarget, reason: "r")
        approval.proposalDigest = digest
        record.pendingApproval = approval
        record.progress = "Numbers에서 \(prompt) 버튼을 누를게요. 괜찮아요?"
        return record
    }
    func page(_ title: String, at seconds: Double, rows: Int, columns: Int = 3) -> LivePage {
        let header = (0..<columns).map { "열\($0)" }
        let body = (0..<rows).map { row in (0..<columns).map { "\(row)-\($0)" } }
        return LivePage(title: title, kind: .note, blocks: [LiveBlock(key: "t", content: .table(header: header, rows: body))],
                        created: start.addingTimeInterval(seconds), updated: start.addingTimeInterval(seconds))
    }

    try require(CallLiteAnswer.judgment("제일 싼 건 샌디스크예요. 삼성은 1만 5천 비싸요.") == "제일 싼 건 샌디스크예요.",
                "the judgment line is the result's first sentence")
    try require(CallLiteAnswer.judgment("  샌디스크는 10.9만 원이에요. 제일 싸요.") == "샌디스크는 10.9만 원이에요.",
                "a . between digits does not end the sentence; the result is trimmed")
    try require(CallLiteAnswer.judgment("세 개 찾았어요\n- 샌디스크\n- 삼성") == "세 개 찾았어요", "a newline ends the judgment line")
    try require(CallLiteAnswer.judgment("정말요?그럼 보낼게요") == "정말요?그럼 보낼게요", "no end mark followed by a space: the first line")
    try require(CallLiteAnswer.judgment("   ") == nil && CallLiteAnswer.judgment(nil) == nil, "no text, no judgment line")

    let made = turn("SSD 비교해줘", "샌디스크가 제일 싸요. 표로 정리했어요.", .completed, at: 10, lasts: 6)
    let near = page("SSD 비교표", at: 17, rows: 3)
    let far = page("나중 표", at: 21, rows: 3)
    try require(CallLiteAnswer.page(for: made, tasks: [made], pages: [near], since: start)?.id == near.id,
                "a page created 1 s after the turn's last update belongs to it")
    try require(CallLiteAnswer.page(for: made, tasks: [made], pages: [far], since: start) == nil,
                "a page created 5 s after the turn's last update does not")
    let older = page("SSD 초안", at: 12, rows: 2)
    try require(CallLiteAnswer.page(for: made, tasks: [made], pages: [older, near], since: start)?.id == near.id, "the newest page wins")
    let before = page("지난 통화 표", at: -5, rows: 2)
    try require(CallLiteAnswer.page(for: made, tasks: [made], pages: [before], since: start) == nil, "a page from before the call is not this call's")
    let overlap = turn("가격만 다시", "그대로예요.", .completed, at: 14, lasts: 4)
    try require(CallLiteAnswer.page(for: made, tasks: [made, overlap], pages: [near], since: start) == nil
                && CallLiteAnswer.page(for: overlap, tasks: [made, overlap], pages: [near], since: start)?.id == near.id,
                "a page matching two turns goes to the newer turn")

    try require(CallLiteAnswer.table(near)?.rows.count == 3, "a 3-row table is drawn")
    try require(CallLiteAnswer.table(page("큰 표", at: 0, rows: 12)) == nil, "12 rows: the chip, no table")
    try require(CallLiteAnswer.table(page("넓은 표", at: 0, rows: 2, columns: 5)) == nil, "5 columns: the chip")
    try require(CallLiteAnswer.table(page("다섯 줄", at: 0, rows: 5, columns: 4)) != nil, "5 rows × 4 columns is still small")
    let memo = LivePage(title: "메모", kind: .note, blocks: [LiveBlock(key: "m", content: .markdown("| a | b |\n|---|---|\n| 1 | 2 |"))],
                        created: start, updated: start)
    try require(CallLiteAnswer.table(memo)?.header == ["a", "b"] && CallLiteAnswer.table(memo)?.rows == [["1", "2"]],
                "a markdown memo holding a table gives that table")

    func markdown(_ bodies: String...) -> LivePage {
        LivePage(title: "SSD 비교", kind: .note,
                 blocks: bodies.enumerated().map { LiveBlock(key: "m\($0.offset)", content: .markdown($0.element)) },
                 created: start, updated: start)
    }
    func mdTable(rows: Int, columns: Int = 3) -> String {
        let header = "| " + (0..<columns).map { "열\($0)" }.joined(separator: " | ") + " |"
        let line = "|" + Array(repeating: "---", count: columns).joined(separator: "|") + "|"
        let body = (0..<rows).map { row in "| " + (0..<columns).map { "\(row)-\($0)" }.joined(separator: " | ") + " |" }
        return ([header, line] + body).joined(separator: "\n")
    }
    let ssd = CallLiteAnswer.table(markdown(
        "## SSD 비교\n\n| 제품 | 가격 | 속도 |\n|---|---:|---|\n| 샌디스크 | 9만 | 1050 |\n| 삼성 | 10만 5천 | 1050 |\n| WD | 9만 9천 | 1000 |"))
    try require(ssd?.header == ["제품", "가격", "속도"] && ssd?.rows.count == 3 && ssd?.rows.first == ["샌디스크", "9만", "1050"],
                "a markdown SSD table under a heading is drawn: its header and 3 rows")
    try require(CallLiteAnswer.table(markdown(mdTable(rows: 5, columns: 4)))?.rows.count == 5, "markdown 5 rows × 4 columns is drawn")
    try require(CallLiteAnswer.table(markdown(mdTable(rows: 6))) == nil, "markdown 6 rows: the chip")
    try require(CallLiteAnswer.table(markdown(mdTable(rows: 12))) == nil, "markdown 12 rows: the chip")
    try require(CallLiteAnswer.table(markdown(mdTable(rows: 2, columns: 5))) == nil, "markdown 5 columns: the chip")
    try require(CallLiteAnswer.table(markdown("| 식 | 뜻 |\n|---|---|\n| a \\| b | 또는 |"))?.rows == [["a | b", "또는"]],
                "an escaped pipe stays inside its cell")
    try require(CallLiteAnswer.table(markdown("a | b 는 둘 다 돼요\n다음 줄")) == nil, "a pipe line with no separator is prose")
    try require(CallLiteAnswer.table(markdown("예시예요\n```\n| a | b |\n|---|---|\n| 1 | 2 |\n```")) == nil,
                "a table only inside a code fence is not a table")
    try require(CallLiteAnswer.table(markdown("| 제품 | 가격 |\n|---|---|\n| 삼성 | 10만 |\n표 아래 설명이에요"))?.rows == [["삼성", "10만"]],
                "a line with no pipe ends the table")
    let headOnly = CallLiteAnswer.table(markdown("| 제품 | 가격 |\n|---|---|"))
    try require(headOnly?.header == ["제품", "가격"] && headOnly?.rows == [],
                "a header and separator with no rows is a 0-row table")
    try require(CallLiteAnswer.table(markdown("제품 | 가격\n--- | ---\n삼성 | 10만"))?.rows == [["삼성", "10만"]],
                "outer pipes are optional")
    try require(CallLiteAnswer.table(markdown("| a | b |\n| : | :: |\n| 1 | 2 |")) == nil, "a separator with no dash is not a separator")
    let bigFirst = LivePage(title: "둘", kind: .note, blocks: [
        LiveBlock(key: "m", content: .markdown(mdTable(rows: 12))),
        LiveBlock(key: "t", content: .table(header: ["a", "b"], rows: [["1", "2"], ["3", "4"], ["5", "6"]]))
    ], created: start, updated: start)
    try require(CallLiteAnswer.table(bigFirst) == nil, "the page's first table decides: a 12-row markdown table before a small block is the chip")
    try require(CallLiteAnswer.table(markdown("메모만", mdTable(rows: 3)))?.rows.count == 3, "a memo with no table is skipped")

    let done1 = turn("오늘 일정", "세 시에 회의가 있어요.", .completed, at: 3)
    let done2 = turn("SSD", "샌디스크가 제일 싸요.", .completed, at: 30)
    let failed = turn("메일 보내", "보내지 못했어요. 주소가 없어요.", .failed, at: 40)
    let cancelled = turn("취소", "그만", .cancelled, at: 50)
    try require(CallLiteAnswer.shownTurn(tasks: [done1, done2], since: start, sticky: nil)?.id == done2.id, "the newest answered turn")
    try require(CallLiteAnswer.shownTurn(tasks: [done1, done2, failed, cancelled], since: start, sticky: nil)?.id == failed.id,
                "a failed turn with a result is an answer; a cancelled one is not")
    let a = asking("새 문서", at: 60)
    let b = asking("표 붙여넣기", at: 70, digest: String(repeating: "cd", count: 32))
    try require(CallLiteAnswer.shownTurn(tasks: [done2, b, a], since: start, sticky: nil)?.id == a.id,
                "a waiting turn wins; of two, the older")
    var resumed = a
    resumed.status = .running
    resumed.pendingApproval = nil
    try require(CallLiteAnswer.shownTurn(tasks: [done2, resumed], since: start, sticky: a.id)?.id == a.id,
                "a turn that runs again after its approval keeps the card")
    try require(CallLiteAnswer.content(tasks: [done2, resumed], pages: [], since: start, sticky: a.id)?.approval == nil,
                "... without the approval line")
    try require(CallLiteAnswer.shownTurn(tasks: [done1], since: start.addingTimeInterval(10), sticky: nil) == nil, "only this call's turns")

    let shown = CallLiteAnswer.shownApproval(tasks: [b, a], since: start)
    try require(shown == ShownApproval(pendingOf: a), "two waiting: the card binds the older turn's approval id and digest")
    var changed = a
    changed.pendingApproval?.proposalDigest = String(repeating: "ef", count: 32)
    try require(shown != ShownApproval(pendingOf: changed), "a changed digest no longer matches what was shown")
    try require(CallWindowState.shownApproval(tasks: [b, a], since: start, lite: true, liteCard: .answer, layout: .pill, visible: true) == shown,
                "the lite answer card shows (and binds) the older approval")
    try require(CallWindowState.shownApproval(tasks: [b, a], since: start, lite: true, liteCard: .transcript, layout: .pill, visible: true) == nil,
                "the transcript card keeps the exactly-one rule")
    var bare = a
    bare.pendingApproval?.proposalDigest = nil
    try require(CallLiteAnswer.shownApproval(tasks: [bare, b], since: start) == nil, "the shown (oldest) approval has no stamp: nothing binds")

    let content = CallLiteAnswer.content(tasks: [done1, made], pages: [near], since: start, sticky: nil)
    try require(content?.judgment == "샌디스크가 제일 싸요." && content?.table?.rows.count == 3 && content?.page?.id == near.id
                && content?.approval == nil && content?.earlier == 1,
                "judgment, the page's small table, no approval, 지난 답 1")
    let ask = CallLiteAnswer.content(tasks: [done1, done2, a], pages: [], since: start, sticky: nil)
    try require(ask?.judgment == "Numbers에서 새 문서 버튼을 누를게요." && ask?.approval == CallLiteTranscript.approval
                && ask?.table == nil && ask?.page == nil && ask?.earlier == 2,
                "an approval turn: its progress as the judgment, the approval line, 지난 답 counts the answered turns")
    try require(CallLiteAnswer.earlierLabel(0) == nil && CallLiteAnswer.earlierLabel(2) == "지난 답 2", "지난 답 shows only when N > 0")
    try require(CallLiteAnswer.chip("SSD 비교표") == "▤ 페이지 · SSD 비교표", "the page chip")
    let tall = CallLiteAnswer.height(CallLiteAnswer.Content(turn: a.id, judgment: String(repeating: "길", count: 200),
                                                            table: CallLiteAnswer.table(page("다섯", at: 0, rows: 5, columns: 4)),
                                                            page: nil, approval: CallLiteTranscript.approval, earlier: 3))
    let short = CallLiteAnswer.height(CallLiteAnswer.Content(turn: a.id, judgment: "네.", table: nil, page: nil, approval: nil, earlier: 0))
    try require(tall <= CallPillMetrics.transcriptHeight && short < tall, "the card grows to fit, up to the transcript card's height")

    var opener = CallLiteAnswer.Opener()
    let now = start.addingTimeInterval(100)
    let ka = CallLiteAnswer.Key(turn: a.id, phase: .approval)
    try require(opener.tick(key: ka, card: .none, transcriptClick: nil, now: now), "an approval phase opens the card")
    try require(!opener.tick(key: ka, card: .answer, transcriptClick: nil, now: now), "open: updated in place, not reopened")
    opener.closed(key: ka)
    try require(!opener.tick(key: ka, card: .none, transcriptClick: nil, now: now), "closed by Alex: the same phase does not reopen")
    let kaAnswer = CallLiteAnswer.Key(turn: a.id, phase: .answer)
    try require(opener.tick(key: kaAnswer, card: .none, transcriptClick: nil, now: now), "the next phase opens it again")
    let k2 = CallLiteAnswer.Key(turn: done2.id, phase: .answer)
    try require(!opener.tick(key: k2, card: .settings, transcriptClick: nil, now: now), "a hand-opened settings card is never replaced")
    let k3 = CallLiteAnswer.Key(turn: failed.id, phase: .answer)
    try require(!opener.tick(key: k3, card: .settings, transcriptClick: nil, now: now), "... a later phase neither")
    try require(!opener.tick(key: k3, card: .transcript, transcriptClick: now.addingTimeInterval(-3), now: now),
                "a hand-opened transcript is kept for 10 s from the last click")
    try require(opener.tick(key: k3, card: .transcript, transcriptClick: now.addingTimeInterval(-11), now: now),
                "after 10 s the current phase opens")
    try require(!opener.tick(key: k2, card: .none, transcriptClick: nil, now: now), "a phase that passed while a card was held counts as shown")
}

@MainActor
func callLiteLadderCheck(start: Date) throws {
    let settle = CallLiteLadder.settle
    try require(settle == 3, "going down waits 3 s")
    func turn(_ status: TaskStatus, at seconds: Double, screen: Bool) -> TaskRecord {
        var record = TaskRecord(kind: .conversation, title: "대화", prompt: "열어줘", target: "Darvis", status: status, result: nil,
                                createdAt: start.addingTimeInterval(seconds), updatedAt: start.addingTimeInterval(seconds))
        let tool = screen ? "click" : "web_search"
        record.conversationSteps = [ConversationStep(tool: tool, verb: "누르기", target: "버튼", state: status.isTerminal ? .done : .running,
                                                     acts: screen, at: start.addingTimeInterval(seconds))]
        return record
    }
    func job(by turn: TaskRecord, _ status: TaskStatus, at seconds: Double) -> TaskRecord {
        var record = TaskRecord(kind: .codex, title: "코딩", prompt: "고쳐줘", target: "repo", status: status, result: nil,
                                createdAt: start.addingTimeInterval(seconds), updatedAt: start.addingTimeInterval(seconds))
        record.dispatchedBy = turn.id
        return record
    }
    func walk(_ steps: [(tasks: [TaskRecord], at: Double)], from shown: CallLiteLadder.Step = .notch,
              hand: CallLiteLadder.Hand = .init()) -> [CallLiteLadder.Step] {
        var shown = shown, pending: CallLiteLadder.Pending?
        var out: [CallLiteLadder.Step] = []
        for step in steps {
            let target = CallLiteLadder.target(tasks: step.tasks, since: start, hand: hand)
            (shown, pending) = CallLiteLadder.next(shown: shown, target: target, pending: pending, now: start.addingTimeInterval(step.at))
            out.append(shown)
        }
        return out
    }

    let screen = turn(.running, at: 1, screen: true)
    try require(screen.conversationSteps?.first?.usesScreen == true, "click is a screen tool")
    try require(CallLiteLadder.target(tasks: [screen], since: start, hand: .init()) == .column,
                "the newest turn with a running screen step asks for the column")
    var done = screen; done.status = .completed
    done.conversationSteps = done.conversationSteps?.map { var step = $0; step.state = .done; return step }
    try require(walk([([screen], 2), ([done], 10), ([done], 11)], from: .notch) == [.column, .column, .column],
                "completed + 1 s still shows the column")
    try require(walk([([screen], 2), ([done], 10), ([done], 13)], from: .notch) == [.column, .column, .notch],
                "completed + 3 s folds back to the notch")
    var waits = screen; waits.status = .awaitingApproval
    try require(CallLiteLadder.target(tasks: [waits], since: start, hand: .init()) == .column,
                "a turn waiting on an approval after it used the screen keeps the column")
    let old = turn(.running, at: -30, screen: true)
    try require(CallLiteLadder.target(tasks: [old], since: start, hand: .init()) == .notch, "an older call's turn does not count")
    try require(walk([([screen], 2), ([done], 10), ([screen], 11), ([screen], 14)], from: .notch) == [.column, .column, .column, .column],
                "work coming back inside the 3 s keeps the column")

    let asks = turn(.completed, at: 2, screen: false)
    let a = job(by: asks, .running, at: 3), b = job(by: asks, .running, at: 3)
    try require(CallLiteLadder.target(tasks: [asks, a, b], since: start, hand: .init()) == .canvas,
                "two live coding jobs of this call ask for the canvas")
    var aDone = a; aDone.status = .completed
    try require(walk([([asks, a, b], 4), ([asks, aDone, b], 20), ([asks, aDone, b], 22), ([asks, aDone, b], 23)], from: .notch)
                == [.canvas, .canvas, .canvas, .notch], "one job finishing folds the canvas to the notch after 3 s")
    let queued = job(by: asks, .queued, at: 3)
    try require(CallLiteLadder.target(tasks: [asks, a, queued], since: start, hand: .init()) == .canvas, "a queued job counts as live")
    let other = turn(.completed, at: -40, screen: false)
    try require(CallLiteLadder.target(tasks: [other, job(by: other, .running, at: 3), job(by: other, .running, at: 3)], since: start,
                                      hand: .init()) == .notch, "jobs another call dispatched do not count")
    try require(CallLiteLadder.target(tasks: [asks, a, b, screen], since: start, hand: .init()) == .column,
                "a screen-using turn running at the same time wins: the column")
    try require(walk([([asks, a, b], 4), ([asks, a, b, screen], 5)], from: .notch) == [.canvas, .column],
                "canvas → column is immediate (going up)")
    try require(walk([([asks, a, b, screen], 5), ([asks, a, b, done], 9), ([asks, a, b, done], 12)], from: .notch)
                == [.column, .column, .canvas], "column → canvas waits the 3 s")

    var compareA = job(by: asks, .running, at: 3), compareB = job(by: asks, .completed, at: 3)
    let group = UUID()
    compareA.compare = CompareMark(group: group, slot: 0, size: 2, question: "q")
    compareB.compare = CompareMark(group: group, slot: 1, size: 2, question: "q")
    try require(CallLiteLadder.target(tasks: [asks, compareA, compareB], since: start, hand: .init()) == .canvas,
                "an unfinished compare run of this call asks for the canvas")

    let closed = CallLiteLadder.Hand(pinned: false, closedAt: start.addingTimeInterval(10))
    try require(CallLiteLadder.target(tasks: [asks, a, b], since: start, hand: closed) == .notch,
                "closed by hand: the same two jobs do not reopen the canvas")
    let c = job(by: asks, .running, at: 12)
    try require(CallLiteLadder.target(tasks: [asks, a, b, c], since: start, hand: closed) == .canvas,
                "a third job started after the close reopens the canvas")
    try require(walk([([asks, a, b], 11)], from: .canvas, hand: closed) == [.canvas]
                && CallLiteLadder.next(shown: .canvas, target: .notch, pending: nil, now: start, immediate: true).step == .notch,
                "the press itself folds at once; a computed fold waits")
    let pinned = CallLiteLadder.Hand(pinned: true, closedAt: nil)
    try require(CallLiteLadder.target(tasks: [], since: start, hand: pinned) == .canvas, "a pinned canvas stays")
    try require(CallLiteLadder.target(tasks: [screen], since: start, hand: pinned) == .column, "the screen beats a pinned canvas")

    let second = turn(.running, at: 5, screen: true)
    try require(CallLiteLadder.screenTurn(in: [screen, second], since: start)?.id == screen.id, "the column shows the oldest live screen turn")
    try require(CallLiteLadder.screenTurn(in: [done, second], since: start)?.id == second.id, "a finished one is skipped")

    try require(CallLayout.resolved(.call, desktop: false, lite: true, ladder: .notch) == .pill, "notch = the pill")
    try require(CallLayout.resolved(.call, desktop: false, lite: true, ladder: .column) == .column, "column = the full-window column")
    try require(CallLayout.resolved(.call, canvas: false, desktop: false, lite: true, ladder: .canvas) == .canvas, "canvas = the canvas")
    try require(CallLayout.resolved(.work, canvas: true, desktop: false, lite: false) == .canvas
                && CallLayout.resolved(.column, canvas: true, desktop: false, lite: false) == .column, "full style: the press-only canvas as before")

    var waitsA = turn(.awaitingApproval, at: 6, screen: true)
    var approval = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기", cwd: CallApproval.screenTarget, reason: "r")
    approval.proposalDigest = String(repeating: "ab", count: 32)
    waitsA.pendingApproval = approval
    var waitsB = waitsA; waitsB.id = UUID()
    try require(CallWindowState.shownApproval(tasks: [waitsA], since: start, lite: true, liteCard: .none, layout: .column, visible: true,
                                              ladder: .column) != nil, "escalated to the column: the column's approval card binds")
    try require(CallWindowState.shownApproval(tasks: [waitsA], since: start, lite: true, liteCard: .none, layout: .canvas, visible: true,
                                              ladder: .canvas) != nil, "the canvas with exactly one approval binds it")
    try require(CallWindowState.shownApproval(tasks: [waitsA, waitsB], since: start, lite: true, liteCard: .none, layout: .canvas,
                                              visible: true, ladder: .canvas) == nil, "two approvals on the canvas: none binds (fail closed)")
    try require(CallWindowState.shownApproval(tasks: [waitsA], since: start, lite: true, liteCard: .none, layout: .pill, visible: true,
                                              ladder: .notch) == nil, "back at the notch with no card: nothing binds")
}
