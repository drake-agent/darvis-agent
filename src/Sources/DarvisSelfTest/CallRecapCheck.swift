import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

func callRecapCheck() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-recap-check-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "darvis-call-recap-check-\(UUID())"
    let defaults = try unwrapOrFail(UserDefaults(suiteName: suite), "a scratch defaults suite")
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = CallRecapStore(directory: root.appendingPathComponent("alex", isDirectory: true))
    let ended = Date(timeIntervalSince1970: 1_800_000_000)

    func call(_ lines: [(CallRecapLine.Role, String)], ended: Date = ended) -> CallRecapRecord {
        let recorder = CallRecapRecorder(startedAt: ended.addingTimeInterval(-60))
        for (index, line) in lines.enumerated() { recorder.add(line.0, line.1, at: ended.addingTimeInterval(Double(index) - 30)) }
        return recorder.record(endedAt: ended)
    }
    let first = call([(.user, "내 차 번호 뒷자리는 4827이야"), (.darvis, "네, 4827 기억할게요")])

    try require(CallRecap.isEnabled(defaults), "recall is on by default")
    try require(CallRecap.minutes(defaults) == 30 && CallRecap.window(defaults) == 1_800, "the window is 30 minutes by default")
    for minutes in [10, 60, 120] {
        defaults.set(minutes, forKey: CallRecap.minutesKey)
        try require(CallRecap.minutes(defaults) == minutes, "\(minutes) minutes are honoured")
    }
    defaults.set(45, forKey: CallRecap.minutesKey)
    try require(CallRecap.minutes(defaults) == 30, "45 minutes reads as 30")
    defaults.removeObject(forKey: CallRecap.minutesKey)

    try require(store.save(first), "a call with a user line is saved")
    try require(store.fileURL.path.hasSuffix("calls/last-call.json"), "the file is calls/last-call.json")
    let folderMode = (try FileManager.default.attributesOfItem(atPath: store.fileURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber)?.intValue
    let fileMode = (try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue
    try require(folderMode == 0o700 && fileMode == 0o600, "folder 0700, file 0600 (\(String(folderMode ?? 0, radix: 8)) \(String(fileMode ?? 0, radix: 8)))")
    let inside = store.load(now: ended.addingTimeInterval(29 * 60 + 59), defaults: defaults)
    try require(inside?.lines.first?.text == "내 차 번호 뒷자리는 4827이야", "29:59 after the call it loads")
    let block = try unwrapOrFail(CallRecap.block(record: inside, recentChat: [], now: ended.addingTimeInterval(29 * 60 + 59), window: 1_800),
                                "29:59: a block")
    try require(block.hasPrefix(CallRecap.heading) && block.contains("사용자: 내 차 번호 뒷자리는 4827이야") && block.contains("Darvis: 네, 4827 기억할게요"),
                "the block starts with the heading and carries both sides")
    try require(CallRecap.block(record: inside, recentChat: [], now: ended.addingTimeInterval(30 * 60 + 1), window: 1_800) == nil,
                "30:01: no block")
    try require(store.load(now: ended.addingTimeInterval(30 * 60 + 1), defaults: defaults) == nil, "30:01 after the call it does not load")
    try require(!FileManager.default.fileExists(atPath: store.fileURL.path), "and the expired file is deleted")
    print("CALL-RECAP-WINDOW-OK")

    for minutes in [10, 60, 120] {
        defaults.set(minutes, forKey: CallRecap.minutesKey)
        try require(store.save(first), "saved for \(minutes)")
        try require(store.load(now: ended.addingTimeInterval(Double(minutes * 60 - 1)), defaults: defaults) != nil, "\(minutes) min: in just before")
        try require(store.load(now: ended.addingTimeInterval(Double(minutes * 60 + 1)), defaults: defaults) == nil
                    && !FileManager.default.fileExists(atPath: store.fileURL.path), "\(minutes) min: out just after, file gone")
    }
    defaults.set(45, forKey: CallRecap.minutesKey)
    try require(store.save(first), "saved for 45")
    try require(store.load(now: ended.addingTimeInterval(31 * 60), defaults: defaults) == nil, "45 behaves as 30")
    defaults.removeObject(forKey: CallRecap.minutesKey)
    try require(store.save(first), "saved for the clock row")
    try require(store.load(now: ended.addingTimeInterval(-61), defaults: defaults) == nil
                && !FileManager.default.fileExists(atPath: store.fileURL.path), "an end more than 60 s ahead: nil, file gone")
    print("CALL-RECAP-MINUTES-OK")

    try require(store.save(first), "saved for the off row")
    CallRecap.setEnabled(false, defaults: defaults, store: store)
    try require(!CallRecap.isEnabled(defaults) && !FileManager.default.fileExists(atPath: store.fileURL.path), "turning recall off deletes the file")
    try require(store.save(first), "saved while off")
    try require(store.load(now: ended.addingTimeInterval(60), defaults: defaults) == nil
                && !FileManager.default.fileExists(atPath: store.fileURL.path), "off: nothing loads and the file goes")
    CallRecap.setEnabled(true, defaults: defaults, store: store)
    try require(CallRecap.isEnabled(defaults), "back on")
    print("CALL-RECAP-OFF-OK")

    let many = call((1...21).map { (.user, "줄 \($0)") })
    try require(store.save(many), "21 lines save")
    let kept = try unwrapOrFail(store.load(now: ended.addingTimeInterval(10), defaults: defaults), "21 lines load")
    try require(kept.lines.count == 20 && kept.lines.first?.text == "줄 2" && kept.lines.last?.text == "줄 21", "21 lines → the newest 20")
    let long = String(repeating: "가", count: 334)
    try require(store.save(call([(.user, long)])), "a 1,002-byte line saves")
    let cutLine = try unwrapOrFail(store.load(now: ended.addingTimeInterval(10), defaults: defaults)?.lines.first?.text, "the long line loads")
    try require(cutLine.utf8.count <= 300 && cutLine.hasSuffix("…") && long.hasPrefix(String(cutLine.dropLast())), "a long line is cut to ≤300 bytes ending …")
    try require(CallRecap.cut("abc", bytes: 300) == "abc" && CallRecap.cut("👍🏽👍🏽👍🏽", bytes: 10).utf8.count <= 10, "the cut keeps short lines and Character boundaries")
    let wide = call((1...20).map { (.user, String(repeating: "나", count: 96) + "\($0)") })
    try require(store.save(wide), "20 wide lines save")
    let budget = try unwrapOrFail(store.load(now: ended.addingTimeInterval(10), defaults: defaults), "wide lines load")
    try require(budget.lines.map { $0.text.utf8.count }.reduce(0, +) <= 3_000 && budget.lines.last?.text.hasSuffix("20") == true
                && budget.lines.count == 10, "over 3,000 bytes: whole oldest lines go (\(budget.lines.count) kept)")
    print("CALL-RECAP-CAPS-OK")

    let key = "sk-" + "proj4827abcdefghijklmnopqrstuv"
    let raw = "내 키는 \(key) 이야"
    try require(SecretText.redact(raw).removed > 0, "positive control: SecretText finds the key in the raw line")
    try require(store.save(call([(.user, raw), (.user, "주차는 지하 3층"), (.darvis, "알겠어요")])), "a call with a secret line saves its other lines")
    let onDisk = try String(contentsOf: store.fileURL, encoding: .utf8)
    try require(!onDisk.contains(key) && !onDisk.contains("proj4827abcdefghij") && !onDisk.contains("내 키는") && onDisk.contains("지하 3층")
                && onDisk.contains("\"version\":\(CallRecapRecord.currentVersion)"),
                "the line holding the key is dropped whole, the other lines stay, the file is stamped")
    print("CALL-RECAP-SECRET-OK")

    try require(store.save(first), "the previous call")
    let before = try Data(contentsOf: store.fileURL)
    try require(!store.save(call([(.darvis, "통화를 시작했어요")])), "a call with only Darvis lines is not saved")
    try require((try? Data(contentsOf: store.fileURL)) == before, "the previous file stays as it was")
    print("CALL-RECAP-NO-USER-OK")

    let stamp = #"{"version":\#(CallRecapRecord.currentVersion),"#
    for (name, text) in [("order", stamp + #""startedAt":"2027-01-15T08:02:00Z","endedAt":"2027-01-15T08:01:00Z","lines":[]}"#),
                         ("long", stamp + #""startedAt":"2027-01-15T08:00:00Z","endedAt":"2027-01-15T08:01:00Z","lines":[{"role":"user","text":""# + String(repeating: "a", count: 301) + #"","at":"2027-01-15T08:00:30Z"}]}"#)] {
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: store.fileURL)
        try require(store.load(now: ended.addingTimeInterval(10), defaults: defaults) == nil
                    && !FileManager.default.fileExists(atPath: store.fileURL.path), "a bad file (\(name)) loads nothing and is deleted")
    }
    print("CALL-RECAP-BAD-FILE-OK")

    let oldFragment = String(repeating: "Wq7z", count: 6)
    let oldLines = #""startedAt":"2027-01-15T08:00:00Z","endedAt":"2027-01-15T08:01:00Z","lines":[{"role":"user","text":"키 조각 "# + oldFragment
        + #"","at":"2027-01-15T08:00:30Z"}]}"#
    let oldNow = ISO8601DateFormatter().date(from: "2027-01-15T08:02:00Z") ?? ended
    for (name, text) in [("no version", "{" + oldLines), ("version 1", #"{"version":1,"# + oldLines), ("garbage", "{not json")] {
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: store.fileURL)
        let loaded = store.load(now: oldNow, defaults: defaults)
        try require(loaded == nil && (try? Data(contentsOf: store.fileURL)) == Data(text.utf8),
                    "an unstamped old file (\(name)) is not used and stays on disk unchanged")
    }
    try require(store.save(call([(.user, "새 통화 " + oldFragment.prefix(4)), (.darvis, "네")], ended: oldNow))
                && store.load(now: oldNow, defaults: defaults) != nil, "a new call replaces the old file with a stamped one that loads")
    store.delete()
    print("CALL-RECAP-OLD-FILE-OK")

    let tmpBase = root.appendingPathComponent("base", isDirectory: true)
    try require(CallRecapStore.directory(base: tmpBase, environment: [CallRecapStore.environmentKey: "/tmp/recap-x"]).path == "/tmp/recap-x",
                "DARVIS_CALL_RECAP_DIRECTORY replaces the folder")
    try require(CallRecapStore.directory(base: tmpBase, environment: [CallRecapStore.environmentKey: ""]) == tmpBase.appendingPathComponent("Darvis"),
                "an empty override is ignored")
    DarvisProfile.setGuestForTesting(false)
    defer { DarvisProfile.setGuestForTesting(nil) }
    try require(CallRecapStore(directory: CallRecapStore.directory(environment: [:])).fileURL.path.hasSuffix("Library/Application Support/Darvis/calls/last-call.json"),
                "Alex's default path ends Darvis/calls/last-call.json")
    let alex = CallRecapStore(directory: CallRecapStore.directory(base: tmpBase, environment: [:]))
    try require(alex.save(first), "saved with Alex's profile under the temporary base")
    DarvisProfile.setGuestForTesting(true)
    try require(CallRecapStore(directory: CallRecapStore.directory(environment: [:])).fileURL.path.hasSuffix("Library/Application Support/Darvis Guest/calls/last-call.json"),
                "the guest default path ends Darvis Guest/calls/last-call.json")
    let guest = CallRecapStore(directory: CallRecapStore.directory(base: tmpBase, environment: [:]))
    try require(guest.directory == tmpBase.appendingPathComponent("Darvis Guest") && guest.load(now: ended.addingTimeInterval(10), defaults: defaults) == nil,
                "the guest store does not load the file saved under Alex's folder")
    DarvisProfile.setGuestForTesting(false)
    try require(alex.load(now: ended.addingTimeInterval(10), defaults: defaults) != nil, "Alex's file is still there")
    print("CALL-RECAP-GUEST-OK")

    let now = ended.addingTimeInterval(300)
    let chat = [
        ConversationMessage(role: .user, text: "옛날 질문", createdAt: now.addingTimeInterval(-40 * 60)),
        ConversationMessage(role: .assistant, text: "옛날 답", createdAt: now.addingTimeInterval(-40 * 60 + 5)),
        ConversationMessage(role: .user, text: "주차장 몇 층이었지?", createdAt: now.addingTimeInterval(-200)),
        ConversationMessage(role: .assistant, text: "지하 3층이에요", createdAt: now.addingTimeInterval(-195)),
        ConversationMessage(role: .system, text: "시스템 줄", createdAt: now.addingTimeInterval(-190)),
        ConversationMessage(role: .user, text: "답 없는 질문 \(key)", createdAt: now.addingTimeInterval(-100)),
    ]
    let withChat = try unwrapOrFail(CallRecap.block(record: first, recentChat: chat, now: now, window: 1_800), "a block with chat")
    try require(withChat.contains(CallRecap.chatHeading) && withChat.contains("주차장 몇 층이었지?") && withChat.contains("지하 3층이에요"),
                "a recent pair is in the block")
    try require(!withChat.contains("옛날 질문") && !withChat.contains("시스템 줄") && !withChat.contains("답 없는 질문"),
                "recent chat older than the window, system and unpaired messages are left out")
    func pair(_ index: Int, _ question: String, _ answer: String) -> [ConversationMessage] {
        let asked = now.addingTimeInterval(Double(index * 10 - 100))
        return [ConversationMessage(role: .user, text: question, createdAt: asked),
                ConversationMessage(role: .assistant, text: answer, createdAt: asked.addingTimeInterval(5))]
    }
    var pairs: [ConversationMessage] = []
    for index in 1...6 { pairs += pair(index, "질문 \(index)", "답 \(index)") }
    let newest = try unwrapOrFail(CallRecap.block(record: first, recentChat: pairs, now: now, window: 1_800), "a block with 6 pairs")
    let third = newest.range(of: "질문 3")?.lowerBound ?? newest.endIndex
    let sixth = newest.range(of: "질문 6")?.lowerBound ?? newest.startIndex
    try require(!newest.contains("질문 2") && newest.contains("질문 3") && newest.contains("답 6") && third < sixth,
                "the newest 4 pairs, oldest first")
    let wideQuestion = String(repeating: "다", count: 90), wideAnswer = String(repeating: "라", count: 90)
    var bigChat: [ConversationMessage] = []
    for index in 1...4 { bigChat += pair(index, wideQuestion + "\(index)", wideAnswer) }
    let capped = try unwrapOrFail(CallRecap.block(record: first, recentChat: bigChat, now: now, window: 1_800), "a block with big chat")
    try require(!capped.contains(wideQuestion + "1") && capped.contains(wideQuestion + "4"),
                "chat over 2,000 bytes drops whole oldest pairs")
    let overlapped = [ConversationMessage(role: .user, text: "한국 수도?", createdAt: now.addingTimeInterval(-60)),
                      ConversationMessage(role: .user, text: "일본 수도?", createdAt: now.addingTimeInterval(-59)),
                      ConversationMessage(role: .assistant, text: "서울", createdAt: now.addingTimeInterval(-50)),
                      ConversationMessage(role: .assistant, text: "도쿄", createdAt: now.addingTimeInterval(-49))]
    let crossed = try unwrapOrFail(CallRecap.block(record: first, recentChat: overlapped, now: now, window: 1_800), "a block with overlapped chat")
    try require(!crossed.contains(CallRecap.chatHeading) && !crossed.contains("일본 수도?"), "overlapping questions and answers are left out")
    try require(CallRecap.block(record: nil, recentChat: chat, now: now, window: 1_800) == nil, "no record in the window: no block")
    print("CALL-RECAP-CHAT-OK")

    try require(CallFrontDesk.system.contains("지난 통화 블록이 있으면 지난 통화를 묻는 말에 그 내용으로 짧게 답해"),
                "the desk prompt says how to use the block")
    let jobs = [CallJobSnapshot(id: "1", state: .running, text: "서울 날씨", usesScreen: false, summary: nil)]
    let deskWith = CallFrontDesk.input(line: "지난 통화에서 말한 차 번호 뭐였지?", context: .init(), jobs: jobs, recap: block)
    let deskWithout = CallFrontDesk.input(line: "지난 통화에서 말한 차 번호 뭐였지?", context: .init(), jobs: jobs, recap: nil)
    try require(deskWith.contains(block) && !deskWithout.contains(CallRecap.heading), "the desk input carries the block only when given")
    let headingAt = deskWith.range(of: CallRecap.heading)?.lowerBound ?? deskWith.endIndex
    let jobsAt = deskWith.range(of: "지금 하는 일")?.lowerBound ?? deskWith.startIndex
    try require(headingAt < jobsAt, "the block comes before 지금 하는 일")
    let expired = CallRecap.block(record: inside, recentChat: [], now: ended.addingTimeInterval(30 * 60 + 1), window: 1_800)
    try require(!CallFrontDesk.input(line: "뭐였지?", context: .init(), jobs: [], recap: expired).contains(CallRecap.heading),
                "outside the window the desk input has no block")
    let session = XAIRealtimeAPI.sessionUpdate(voice: "eve", instructions: XAIRealtimeAPI.instructions(recap: block))["session"] as? [String: Any]
    let instructions = session?["instructions"] as? String ?? ""
    try require(instructions.hasPrefix(XAIRealtimeAPI.instructions) && instructions.contains(block), "the realtime instructions carry the block")
    try require(XAIRealtimeAPI.instructions(recap: nil) == XAIRealtimeAPI.instructions && XAIRealtimeAPI.instructions(recap: expired) == XAIRealtimeAPI.instructions,
                "without a block (or outside the window) the realtime instructions are unchanged")
    print("CALL-RECAP-USE-OK")
    try xaiOutboundGateCheck(call: { call($0, ended: ended) }, now: ended.addingTimeInterval(60))
    print("DARVIS_CALL_RECAP_OK")
}

@MainActor func callJobSummaryHoldCheck() throws {
    let key = String(repeating: "Hn6c", count: 12)
    let straddling = String(repeating: "라", count: 60) + " " + key + " 끝"
    try require(!CallRecap.holdsSecret(String(straddling.prefix(80))), "positive control: the first 80 characters alone look harmless")
    let jobs = CallJobRegistry()
    let failed = jobs.add(text: "서울 날씨 알려줘")
    let record = TaskRecord(kind: .conversation, title: "t", prompt: "p", target: "Darvis", status: .failed, error: straddling)
    jobs.bind(id: failed.id, taskID: record.id, requestID: record.requestID)
    jobs.apply(record)
    let failedSummary = jobs.job(failed.id)?.summary ?? ""
    try require(jobs.job(failed.id)?.state == .failed && failedSummary == CallRecap.heldText && !failedSummary.contains("Hn6c"),
                "a failed job whose error holds a key across the cut keeps the held text as its summary")
    let failedDirect = jobs.add(text: "부산 날씨 알려줘")
    jobs.fail(failedDirect.id, straddling)
    let done = jobs.add(text: "대구 날씨 알려줘")
    let doneRecord = TaskRecord(kind: .conversation, title: "t", prompt: "p", target: "Darvis", status: .completed, result: straddling)
    jobs.bind(id: done.id, taskID: doneRecord.id, requestID: doneRecord.requestID)
    jobs.apply(doneRecord)
    try require(jobs.job(failedDirect.id)?.summary == CallRecap.heldText && jobs.job(done.id)?.summary == CallRecap.heldText,
                "fail() and a done job's result summary hold it too")
    try require(!jobs.snapshots(activeOnly: false).contains { ($0.summary ?? "").contains("Hn6c") }, "no job snapshot carries a fragment of the key")
    try require(CallJobSummary.prefix(String(repeating: "마", count: 100)) == String(repeating: "마", count: 80) + "…"
                && CallJobSummary.whole("허용할까요?") == "허용할까요?", "harmless summaries are cut and kept as before")
    var legacy = jobs.job(failed.id)!
    legacy.summary = String(straddling.prefix(80)) + "…"
    var harmless = legacy
    harmless.summary = String(repeating: "마", count: 80) + "…"
    try require(CallJobSummary.restored(legacy).summary == CallRecap.heldText
                && CallJobSummary.restored(harmless).summary == harmless.summary,
                "a restored summary cut inside a key-like run is held; a harmless cut summary stays")
    let pin = String(4_000 + 827)
    try require(CallRecap.holdsSecretField("pass-key: " + pin) && CallRecap.holdsSecretField("pass: " + pin)
                && CallRecap.holdsSecretField("my.pass = " + pin) && !CallRecap.holdsSecretField("passport: " + pin),
                "pass-key, pass and my.pass with a short value trip; passport does not")
    print("CALL-JOB-SUMMARY-HOLD-OK")
}

private func xaiOutboundGateCheck(call: ([(CallRecapLine.Role, String)]) -> CallRecapRecord, now: Date) throws {
    func sent(_ event: [String: Any]) -> String { XAIRealtimeAPI.frame(event) }
    func parsed(_ frame: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(frame.utf8))) as? [String: Any] ?? [:]
    }
    func noteText(_ frame: String) -> String? {
        ((parsed(frame)["item"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
    }
    func toolText(_ frame: String) -> String? { (parsed(frame)["item"] as? [String: Any])?["output"] as? String }
    let held = XAIRealtimeAPI.heldText

    let slashKey = "/" + String(repeating: "xK9q", count: 11) + "Zw="
    try require(slashKey.count == 48 && CallRecap.holdsSecret(slashKey), "positive control: the 48-character / key holds a secret")
    let slashBlock = CallRecap.block(record: call([(.user, "키는 \(slashKey) 야"), (.user, "주차는 지하 3층"), (.darvis, "알겠어요")]),
                                     recentChat: [], now: now, window: 1_800) ?? ""
    let slashSetup = sent(XAIRealtimeAPI.sessionUpdate(voice: "eve", instructions: XAIRealtimeAPI.instructions(recap: slashBlock)))
    try require(!slashSetup.contains("xK9qxK9q") && slashSetup.contains("지하 3층"), "a / key in a recap line is not sent; the other lines are")
    let slashNote = sent(XAIRealtimeAPI.note("키 \(slashKey) 받았어요"))
    try require(!slashNote.contains("xK9qxK9q") && noteText(slashNote) == "[Darvis 알림] " + held, "a / key in a note is not sent; the held text goes")
    let rawItem: [String: Any] = ["type": "conversation.item.create",
                                  "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "키 " + slashKey]]]]
    try require(noteText(sent(rawItem)) == held, "a nested string holding a key is replaced by the gate")

    let longKey = String(repeating: "Pq8w", count: 12)
    let longResult = String(repeating: "가", count: 1_480) + " " + longKey + " 끝"
    let cutFirst = String(longResult.prefix(1_500))
    try require(!CallRecap.holdsSecret(cutFirst) && cutFirst.contains("Pq8w"), "positive control: the cut piece alone holds a key fragment the detector misses")
    let bounded = XAIRealtimeAPI.bounded(longResult, limit: 1_500)
    let longFrame = sent(XAIRealtimeAPI.toolOutput(callID: "c1", output: "1번 결과: " + bounded))
    try require(bounded == held && !longFrame.contains("Pq8w") && toolText(longFrame) == "1번 결과: " + held,
                "a key across the 1,500-character cut sends the held text, no fragment")
    try require(XAIRealtimeAPI.bounded(String(repeating: "나", count: 2_000), limit: 1_500).count == 1_500, "a harmless long result is still cut to 1,500")

    let password = "pass" + "word: " + "hu" + "nter7"
    let toolFrame = sent(XAIRealtimeAPI.toolOutput(callID: "c2", output: "1번 결과: 설정 " + password))
    try require(!toolFrame.contains("nter7") && toolText(toolFrame) == held && parsed(toolFrame)["type"] as? String == "conversation.item.create"
                && (parsed(toolFrame)["item"] as? [String: Any])?["call_id"] as? String == "c2",
                "a tool reply holding a short password is the held text; the frame's other fields stay")

    let jobKey = String(repeating: "Mv3t", count: 12)
    let jobResult = String(repeating: "다", count: 60) + " " + jobKey + " 끝"
    let jobSummary = String(jobResult.prefix(80)) + "…"
    try require(jobSummary.contains("Mv3t") && !CallRecap.holdsSecret(jobSummary), "positive control: the cut summary alone looks harmless")
    try require(CallJobSummary.prefix(jobResult) == held, "CallJobSummary itself now gives the held text for that result")
    let jobLine = XAIRealtimeAPI.bounded(jobSummary, limit: 120, sources: [jobResult, jobSummary, "서울 날씨"])
    try require(jobLine == held && !sent(XAIRealtimeAPI.toolOutput(callID: "c4", output: "1번 · 끝남 · " + jobLine)).contains("Mv3t"),
                "a summary made from a result holding a key is the held text")
    try require(XAIRealtimeAPI.bounded("맑음", limit: 120, sources: ["서울 맑음, 18도", nil]) == "맑음", "a harmless summary stays")

    let pin = String(4_000 + 827)
    for field in ["비밀번호: " + pin, "DB_PASSWORD=" + pin, #"{"비밀번호":""# + pin + #""}"#, "db.passwd = " + pin, "암호 " + "= " + pin,
                  "인증키: " + pin, "토큰=" + pin, "X-Api-Key: " + pin, "app-secret: " + pin, "pass: " + pin, "user_pwd=" + pin] {
        try require(CallRecap.holdsSecret(field), "a secret-named field with a short value holds a secret (\(field.prefix(12))…)")
        try require(!sent(XAIRealtimeAPI.toolOutput(callID: "c5", output: "설정 " + field)).contains(pin), "and it is not sent (\(field.prefix(12))…)")
    }
    for empty in [#"{"password":""}"#, #"DB_PASSWORD="""#, "비밀번호: ''"] {
        try require(!CallRecap.holdsSecret(empty) && toolText(sent(XAIRealtimeAPI.toolOutput(callID: "c6", output: empty))) == empty,
                    "an empty secret field is unchanged (\(empty))")
    }

    let quotedPin = #"{"password": "'"# + String(4_000 + 827) + #""}"#
    try require(CallRecap.holdsSecret(quotedPin) && toolText(sent(XAIRealtimeAPI.toolOutput(callID: "c7", output: quotedPin))) == held,
                "a double-quoted value starting with a single quote is held")
    try require(CallRecap.holdsSecret(#"token = "a\"b""#) && CallRecap.holdsSecret("api_key=`" + "x9" + "`"),
                "an escaped quote inside a value and a backtick-quoted value are read as values")
    let envBlock = "DB_PASSWORD=\nDB_HOST=localhost\nPASSWORD:\t\nport: 5432"
    try require(!CallRecap.holdsSecretField(envBlock), "the field scanner never takes the next line as an empty value's value")
    let shortEnv = "DB_PASSWORD=\nport: 5432\nPASSWORD:\t\nhost: db"
    try require(!CallRecap.holdsSecret(shortEnv) && toolText(sent(XAIRealtimeAPI.toolOutput(callID: "c8", output: shortEnv))) == shortEnv,
                "an empty unquoted value followed by a normal line is sent unchanged")
    try require(CallRecap.holdsSecret("DB_PASSWORD=" + String(4_000 + 827) + "\nDB_HOST=localhost")
                && CallRecap.holdsSecretField("DB_PASSWORD=" + String(4_000 + 827) + "\nDB_HOST=localhost"), "a filled env value on the same line still trips")

    let sha = String(repeating: "0123456789abcdef", count: 4)
    let plain = "서울 날씨 찾았어요. 커밋 b9dc73f5, 검증 sha256=\(sha)"
    try require(noteText(sent(XAIRealtimeAPI.note(plain))) == "[Darvis 알림] " + plain
                && toolText(sent(XAIRealtimeAPI.toolOutput(callID: "c3", output: plain))) == plain, "a harmless note and tool reply are unchanged")
    let setup = parsed(sent(XAIRealtimeAPI.sessionUpdate(voice: "eve", instructions: XAIRealtimeAPI.instructions,
                                                         tools: [["type": "function", "name": "darvis_task", "description": "d"]])))
    try require((setup["session"] as? [String: Any])?["instructions"] as? String == XAIRealtimeAPI.instructions
                && ((setup["session"] as? [String: Any])?["tools"] as? [[String: Any]])?.first?["name"] as? String == "darvis_task",
                "a harmless session.update is unchanged")
    let pcm = Data((0..<4_800).map { UInt8(truncatingIfNeeded: $0 &* 37) })
    try require(parsed(sent(XAIRealtimeAPI.append(pcm)))["audio"] as? String == pcm.base64EncodedString(), "microphone audio goes as encoded")
    print("CALL-RECAP-XAI-GATE-OK")
}

@MainActor
func callRecapNamedLineCheck() async throws {
    let block = CallRecap.heading + "\n사용자: 내 차 번호 12가 3456 기억해 줘\nDarvis: 12가 3456 기억할게요"
    let prompts = RecapPromptLog()
    let desk = CallFrontDeskSession()
    desk.setWriter { _, input in
        prompts.add(input)
        return input.contains("12가 3456")
            ? #"{"to":"darvis","why":"","say":"12가 3456이에요.","intent":"chat","job":"","text":""}"#
            : #"{"to":"darvis","why":"","say":"모르겠어요.","intent":"chat","job":"","text":""}"#
    }
    desk.setRecap(block)
    let stash = CallDeskStash()
    var sent: [String] = []
    let gate = AddresseeGate(judge: { line, context in
        let reply = await desk.judgeLine(line, context: context)
        stash.store(text: line, reply: reply)
        return reply.addressee
    }, isSecret: { ConversationPrompting.containsCredentials($0) }, send: { _, text in sent.append(text) })
    gate.policy = .send
    gate.judgesNamed = { _ in desk.hasRecap }
    let line = "다비스야, 지난 통화에서 말한 차 번호 뭐였지?"
    gate.hear(line)
    for _ in 0..<300 where sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try require(sent == [line], "the named line is sent (\(sent))")
    let reply = stash.take(text: line) ?? desk.ask(line)
    try require(prompts.count == 1 && reply.say.contains("12가 3456"),
                "a Darvis-named question about the last call is answered from the block (desk model asked \(prompts.count)×, say: \(reply.say))")
    desk.setRecap(nil)
    sent.removeAll()
    gate.hear("다비스야 지금 몇 시야?")
    for _ in 0..<300 where sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try require(sent == ["다비스야 지금 몇 시야?"] && prompts.count == 1, "without a block a named line skips the model")
    print("CALL-RECAP-NAMED-OK")
}

private final class RecapPromptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var prompts: [String] = []
    func add(_ prompt: String) { lock.withLock { prompts.append(prompt) } }
    var count: Int { lock.withLock { prompts.count } }
}
