import Foundation
import DarvisCore
import DarvisHost

@MainActor func guestLearnCheck() async throws {
    setvbuf(stdout, nil, _IONBF, 0)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-guest-learn-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    DarvisProfile.setGuestForTesting(true)
    defer { DarvisProfile.setGuestForTesting(nil) }
    let home = root.appendingPathComponent("home", isDirectory: true)
    let now = Date()
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func stamp(_ daysAgo: Double, hour offset: Double = 0) -> String { iso.string(from: now.addingTimeInterval(-daysAgo * 86_400 - offset * 3600)) }
    func line(_ object: [String: Any]) throws -> String {
        if let raw = object["__raw"] as? String { return raw }
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
    func write(_ relative: String, _ lines: [[String: Any]], modified: Date? = nil) throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (try lines.map(line).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }
    func oversized(_ marker: String, bytes: Int, days: Double) -> [String: Any] {
        ["__raw": #"{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":""# + marker + " "
            + String(repeating: "y", count: bytes) + #""},"timestamp":""# + stamp(days) + #"","cwd":"/Users/friend/dev/alpha"}"#]
    }
    func claudeUser(_ content: Any, days: Double, cwd: String = "/Users/friend/dev/alpha", extra: [String: Any] = [:]) -> [String: Any] {
        var object: [String: Any] = ["type": "user", "message": ["role": "user", "content": content], "timestamp": stamp(days),
                                     "cwd": cwd, "isSidechain": false, "userType": "external", "origin": ["kind": "human"]]
        for (key, value) in extra { object[key] = value }
        return object
    }

    let good1 = "Swift로 노치 앱 만들고 있어. 답은 짧게 결론부터 말해줘"
    let good2 = "테스트 먼저 돌려 보고 결과만 알려줘"
    let good3 = "worktree 에서 빌드 확인해 줘"
    let codexGood = "이 리팩터 PR 설명을 한국어로 써 줘"
    let codexOld = "예전 형식 메시지도 읽어 줘"
    let paste = "PASTE_MARKER " + String(repeating: "로그 줄 ", count: 400)
    try write(".claude/projects/-Users-friend-dev-alpha/s1.jsonl", [
        claudeUser(good1, days: 1),
        claudeUser([["type": "tool_result", "tool_use_id": "t1", "content": "TOOLOUT_MARKER"]], days: 1, extra: ["toolUseResult": ["stdout": "TOOLOUT_MARKER"]]),
        claudeUser("META_MARKER skill text", days: 1, extra: ["isMeta": true]),
        claudeUser("<command-name>/clear</command-name> COMMAND_MARKER", days: 1),
        claudeUser("Caveat: CAVEAT_MARKER local command output", days: 1),
        claudeUser("[Request interrupted by user] INTERRUPT_MARKER", days: 1),
        claudeUser("PEER_MARKER subagent report", days: 1, extra: ["origin": ["kind": "peer"]]),
        claudeUser("NOTIFY_MARKER", days: 1, extra: ["origin": ["kind": "task-notification"]]),
        claudeUser(paste, days: 1),
        claudeUser("키 바꿨어 OPENAI_API_KEY=sk-\("")proj-CREDMARKERabcdefghijklmnop", days: 1),
        claudeUser("연락은 EMAIL_MARKER friend@example.com 으로", days: 1),
        claudeUser("PHONE_MARKER 010-1234-5678 로 알려줘", days: 1),
        claudeUser("URL_MARKER https://example.com/page?q=swift 봐 줘", days: 1),
        claudeUser("OLD_MARKER 오래된 메시지", days: 100),
        claudeUser(good1, days: 2),
        claudeUser([["type": "text", "text": good2], ["type": "image", "source": [:]]], days: 3, cwd: "/Users/friend/dev/alpha/.claude/worktrees/agent-1"),
        claudeUser(good3, days: 4, cwd: "/Users/friend"),
        ["type": "assistant", "message": ["content": [["type": "text", "text": "ASSISTANT_MARKER"]]], "timestamp": stamp(1)],
        claudeUser("SUMMARY_MARKER compacted conversation with tool output", days: 1, extra: ["isCompactSummary": true]),
        claudeUser("VISIBLE_MARKER transcript only", days: 1, extra: ["isVisibleInTranscriptOnly": true]),
        claudeUser("QUEUE_MARKER queued", days: 1, extra: ["queueTranscriptOnly": true]),
        claudeUser("COMPANION_MARKER attached", days: 1, extra: ["turnCompanion": true]),
        claudeUser("TURNORIGIN_MARKER scheduled run", days: 1, extra: ["turnOrigin": "scheduled"]),
        claudeUser("PROMPTSRC_MARKER injected", days: 1, extra: ["promptSource": "system"]),
        claudeUser("SRCTOOL_MARKER from a tool", days: 1, extra: ["sourceToolUseID": "toolu_1"]),
        claudeUser("typed in the desktop app TURN_HUMAN_OK", days: 5, extra: ["turnOrigin": "human", "promptSource": "sdk"]),
        oversized("OVERSIZE_MARKER", bytes: 200_000, days: 1)
    ])
    try write(".claude/projects/-Users-friend-dev-alpha/s1/subagents/agent-x.jsonl", [claudeUser("SUBAGENT_MARKER", days: 1)])
    try write(".claude/projects/-Users-friend-dev-old/s0.jsonl", [claudeUser("STALEFILE_MARKER", days: 1)],
              modified: now.addingTimeInterval(-120 * 86_400))
    let day = Calendar.current.dateComponents([.year, .month, .day], from: now)
    let dayPath = String(format: "%04d/%02d/%02d", day.year!, day.month!, day.day!)
    func codexMeta(_ source: Any, cwd: String = "/Users/friend/dev/beta") -> [String: Any] {
        ["type": "session_meta", "timestamp": stamp(0.5), "payload": ["id": UUID().uuidString, "cwd": cwd, "source": source, "originator": "x"]]
    }
    func codexUser(_ text: String, days: Double) -> [String: Any] {
        ["type": "event_msg", "timestamp": stamp(days),
         "payload": ["type": "item_completed", "item": ["type": "UserMessage", "id": "u", "content": [["type": "text", "text": text, "text_elements": []]]]]]
    }
    try write(".codex/sessions/\(dayPath)/rollout-a.jsonl", [
        codexMeta("vscode"),
        codexUser("\n" + codexGood, days: 0.5),
        ["type": "event_msg", "timestamp": stamp(0.6), "payload": ["type": "user_message", "message": codexOld, "images": []]],
        ["type": "response_item", "timestamp": stamp(0.5), "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "<environment_context> ENV_MARKER"]]]],
        ["type": "response_item", "timestamp": stamp(0.5), "payload": ["type": "function_call_output", "output": "CODEX_TOOL_MARKER"]],
        ["type": "event_msg", "timestamp": stamp(0.5), "payload": ["type": "item_completed", "item": ["type": "CommandExecution", "aggregated_output": "CODEX_CMD_MARKER"]]],
        codexUser("<environment_context>CODEX_META_MARKER</environment_context>", days: 0.5)
    ])
    try write(".codex/sessions/\(dayPath)/rollout-b.jsonl", [codexMeta("exec"), codexUser("EXEC_MARKER 자동 프롬프트", days: 0.5)])
    try write(".codex/sessions/\(dayPath)/rollout-c.jsonl", [codexMeta(["subagent": ["thread_spawn": [:]]]), codexUser("SUBAGENT2_MARKER", days: 0.5)])

    let before = try snapshot(root)
    var progressCounts: [Int] = []
    let sample = try WorkHistoryCollector.collect(home: home, now: now, progress: { progressCounts.append($0) })
    try require(try snapshot(root) == before, "collection writes no file")
    let texts = sample.messages.map(\.text)
    let humanTurn = "typed in the desktop app TURN_HUMAN_OK"
    try require(Set(texts) == Set([good1, good2, good3, codexGood, codexOld, humanTurn]), "only the six typed messages pass collection: \(texts)")
    try require(texts.first == codexGood, "newest first (the Codex message 12 hours ago), leading newline trimmed")
    let joined = texts.joined(separator: "\n")
    for marker in ["TOOLOUT", "META", "COMMAND", "CAVEAT", "INTERRUPT", "PEER", "NOTIFY", "PASTE", "CRED", "EMAIL", "PHONE", "URL", "OLD",
                   "SUBAGENT", "STALEFILE", "ASSISTANT", "ENV", "CODEX_TOOL", "CODEX_CMD", "CODEX_META", "EXEC", "SUBAGENT2",
                   "SUMMARY", "VISIBLE", "QUEUE", "COMPANION", "TURNORIGIN", "PROMPTSRC", "SRCTOOL", "OVERSIZE"] {
        try require(!joined.contains(marker + "_MARKER") && !joined.contains("CREDMARKER"), "\(marker) line is not collected")
    }
    let dropped = sample.dropped
    try require(dropped[.toolOutput] == 2, "tool result and sourceToolUseID line counted as tool output: \(dropped)")
    try require(dropped[.summary] == 2, "isCompactSummary and isVisibleInTranscriptOnly counted as summary: \(dropped)")
    try require(dropped[.meta] == 7, "isMeta, wrappers, caveat, interrupt, queued, companion and Codex context counted as meta: \(dropped)")
    try require(dropped[.automated] == 6, "peer, task notification, turnOrigin, system prompt source, exec and subagent counted as automated: \(dropped)")
    try require(dropped[.oversized] == 1, "a 200 KB line is skipped as oversized, not parsed: \(dropped)")
    try require(dropped[.paste] == 1 && dropped[.credential] == 1 && dropped[.personal] == 3, "paste, credential, email/phone/query URL: \(dropped)")
    try require(dropped[.old] == 1 && dropped[.duplicate] == 1, "100-day message and repeated message: \(dropped)")
    try require(sample.stats.sessions == [.claude: 1, .codex: 1], "one Claude and one Codex session typed into: \(sample.stats.sessions)")
    try require(sample.stats.messages == [.claude: 4, .codex: 2], "message counts per tool")
    try require(sample.stats.projects == [WorkHistoryProjectCount(name: "alpha", count: 3), WorkHistoryProjectCount(name: "beta", count: 2)],
                "worktree folder maps to its repository, home folder is no project: \(sample.stats.projects)")
    try require(sample.stats.hours.reduce(0, +) == 6, "every kept message is in the hour histogram")
    try require(progressCounts.last == 6, "progress ends at the kept count")

    for phone in ["+1 415-555-2671", "+44 20 7946 0958", "+82 10-1234-5678", "415-555-2671", "415.555.2671", "415 555 2671",
                  "(415) 555-2671", "(415)555-2671", "010-1234-5678", "02-123-4567", "01012345678", "4155552671", "+14155552671"] {
        try require(WorkHistoryCollector.textRule("연락처는 \(phone) 이에요") == .personal, "phone \(phone) is dropped")
    }
    for attached in ["010-1234-5678이에요", "415-555-2671이에요", "+1 415-555-2671로 전화", "01012345678로", "4155552671번",
                     "(415)555-2671에", "02-123-4567로", "번호010-1234-5678"] {
        try require(WorkHistoryCollector.textRule(attached) == .personal, "phone with Hangul around it \(attached) is dropped")
    }
    for harmless in ["claude 2.1.286 으로 올려 줘", "날짜는 2026-10-08", "2026.10.08 배포", "port 8080 열어 줘", "PR #1234 봐 줘",
                     "+3 more lines", "build 20261008-1234", "v1.2.3-beta.4 태그", "123-45 범위", "+10000000 bytes", "+2026-10-08",
                     "+2026.10.08 기준", "2026-10-08이에요", "stamp 2026100812", "epoch 1696752000", "123456789 개", "+12345678 bytes"] {
        try require(WorkHistoryCollector.textRule(harmless) == nil, "\(harmless) is kept")
    }

    let capHome = root.appendingPathComponent("caps", isDirectory: true)
    let many = (0..<700).reversed().map { claudeUser("메시지 번호 \($0) 노치 작업 이야기", days: Double($0) / 1000) }
    try write("../caps/.claude/projects/p/many.jsonl", many)
    let capped = try WorkHistoryCollector.collect(home: capHome, now: now)
    try require(capped.messages.count == 600 && (capped.dropped[.overCap] ?? 0) >= 1, "600-message cap: \(capped.messages.count)")
    try require(capped.candidates < 610, "the file stops once the cap is full (looked at \(capped.candidates) of 700 lines)")
    try require(capped.messages.first?.text == "메시지 번호 0 노치 작업 이야기", "the cap keeps the newest")
    let longHome = root.appendingPathComponent("long", isDirectory: true)
    let longText = String(repeating: "가나다라마바사 ", count: 175)
    try write("../long/.claude/projects/p/long.jsonl", (0..<100).reversed().map { claudeUser("\($0) " + longText, days: Double($0) / 1000) })
    let long = try WorkHistoryCollector.collect(home: longHome, now: now)
    try require(long.characters <= WorkHistoryCollector.maxCharacters && long.characters > WorkHistoryCollector.maxCharacters - 1_500,
                "120,000-character cap: \(long.characters)")
    try require((long.dropped[.overCap] ?? 0) >= 1 && long.candidates < 100, "messages over the character cap are counted and the file stops")
    try require(long.messages.map(\.text) == (0..<long.messages.count).map { ("\($0) " + longText).trimmingCharacters(in: .whitespaces) }, "the character cap keeps the newest, in order: \(long.messages.prefix(2).map { $0.text.prefix(12) })")

    let boundaryHome = root.appendingPathComponent("boundary", isDirectory: true)
    var boundaryLines: [[String: Any]] = [claudeUser("가장 오래된 경계 메시지", days: 3)]
    for index in 0..<160 {
        boundaryLines.append(["type": "assistant", "timestamp": stamp(2.5), "message": ["content": [["type": "text", "text": String(repeating: "filler \(index) ", count: 1_000)]]]])
        if index == 80 { boundaryLines.append(oversized("OVERSIZE_MARKER", bytes: 300_000, days: 2.4)) }
        if index == 120 { boundaryLines.append(claudeUser("중간 경계 메시지", days: 2.2)) }
    }
    boundaryLines.append(claudeUser("가장 새로운 경계 메시지", days: 2))
    try write("../boundary/.claude/projects/p/boundary.jsonl", boundaryLines)
    let boundary = try WorkHistoryCollector.collect(home: boundaryHome, now: now)
    try require(boundary.messages.map(\.text) == ["가장 새로운 경계 메시지", "중간 경계 메시지", "가장 오래된 경계 메시지"],
                "messages across 1 MB boundaries read whole, newest first: \(boundary.messages.map(\.text))")
    try require(boundary.dropped[.oversized] == 1, "the 300 KB line is skipped as oversized")

    var asked = 0
    do {
        _ = try WorkHistoryCollector.collect(home: boundaryHome, now: now, isCancelled: { asked += 1; return asked >= 3 })
        throw CheckError.failed("cancel inside a file must stop the read")
    } catch is WorkHistoryCollector.Cancelled {
        try require(asked == 3, "cancelled on the second 1 MB read of the only file")
    }

    let target = root.appendingPathComponent("elsewhere", isDirectory: true)
    try write("../elsewhere/p/linked.jsonl", [claudeUser("LINKED_MARKER", days: 1)])
    let linkedRootHome = root.appendingPathComponent("linked-root", isDirectory: true)
    try FileManager.default.createDirectory(at: linkedRootHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: linkedRootHome.appendingPathComponent(".claude/projects"), withDestinationURL: target)
    try require(try WorkHistoryCollector.collect(home: linkedRootHome, now: now).messages.isEmpty, "a symlinked ~/.claude/projects is not read")
    let linkedDotHome = root.appendingPathComponent("linked-dot", isDirectory: true)
    try FileManager.default.createDirectory(at: linkedDotHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("dot-target/projects"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("dot-target/projects/p"), withDestinationURL: target.appendingPathComponent("p"))
    try FileManager.default.createSymbolicLink(at: linkedDotHome.appendingPathComponent(".claude"), withDestinationURL: root.appendingPathComponent("dot-target"))
    try require(try WorkHistoryCollector.collect(home: linkedDotHome, now: now).messages.isEmpty, "a symlinked ~/.claude is not read")
    let innerHome = root.appendingPathComponent("inner", isDirectory: true)
    try write("../inner/.claude/projects/real/own.jsonl", [claudeUser("own message", days: 1)])
    try FileManager.default.createSymbolicLink(at: innerHome.appendingPathComponent(".claude/projects/linked-dir"), withDestinationURL: target.appendingPathComponent("p"))
    try FileManager.default.createSymbolicLink(at: innerHome.appendingPathComponent(".claude/projects/real/linked.jsonl"),
                                               withDestinationURL: target.appendingPathComponent("p/linked.jsonl"))
    let inner = try WorkHistoryCollector.collect(home: innerHome, now: now)
    try require(inner.messages.map(\.text) == ["own message"], "symlinked folders and files inside are skipped: \(inner.messages.map(\.text))")

    let parts = WorkHistorySummarizer.parts(long.messages)
    try require(parts.count <= 15 && parts.allSatisfy { $0.count <= 8_000 } && parts.count >= 15, "parts within limits: \(parts.count)")

    let goodJSON = #"""
    {"facts": [
      {"text": "나는 Swift로 macOS 노치 앱을 만든다", "category": "role", "confidence": 0.9, "otherPerson": false},
      {"text": "답은 짧게 결론부터 듣고 싶다", "category": "answers", "confidence": 1.4},
      {"text": "나는 주식 투자를 자주 한다", "category": "style", "confidence": 0.7},
      {"text": "작업 키는 OPENAI_API_KEY=sk-\#("")proj-abcdefghijklmnop 이다", "category": "stack", "confidence": 0.6},
      {"text": "아내와 매일 저녁 일정을 상의한다", "category": "style", "confidence": 0.6},
      {"text": "김민수님이 내 코드를 리뷰한다", "category": "style", "confidence": 0.6},
      {"text": "민지가 디자인을 맡는다", "category": "style", "confidence": 0.6, "otherPerson": true},
      {"text": "테스트를 먼저 돌려 보라고 자주 말한다", "category": "corrections", "confidence": 0.8},
      {"text": "모르는 분류", "category": "weird", "confidence": "0.3"}
    ], "style": "결론부터 짧게 말해 주세요. 테스트 결과를 꼭 붙여 주세요. 연락은 전화로 주세요."}
    """#
    let calls = Locked<[(String, String)]>([])
    let goodWriter: ThoughtOrganizer.Writer = { system, input in
        calls.mutate { $0.append((system, input)) }
        return goodJSON
    }
    let small = WorkHistorySample(messages: sample.messages, stats: sample.stats, dropped: [:], candidates: 5)
    guard case .success(let profile) = await WorkHistorySummarizer.summarize(small, writer: goodWriter, timeout: .seconds(5)) else {
        throw CheckError.failed("summarizer with good JSON failed")
    }
    let factTexts = profile.facts.map(\.text)
    try require(calls.value.count == 1, "one part, no merge call: \(calls.value.count)")
    try require(calls.value[0].1.contains(good1) && !calls.value[0].1.contains("MARKER"), "only kept messages are sent")
    try require(factTexts.contains("나는 Swift로 macOS 노치 앱을 만든다") && factTexts.contains("테스트를 먼저 돌려 보라고 자주 말한다"), "plain facts kept")
    for bad in ["주식", "OPENAI_API_KEY", "아내", "김민수님", "민지"] {
        try require(!factTexts.contains { $0.contains(bad) }, "guard drops \(bad)")
    }
    try require(profile.guarded == 5, "five facts guarded: \(profile.guarded)")
    try require(profile.facts.first { $0.text.hasPrefix("답은") }?.confidence == 1, "confidence clamped")
    try require(profile.facts.first { $0.text == "모르는 분류" }?.category == .style, "unknown category becomes style")
    try require(profile.style == "결론부터 짧게 말해 주세요. 테스트 결과를 꼭 붙여 주세요.", "style note cut before the sensitive sentence: \(profile.style ?? "nil")")
    let local = profile.facts.filter { $0.category == .records }.map(\.text)
    try require(local.contains("요즘 주로 작업하는 프로젝트: alpha, beta"), "local project fact: \(local)")
    try require(local.contains { $0.contains("Claude Code") && $0.contains("Codex") }, "local tool mix fact: \(local)")
    try require(!local.contains { $0.contains("시~") }, "no hour band below 20 messages")
    let hourStats: WorkHistoryStats = { var stats = WorkHistoryStats(); stats.hours[22] = 15; stats.hours[1] = 10; stats.hours[12] = 1; return stats }()
    try require(WorkHistorySummarizer.localFacts(hourStats, korean: true).contains { $0.text.hasPrefix("주로 20시~2시") || $0.text.hasPrefix("주로 21시~3시") || $0.text.hasPrefix("주로 22시~4시") },
                "busiest six-hour band spans midnight")

    calls.mutate { $0 = [] }
    let mixed: ThoughtOrganizer.Writer = { system, input in
        calls.mutate { $0.append((system, input)) }
        if system == WorkHistorySummarizer.repairSystem { return input.contains("REPAIRABLE") ? goodJSON : "still garbage" }
        if system.hasPrefix("아래는 같은 사람") {
            return #"{"facts": [{"text": "나는 Swift 앱을 만든다", "category": "role", "confidence": 0.9}, {"text": "내 연봉은 높다", "category": "style", "confidence": 0.5}], "style": "짧게 답해 주세요."}"#
        }
        if input.contains("번째") && input.contains("(전체 3부분 중 1번째") { return "REPAIRABLE broken {" }
        if input.contains("(전체 3부분 중 2번째") { return "garbage" }
        return goodJSON
    }
    let threeMessages = (0..<6).map { WorkHistoryMessage(text: "\($0) " + String(repeating: "노치 작업 ", count: 60), date: now, tool: .claude, project: nil) }
    let three = WorkHistorySample(messages: threeMessages, stats: WorkHistoryStats(), dropped: [:], candidates: 6)
    guard case .success(let merged) = await WorkHistorySummarizer.summarize(three, writer: mixed, limit: 800, timeout: .seconds(5)) else {
        throw CheckError.failed("summarizer with mixed parts failed")
    }
    try require(WorkHistorySummarizer.parts(three.messages, limit: 800).count == 3, "three parts at an 800-character limit")
    try require(merged.partsUsed == 2 && merged.partsSkipped == 1, "repaired part used, garbage part skipped: \(merged.partsUsed)/\(merged.partsSkipped)")
    let repairCalls = calls.value.filter { $0.0 == WorkHistorySummarizer.repairSystem }.count
    try require(repairCalls == 2, "exactly one repair per broken part: \(repairCalls)")
    let mergeInput = calls.value.first { $0.0.hasPrefix("아래는 같은 사람") }?.1 ?? ""
    try require(!mergeInput.isEmpty && !mergeInput.contains("주식") && !mergeInput.contains("아내"), "merge sees only guarded facts")
    try require(merged.facts.map(\.text) == ["나는 Swift 앱을 만든다"] && merged.style == "짧게 답해 주세요.", "merge output guarded (연봉 dropped)")
    let garbage: ThoughtOrganizer.Writer = { _, _ in "not json at all" }
    if case .success = await WorkHistorySummarizer.summarize(small, writer: garbage, timeout: .seconds(5)) {
        throw CheckError.failed("all parts garbage must fail")
    }
    let manyFacts = "{\"facts\": [" + (0..<30).map { "{\"text\": \"사실 \($0)번은 노치 작업\", \"category\": \"role\", \"confidence\": \(Double($0) / 30)}" }.joined(separator: ",") + "], \"style\": \"\"}"
    guard case .success(let capProfile) = await WorkHistorySummarizer.summarize(
        WorkHistorySample(messages: sample.messages, stats: WorkHistoryStats(), dropped: [:], candidates: 5),
        writer: { _, _ in manyFacts }, timeout: .seconds(5)) else { throw CheckError.failed("cap profile failed") }
    try require(capProfile.facts.count == 20 && capProfile.facts.first?.text == "사실 29번은 노치 작업", "at most 20 facts, most confident first")
    try require(LearnedFactGuard.reject("짧은 답을 좋아한다") == nil && LearnedFactGuard.reject("@friend 와 일한다") == "person"
                && LearnedFactGuard.reject("my wife reviews my plans") == "person" && LearnedFactGuard.reject("형식을 맞춘다") == nil,
                "person guard: handles and relations, not 형식")

    let parent = ["PATH": "/usr/bin:/bin", "HOME": "/Users/friend", "LC_ALL": "ko_KR.UTF-8", "LANG": "ko_KR.UTF-8",
                  "CLAUDE_CONFIG_DIR": "/Users/friend/.claude", "CODEX_HOME": "/Users/friend/.codex",
                  "OTEL_LOG_RAW_API_BODIES": "1", "OTEL_EXPORTER_OTLP_ENDPOINT": "http://collector", "OTEL_LOGS_EXPORTER": "otlp",
                  "CLAUDE_CODE_ENABLE_TELEMETRY": "1", "DEBUG": "*", "ANTHROPIC_LOG": "debug", "RUST_LOG": "trace",
                  "CODEX_LOG_LEVEL": "trace", "CODEX_TRACE": "1", "NODE_DEBUG": "http", "ANTHROPIC_API_KEY": "x", "CLAUDECODE": "1"]
    for tool in [SealedEnvironment.Tool.claude, .codex] {
        let sealed = SealedEnvironment.build(parent, for: tool)
        try require(sealed["PATH"] == "/usr/bin:/bin" && sealed["HOME"] == "/Users/friend" && sealed["LC_ALL"] == "ko_KR.UTF-8",
                    "PATH, HOME and locale pass")
        for key in ["OTEL_LOG_RAW_API_BODIES", "OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_LOGS_EXPORTER", "DEBUG", "ANTHROPIC_LOG", "RUST_LOG",
                    "CODEX_LOG_LEVEL", "CODEX_TRACE", "NODE_DEBUG", "ANTHROPIC_API_KEY", "CLAUDECODE"] {
            try require(sealed[key] == nil, "\(key) does not reach the \(tool) summarizer")
        }
        try require(sealed["CLAUDE_CODE_ENABLE_TELEMETRY"] == "0" && sealed["OTEL_SDK_DISABLED"] == "true" && sealed["DISABLE_TELEMETRY"] == "1",
                    "telemetry switched off for \(tool)")
    }
    try require(SealedEnvironment.build(parent, for: .claude)["CLAUDE_CONFIG_DIR"] != nil && SealedEnvironment.build(parent, for: .codex)["CODEX_HOME"] != nil,
                "each CLI keeps the folder that holds its login")
    setenv("OTEL_LOG_RAW_API_BODIES", "1", 1)
    setenv("RUST_LOG", "trace", 1)
    defer { unsetenv("OTEL_LOG_RAW_API_BODIES"); unsetenv("RUST_LOG") }
    var childLines: [String] = []
    for try await line in ClaudeConversation.lines(executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: [], input: "",
                                                   directory: root, timeout: 10, log: ProcessLog(directory: root.appendingPathComponent("envlog"), name: "env"),
                                                   environment: SealedEnvironment.build(for: .claude)) {
        childLines.append(line)
    }
    try require(!childLines.isEmpty && !childLines.contains { $0.hasPrefix("OTEL_LOG_RAW_API_BODIES=") || $0.hasPrefix("RUST_LOG=") }
                && childLines.contains("CLAUDE_CODE_ENABLE_TELEMETRY=0"), "the Claude child process sees the sealed environment")
    let dump = root.appendingPathComponent("codex-env.txt")
    let fakeCodex = root.appendingPathComponent("fake-codex.sh")
    try "#!/bin/sh\nenv > '\(dump.path)'\necho \"ARGS $*\" >> '\(dump.path)'\nexit 1\n".write(to: fakeCodex, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCodex.path)
    let fakeWriter = AgentBrief.lunaWriter(executable: fakeCodex, logDirectory: root.appendingPathComponent("envlog"),
                                           environment: SealedEnvironment.build(for: .codex), extraConfig: SealedEnvironment.codexConfig)
    _ = try? await fakeWriter("system", "input", [])
    let dumped = (try? String(contentsOf: dump, encoding: .utf8)) ?? ""
    try require(!dumped.isEmpty && !dumped.contains("OTEL_LOG_RAW_API_BODIES=") && !dumped.contains("RUST_LOG="),
                "the Codex child process sees the sealed environment")
    try require(SealedEnvironment.codexConfig.allSatisfy { dumped.contains($0) }, "the Codex child gets the no-logging settings")

    let support = root.appendingPathComponent("support", isDirectory: true)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try Data(#"{"version":0,"facts":[]}"#.utf8).write(to: support.appendingPathComponent("memory.json"))
    let memory = ConversationMemory(directory: support)
    let remember: WorkHistoryLearnSession.Remember = { try await memory.remember($0) }
    let collected = Locked(0)
    let sent = Locked(0)
    let collect: WorkHistoryLearnSession.Collect = { progress in
        collected.mutate { $0 += 1 }
        let result = try WorkHistoryCollector.collect(home: home, now: now)
        progress(result.messages.count)
        return result
    }
    let counting: ThoughtOrganizer.Writer = { _, _ in sent.mutate { $0 += 1 }; return goodJSON }
    let baseline = try snapshot(root)

    let skipped = await WorkHistoryLearnSession(engineName: "Anthropic Claude", collect: collect, writer: counting, remember: remember)
    await MainActor.run { skipped.skip() }
    try require(skipped.phase == .skipped && collected.value == 0 && sent.value == 0, "skip reads and sends nothing")

    let session = await WorkHistoryLearnSession(engineName: "Anthropic Claude", collect: collect, writer: counting, remember: remember)
    try require(collected.value == 0 && sent.value == 0, "nothing read or sent before 시작")
    await MainActor.run { session.start() }
    try await waitFor { session.phase == .review }
    let startsUnchecked = await MainActor.run { session.selected.isEmpty && !session.styleSelected }
    try require(startsUnchecked, "every candidate starts unchecked")
    try require(try snapshot(root) == baseline, "nothing stored before 고른 것 저장")
    let chosen = await MainActor.run { () -> [String] in
        let picks = session.facts.filter { $0.category == .role || $0.category == .records }.prefix(2)
        picks.forEach { session.toggle($0.id) }
        session.styleSelected = true
        return picks.map(\.text)
    }
    try require(chosen.count == 2, "two facts picked")
    await session.save()
    guard case .saved(let report) = session.phase else { throw CheckError.failed("save did not finish") }
    try require(report.stored == 3 && report.skipped == 0, "two facts and the style note stored: \(report)")
    let stored = await memory.snapshot().facts.map(\.text)
    try require(Set(stored) == Set(chosen + ["나와 일하는 법: 결론부터 짧게 말해 주세요. 테스트 결과를 꼭 붙여 주세요."]),
                "only checked items stored: \(stored)")
    let afterSave = try snapshot(root)
    try require(afterSave.keys == baseline.keys && afterSave.filter { baseline[$0.key] != $0.value }.keys.map { $0.hasSuffix("/memory.json") } == [true],
                "memory.json is the only file written")
    try require(session.facts.isEmpty, "candidates dropped after save")

    let selectAll = await WorkHistoryLearnSession(engineName: "OpenAI Codex", collect: collect, writer: counting, remember: remember)
    await MainActor.run { selectAll.start() }
    try await waitFor { selectAll.phase == .review }
    await MainActor.run { selectAll.selectAll() }
    try require(selectAll.allSelected && (selectAll.chosenTexts.count) == (selectAll.facts.count) + 1, "모두 선택 picks every fact and the note")
    await MainActor.run { selectAll.cancel() }
    try require(selectAll.phase == .cancelled && selectAll.chosenTexts.isEmpty, "cancel at review drops everything")
    try require(try snapshot(root) == afterSave, "cancel at review stores nothing")

    let gate = AsyncGate()
    let slow: ThoughtOrganizer.Writer = { _, _ in await gate.wait(); return goodJSON }
    let cancelled = await WorkHistoryLearnSession(engineName: "Anthropic Claude", collect: collect, writer: slow, remember: remember)
    await MainActor.run { cancelled.start() }
    try await waitFor { if case .summarizing = cancelled.phase { return true } else { return false } }
    await MainActor.run { cancelled.cancel() }
    await gate.open()
    try await Task.sleep(for: .milliseconds(300))
    try require(cancelled.phase == .cancelled && cancelled.facts.isEmpty, "cancel while summarizing ends with nothing held")
    try require(try snapshot(root) == afterSave, "cancel while summarizing stores nothing")

    let saveGate = AsyncGate()
    let rememberCalls = Locked(0)
    let gatedRemember: WorkHistoryLearnSession.Remember = { text in
        let call = rememberCalls.mutate { $0 += 1; return $0 }
        if call == 2 { await saveGate.wait() }
        return try await memory.remember(text)
    }
    let interrupted = WorkHistoryLearnSession(engineName: "Anthropic Claude", collect: collect, writer: counting, remember: gatedRemember)
    interrupted.start()
    try await waitFor { interrupted.phase == .review }
    let picks = interrupted.facts.filter { $0.category != .records }.prefix(3)
    try require(picks.count == 3, "three facts to save")
    picks.forEach { interrupted.toggle($0.id) }
    let beforeInterrupted = await memory.snapshot().facts.count
    let saving = Task { await interrupted.save() }
    try await waitFor { rememberCalls.value == 2 }
    interrupted.cancel()
    await saveGate.open()
    await saving.value
    try require(interrupted.phase == .cancelled, "cancel during save is not overwritten by saved: \(interrupted.phase)")
    try require(interrupted.partialReport?.stored == 2 && rememberCalls.value == 2, "two stored before the cancel took effect, the third never sent")
    try require(await memory.snapshot().facts.count == beforeInterrupted + 2, "memory holds exactly the two stored before cancel")

    let none = await WorkHistoryLearnSession(engineName: nil, collect: collect, writer: nil, remember: remember)
    try require(!none.canStart, "no engine, no start")

    DarvisProfile.setGuestForTesting(false)
    try require(WorkHistoryLearnSession.isAvailable, "every new-user build offers 작업 기록 learning")
    DarvisProfile.setGuestForTesting(true)
    try require(WorkHistoryLearnSession.isAvailable, "guest build offers it")
    try await guestProfileDocumentCheck()
    print("GUEST_LEARN_CHECK_OK")
}

func guestLearnProbe() throws {
    let start = Date()
    let sample = try WorkHistoryCollector.collect(home: FileManager.default.homeDirectoryForCurrentUser)
    let seconds = Date().timeIntervalSince(start)
    let total = sample.candidates
    print("candidates=\(total) kept=\(sample.messages.count) characters=\(sample.characters) seconds=\(String(format: "%.1f", seconds))")
    for drop in WorkHistoryDrop.allCases {
        let count = sample.dropped[drop] ?? 0
        print("dropped.\(drop.rawValue)=\(count) (\(total > 0 ? String(format: "%.1f", Double(count) / Double(total) * 100) : "0")%)")
    }
    print("sessions claude=\(sample.stats.sessions[.claude] ?? 0) codex=\(sample.stats.sessions[.codex] ?? 0) projects=\(sample.stats.projects.count)")
    print("parts=\(WorkHistorySummarizer.parts(sample.messages).count) korean=\(WorkHistorySummarizer.korean(sample.messages))")
}

func guestLearnLive(engine: String) async throws {
    let fake = [
        "Swift로 macOS 노치 앱 만들고 있어. 답은 짧게 결론부터 말해줘", "테스트 먼저 돌리고 결과만 알려줘", "왜 또 설명이 길어? 세 줄로 줄여",
        "SwiftUI 뷰 하나 더 만들어 줘", "빌드 깨졌어. 로그 보고 고쳐 줘", "커밋 메시지는 영어로, 본문은 짧게", "PR 올리기 전에 리뷰 한 번 받자",
        "디자인은 어두운 테마로 맞춰 줘", "한국어로 답해 줘", "이 함수 이름 더 짧게"
    ].enumerated().map { WorkHistoryMessage(text: $0.element, date: Date().addingTimeInterval(-Double($0.offset) * 3600), tool: .claude, project: "notch") }
    let sample = WorkHistorySample(messages: fake, stats: WorkHistoryStats(), dropped: [:], candidates: fake.count)
    let support = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-guest-learn-live-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: support) }
    let writer: ThoughtOrganizer.Writer
    if engine == "codex" {
        guard let codex = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex", "/opt/homebrew/bin/codex"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw CheckError.failed("codex not found") }
        let inner = AgentBrief.lunaWriter(executable: URL(fileURLWithPath: codex), logDirectory: support, effort: "low",
                                          environment: SealedEnvironment.build(for: .codex), extraConfig: SealedEnvironment.codexConfig)
        writer = { try await inner($0, $1, []) }
    } else {
        let claude = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude")
        let inner = AgentBrief.claudeWriter(executable: claude, directory: support.appendingPathComponent("run"),
                                            log: ProcessLog(directory: support, name: "live"), timeout: 200,
                                            environment: SealedEnvironment.build(for: .claude))
        writer = { try await inner($0, $1, []) }
    }
    let start = Date()
    switch await WorkHistorySummarizer.summarize(sample, writer: writer) {
    case .success(let profile):
        let categories = Dictionary(grouping: profile.facts, by: \.category).mapValues(\.count)
        print("LIVE_OK engine=\(engine) facts=\(profile.facts.count) categories=\(categories.map { "\($0.key.rawValue):\($0.value)" }.sorted()) style=\(profile.style.map { "\($0.count) chars" } ?? "none") parts=\(profile.partsUsed)/\(profile.partsUsed + profile.partsSkipped) guarded=\(profile.guarded) seconds=\(Int(Date().timeIntervalSince(start)))")
    case .failure(let failure):
        print("LIVE_FAILED engine=\(engine) \(failure.message)")
    }
}

private func snapshot(_ root: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return [:] }
    for case let url as URL in enumerator {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
        guard values.isDirectory != true else { continue }
        result[url.path] = "\(values.fileSize ?? -1)@\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }
    return result
}

private func waitFor(_ condition: () async -> Bool) async throws {
    for _ in 0..<200 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(50))
    }
    throw CheckError.failed("timed out waiting")
}

private actor AsyncGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
