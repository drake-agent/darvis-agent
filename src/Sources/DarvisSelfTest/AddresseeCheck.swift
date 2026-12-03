import Foundation
import DarvisCore
import DarvisHost

@MainActor
func addresseeCheck() async throws {
    let fake = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-codex-direct-\(UUID())", isDirectory: true)
    let wrapper = fake.appendingPathComponent("codex-cli/bin/codex"), native = fake.appendingPathComponent("codex-cli/CodexCLI.app/Contents/MacOS/codex")
    for file in [wrapper, native] {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    try require(AgentExecutables.direct(wrapper).path == native.resolvingSymlinksInPath().path, "ChatGPT's codex script starts its native binary directly")
    try FileManager.default.removeItem(at: native)
    try require(AgentExecutables.direct(wrapper).path == wrapper.resolvingSymlinksInPath().path, "without the native binary the script itself is used")
    let other = fake.appendingPathComponent("bin/codex")
    try require(AgentExecutables.direct(other).path == other.resolvingSymlinksInPath().path, "any other codex path is unchanged")
    try? FileManager.default.removeItem(at: fake)
    let now = Date()
    let rules: [(String, Date?, AddresseeVerdict?)] = [
        ("여보 저녁 뭐 먹을까?", nil, .notForDarvis(AddresseeReason.person)),
        ("자기야 이거 봐봐", nil, .notForDarvis(AddresseeReason.person)),
        ("엄마, 나 이따 나가", nil, .notForDarvis(AddresseeReason.person)),
        ("엄마야", nil, .notForDarvis(AddresseeReason.person)),
        ("형님 오셨어요", nil, .notForDarvis(AddresseeReason.person)),
        ("민수야 이리 와봐", nil, .notForDarvis(AddresseeReason.person)),
        ("지훈아, 숙제 했어?", nil, .notForDarvis(AddresseeReason.person)),
        ("엄마 생일이 언제였지", nil, nil),
        ("괜찮아 그걸로 해줘", nil, nil),
        ("있잖아 내일 날씨 어때", nil, nil),
        ("아니야 그거 말고", nil, nil),
        ("먹어야 하나", nil, nil),
        ("다비스 근처 파스타집 찾아줘", nil, .toDarvis),
        ("Darvis, what time is it", nil, .toDarvis),
        ("자비스 불 꺼줘", nil, .toDarvis),
        ("다비스야 오늘 일정 알려줘", nil, .toDarvis),
        ("근처 파스타집 찾아줘", nil, nil),
        ("응 그걸로 해줘", now.addingTimeInterval(-3), nil),
        ("오 거기 가봤어 맛있어", now.addingTimeInterval(-3), nil),
        ("응 그걸로 해줘", now.addingTimeInterval(-12), nil),
        ("음…", now.addingTimeInterval(-2), nil),
        ("여보 이거 봐", now.addingTimeInterval(-2), .notForDarvis(AddresseeReason.person))
    ]
    for (text, finished, expected) in rules {
        let got = AddresseeRules.local(text, heardAt: now, darvisFinishedAt: finished)
        try require(got == expected, "rule: \(text) → \(String(describing: expected)) (got \(String(describing: got)))")
    }

    let parses: [(String, AddresseeVerdict?)] = [
        (#"{"to":"darvis","why":""}"#, .toDarvis),
        (#"{"to":"other","why":"다른 사람 목소리"}"#, .notForDarvis(AddresseeReason.otherVoice)),
        (#"{"to":"unsure","why":"혼잣말 같아요"}"#, .unsure(AddresseeReason.selfTalk)),
        ("```json\n{\"to\":\"other\",\"why\":\"옆 사람에게 한 말\"}\n```", .notForDarvis(AddresseeReason.person)),
        (#"{"to":"other","why":"아무 말이나 길게 써 봄","extra":1}"#, .notForDarvis(AddresseeReason.person)),
        (#"{"to":"darvis","confidence":0.9}"#, .toDarvis),
        (#"{"to":"me","why":""}"#, nil),
        (#"{"to":1}"#, nil),
        (#"{"why":"혼잣말 같아요"}"#, nil),
        ("다비스에게 한 말이에요", nil),
        ("", nil),
        ("{not json}", nil)
    ]
    for (output, expected) in parses {
        try require(AddresseeFormat.parse(output) == expected, "parse: \(output.prefix(40)) → \(String(describing: expected))")
    }

    let failed = AddresseeVerdict.unsure(AddresseeReason.failed)
    let slow: OneShotWriter = { _, _ in try await Task.sleep(for: .seconds(2)); return #"{"to":"darvis"}"# }
    let started = Date()
    let timedOut = await AddresseeJudge.judge("근처 파스타집 찾아줘", context: .init(), writer: slow, limit: .milliseconds(200))
    try require(timedOut == failed && Date().timeIntervalSince(started) < 1, "a judge past its deadline → unsure 판단 못 했어요 (no wait)")
    try require(AddresseeJudge.limit == .milliseconds(3_500), "the judge's deadline is 3.5 s")
    let broken: OneShotWriter = { _, _ in throw CheckError.failed("model down") }
    try require(await AddresseeJudge.judge("x", context: .init(), writer: broken) == failed, "a model error → unsure")
    let chatty: OneShotWriter = { _, _ in "음, 아마 Darvis에게 한 말 같아요." }
    try require(await AddresseeJudge.judge("x", context: .init(), writer: chatty) == failed, "garbage → unsure")
    try require(await AddresseeJudge.judge("x", context: .init(), writer: nil) == failed, "no model → unsure")
    let calls = Counter()
    let counting: OneShotWriter = { _, _ in calls.add(); return #"{"to":"darvis"}"# }
    let secret = "비밀번호는 Hunter2024!! 이야"
    try require(await AddresseeJudge.judge(secret, context: .init(), writer: counting) == failed && calls.value == 0,
                "a line the credential filter would cut never reaches the model")
    let leakyContext = AddresseeContext(lines: [.init(speaker: .heard, text: "api_key=sk-abcdefghijklmnop", verdict: "무시함")])
    try require(await AddresseeJudge.judge("이거 저장해줘", context: leakyContext, writer: counting) == failed && calls.value == 0,
                "context with a credential never reaches the model either")
    let input = AddresseeFormat.input(line: "그거 열어줘", context: AddresseeContext(lines: [
        .init(speaker: .heard, text: "근처 파스타집 찾아줘", verdict: "보냄"), .init(speaker: .darvis, text: "두 곳 있어요.", verdict: nil)],
        frontApp: "Safari"))
    try require(input.contains("- Darvis: 두 곳 있어요.") && input.contains("[보냄]") && input.contains("Safari") && input.hasSuffix("판정할 줄: 그거 열어줘"),
                "the model sees the previous lines, Darvis labelled, and the front app")

    try require(AddresseeRouting.route("응 해줘", gateOn: true, approvalPending: true) == .direct, "an approval answer bypasses the gate")
    try require(AddresseeRouting.route("보내줘", gateOn: true, approvalPending: true) == .direct, "an action approval word bypasses the gate")
    try require(AddresseeRouting.route("근처 파스타집 찾아줘", gateOn: true, approvalPending: true) == .gate, "other words during an approval are judged")
    try require(AddresseeRouting.route("응 해줘", gateOn: true, approvalPending: false) == .gate, "without an approval, 응 해줘 is judged")
    try require(AddresseeRouting.route("여보 저녁 뭐 먹을까?", gateOn: false, approvalPending: false) == .direct, "gate off = today's behaviour")
    try require(AddresseeSettings.isEnabled(UserDefaults(suiteName: "darvis-addressee-\(UUID())")!), "말 가려듣기 is on by default")
    try require(AddresseeSettings.unsure(UserDefaults(suiteName: "darvis-addressee-\(UUID())")!) == .send, "애매할 때 = 보내기 by default (2026-10-09)")

    do {
        let harness = Harness(judge: { line, _ in
            if line.contains("회의") { try? await Task.sleep(for: .milliseconds(400)) }
            return .toDarvis
        })
        let first = harness.gate.hear("내일 회의 몇 시였지")
        let second = harness.gate.hear("다비스 불 꺼줘")
        try await Task.sleep(for: .milliseconds(100))
        try require(harness.state(second) == .judging && harness.sent.isEmpty, "line 2 waits while line 1 is still being judged")
        try await until { harness.sent.count == 2 }
        try require(harness.sent.map(\.0) == [first, second], "lines are sent in arrival order")
        try require(harness.gate.heardCount == 2 && harness.gate.sentCount == 2, "들음 2 · 보냄 2")
    }

    do {
        let harness = Harness(judge: { _, _ in .notForDarvis(AddresseeReason.otherVoice) })
        harness.gate.hear("여보 저녁 뭐 먹을까?")
        harness.gate.hear("비밀번호는 Hunter2024!! 이야")
        harness.gate.addReply("걸어서 8분 안에 두 곳 있어요.")
        let third = harness.gate.hear("음 파스타 괜찮은데")
        try await until { harness.state(third) != .judging }
        try require(harness.judged.value == 1, "only the plain line reached the model (rule and credential lines did not)")
        try require(harness.contexts.first?.lines.contains { $0.speaker == .darvis } == true, "the model sees Darvis's own reply, labelled")
        try require(harness.contexts.first?.lines.contains { $0.text.contains("Hunter") } == false, "an earlier credential line is left out of the context")
        try require(harness.ignored.count == 2 && harness.sent.isEmpty, "the room talk and the other voice are ignored; the credential line asks")
        try require(harness.gate.lines.contains { $0.state == .unsure(AddresseeReason.failed) }, "the credential line is unsure 판단 못 했어요")
    }

    for policy in AddresseeSettings.Unsure.allCases {
        let harness = Harness(judge: { _, _ in .unsure(AddresseeReason.selfTalk) })
        harness.gate.policy = policy
        let id = harness.gate.hear("내일 회의가 몇 시였더라")
        try await until { harness.state(id) != .judging }
        switch policy {
        case .send: try require(harness.sent.map(\.1) == ["내일 회의가 몇 시였더라"], "애매할 때 보내기: sent")
        case .drop: try require(harness.state(id) == .ignored(AddresseeReason.selfTalk) && harness.sent.isEmpty, "애매할 때 무시: ignored")
        case .ask: try require(harness.state(id) == .unsure(AddresseeReason.selfTalk) && harness.sent.isEmpty, "애매할 때 물어보기: waits for a press")
        }
    }

    do {
        let harness = Harness(judge: { _, _ in .unsure(AddresseeReason.selfTalk) })
        try require(harness.gate.unsureTimeout == .seconds(5), "an unanswered 애매함 line waits 5 s")
        harness.gate.unsureTimeout = .milliseconds(150)
        let expired = harness.gate.hear("아 근데 내일 회의가 몇 시였더라")
        try await until { harness.state(expired) == .ignored(AddresseeReason.selfTalk) }
        try require(harness.sent.isEmpty, "an expired 애매함 line sends nothing")
        harness.gate.unsureTimeout = .seconds(5)
        let yes = harness.gate.hear("회의 자료 열어줘")
        try await until { harness.state(yes) == .unsure(AddresseeReason.selfTalk) }
        harness.gate.sendLine(yes)
        try require(harness.state(yes) == .sent(AddresseeReason.confirmed) && harness.sent.last?.1 == "회의 자료 열어줘", "보내기 on 애매함 sends that text")
        let no = harness.gate.hear("이거 뭐였지")
        try await until { harness.state(no) == .unsure(AddresseeReason.selfTalk) }
        harness.gate.dismiss(no)
        try require(harness.state(no) == .ignored(AddresseeReason.selfTalk) && harness.sent.count == 1, "아니 ignores it")
        harness.gate.sendLine(expired)
        try require(harness.state(expired) == .sent(AddresseeReason.sentByMe) && harness.sent.last?.1 == "아 근데 내일 회의가 몇 시였더라",
                    "보내기 on an ignored line sends exactly that text (내가 보냄)")
        harness.gate.sendLine(expired)
        try require(harness.sent.count == 2, "a sent line cannot be sent twice")
        harness.gate.canAsk = { false }
        let folded = harness.gate.hear("이건 뭐지")
        try await until { harness.state(folded) != .judging }
        try require(harness.state(folded) == .ignored(AddresseeReason.selfTalk), "without the column (bubble, folded) a 애매함 line is simply not sent")
    }

    do {
        let harness = Harness(judge: { line, context in await AddresseeJudge.judge(line, context: context, writer: { _, _ in "??" }) })
        harness.gate.policy = .ask
        let id = harness.gate.hear("저거 진짜야?")
        try await until { harness.state(id) != .judging }
        try require(harness.state(id) == .unsure(AddresseeReason.failed) && harness.sent.isEmpty, "a judge failure asks, never sends")
    }

    do {
        let harness = Harness(judge: { _, _ in try? await Task.sleep(for: .milliseconds(300)); return .toDarvis })
        harness.gate.hear("근처 파스타집 찾아줘")
        harness.gate.hear("거기 예약 화면 열어줘")
        harness.gate.clear()
        try require(harness.gate.lines.isEmpty && harness.gate.heardCount == 0 && harness.gate.sentCount == 0, "call end clears every line")
        try await Task.sleep(for: .milliseconds(500))
        try require(harness.sent.isEmpty, "a judgment that finishes after the call ended sends nothing")
        let after = harness.gate.hear("다비스 불 꺼줘")
        try await until { harness.state(after) != .judging }
        try require(harness.sent.map(\.1) == ["다비스 불 꺼줘"], "the next call's lines are judged as usual")
    }
    print("DARVIS_ADDRESSEE_OK")
}

@MainActor
func addresseeLiveCheck() async throws {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    guard let path = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex", "\(home)/.local/bin/codex", "/opt/homebrew/bin/codex"]
        .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { print("DARVIS_ADDRESSEE_LIVE_SKIPPED: no codex"); return }
    let codex = URL(fileURLWithPath: path)
    let logs = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-addressee-live-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: logs) }
    let writer: OneShotWriter
    let warm = AddresseeLuna(executable: codex, logDirectory: logs)
    if ProcessInfo.processInfo.environment["DARVIS_ADDRESSEE_COLD"] == "1" {
        let luna = AgentBrief.lunaWriter(executable: codex, logDirectory: logs, effort: "low")
        writer = { system, input in try await luna(system, input, []) }
    } else {
        let started = Date()
        await warm.warmUp()
        print(String(format: "warm-up (app server start, before the call's first line) %.2fs", Date().timeIntervalSince(started)))
        writer = warm.writer
    }
    defer { Task { await warm.stop() } }
    let limit: Duration = ProcessInfo.processInfo.environment["DARVIS_ADDRESSEE_LIMIT_MS"].flatMap(Int.init).map { .milliseconds($0) } ?? AddresseeJudge.limit
    let cases: [(String, String)] = [
        ("근처 파스타집 찾아줘", "darvis"), ("내일 아침 7시에 알람 맞춰줘", "darvis"), ("지금 보고 있는 페이지 요약해줘", "darvis"),
        ("이 메일 답장 초안 써줘", "darvis"), ("오늘 서울 날씨 어때?", "darvis"), ("음악 좀 꺼줘", "darvis"),
        ("요즘 외장 SSD 뭐가 괜찮아?", "darvis"), ("그거 좀 더 자세히 말해줘", "darvis"), ("아 그렇구나 그럼 둘 중에 뭐가 나아?", "darvis"),
        ("너는 어떻게 생각해?", "darvis"), ("오늘 좀 피곤하네 재밌는 얘기 해줘", "darvis"), ("음 그건 별로인데 다른 거 없어?", "darvis"),
        ("그럼 그걸로 하자", "darvis"), ("아니 그게 아니라 내 말은 회의 시간이 바뀌었다는 거야", "darvis"),
        ("민수야 이거 봐봐", "other"), ("여보 저녁 뭐 먹을래?", "other"),
        ("저녁 뭐 먹을래?", "other"), ("오 거기 가봤어 맛있어", "other"), ("예약은 내가 할게", "other"),
        ("너 내일 몇 시에 퇴근해?", "other"), ("아 진짜 피곤하다", "self"), ("어디 뒀더라 내 안경", "self"),
        ("아 근데 내일 회의가 몇 시였더라", "self"), ("그거 웃기지 않아?", "other")
    ]
    var correct = 0, failures = 0
    var latencies: [Double] = []
    for (line, label) in cases {
        let started = Date()
        let verdict = await AddresseeJudge.judge(line, context: AddresseeContext(frontApp: "Safari"), writer: writer, limit: limit)
        let seconds = Date().timeIntervalSince(started)
        latencies.append(seconds)
        let got: String
        switch verdict {
        case .toDarvis: got = "darvis"
        case .notForDarvis: got = "other"
        case .unsure(let why): got = why == AddresseeReason.failed ? "failed" : "unsure"
        }
        if got == "failed" { failures += 1 }
        let right = label == "darvis" ? got == "darvis" : (got == "other" || got == "unsure")
        if right { correct += 1 }
        print(String(format: "%@ %.2fs label=%@ got=%@", right ? "OK  " : "MISS", seconds, label, got))
    }
    latencies.sort()
    let p50 = latencies[latencies.count / 2], p90 = latencies[min(latencies.count - 1, Int(Double(latencies.count) * 0.9))]
    print(String(format: "DARVIS_ADDRESSEE_LIVE: %d/%d correct, %d failed/timeouts, p50 %.2fs, p90 %.2fs (limit %@)",
                 correct, cases.count, failures, p50, p90, String(describing: limit)))
}

@MainActor
private final class Harness {
    private let sends = SendBox()
    private let box = ContextBox()
    let judged = Counter()
    var ignored: [UUID] = []
    let gate: AddresseeGate
    var sent: [(UUID, String)] { sends.items }
    var contexts: [AddresseeContext] { box.items }

    init(judge: @escaping AddresseeGate.Judge) {
        let box = self.box, counter = judged, sends = self.sends
        gate = AddresseeGate(judge: { line, context in
            counter.add()
            box.append(context)
            return await judge(line, context)
        }, isSecret: { ConversationPrompting.containsCredentials($0) }, send: { id, text in sends.items.append((id, text)) })
        gate.onIgnored = { [weak self] line in self?.ignored.append(line.id) }
    }

    func state(_ id: UUID) -> AddresseeGate.Line.State? { gate.lines.first { $0.id == id }?.state }
}

@MainActor
private final class SendBox { var items: [(UUID, String)] = [] }

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class ContextBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [AddresseeContext] = []
    var items: [AddresseeContext] { lock.withLock { list } }
    func append(_ context: AddresseeContext) { lock.withLock { list.append(context) } }
}

@MainActor
private func until(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<150 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw CheckError.failed("timed out waiting")
}
