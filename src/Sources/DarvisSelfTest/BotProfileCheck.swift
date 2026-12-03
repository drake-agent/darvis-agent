import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func botProfileCheck() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bots-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var custom = BotProfile(name: "시장 조사", role: .research, responsibility: "자료 조사", completionCriteria: "출처 확인", forbiddenActions: "구매", pinned: true)
    let parent = UUID()
    do {
        let store = try SwarmStore(directory: directory)
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        try require(jobs.botCatalog == BotCatalog(), "old manifest defaults to stable built-ins")
        try jobs.saveBotProfile(custom)
        let named = jobs.add(text: "시장 조사에게 자료 조사")
        try require(named.botAssignment?.botID == custom.id && named.botAssignment?.selectionReason == "이름으로 지정", "named request retains the same bot identity")
        jobs.markCancelled(named.id)
        let duplicate = BotProfile(name: custom.name, role: .coding)
        try jobs.saveBotProfile(duplicate)
        try require(jobs.add(text: "@시장 조사 자료 조사").state == .failed, "ambiguous names never silently select a bot")
        try require(jobs.add(text: "@없는봇 자료 조사").state == .failed, "unknown explicit name never falls back to the default")
        let scopedCoder = BotProfile(name: "프로젝트 담당", role: .coding, defaultWorkspace: "/tmp/bot-project")
        try jobs.saveBotProfile(scopedCoder)
        let scopedJob = jobs.add(text: "수정", botID: scopedCoder.id)
        try require(scopedJob.codingFolder == "/tmp/bot-project", "profile workspace supplies the default coding folder")
        jobs.markCancelled(scopedJob.id)
        let first = jobs.add(text: "자료 조사", botID: custom.id)
        try require(first.botAssignment?.botID == custom.id && first.lane == .research, "explicit bot identity routes")
        custom.name = "이름 변경"
        try jobs.saveBotProfile(custom)
        try jobs.setDefaultBot(custom.id)
        try require(jobs.job(first.id)?.botAssignment?.displayName == "시장 조사", "rename preserves admitted snapshot")
        let prompt = DarvisViewModel.botPrompt(for: jobs.job(first.id)!, text: "추가 요청")
        try require(prompt.contains("시장 조사") && !prompt.contains("이름 변경") && prompt.contains("권한이나 승인을 부여하지 않습니다"), "dispatch prompt uses frozen untrusted profile snapshot")
        try require(jobs.add(text: "자료 조사").botAssignment?.botID == custom.id, "default applies to new work")
        let override = jobs.add(text: "수정", destination: .coding)
        try require(override.botAssignment?.role == .coding && override.lane == .coding && override.botAssignment?.selectionReason == "전문가 지정으로 선택", "destination override selects matching specialist despite custom default")
        try jobs.setDefaultBot(BotCatalog.darvisID)
        custom.hidden = true
        try jobs.saveBotProfile(custom)
        let refused = jobs.add(text: "자료 조사", botID: custom.id)
        try require(refused.state == .failed && jobs.handoff(for: refused.id) == nil && jobs.job(first.id) != nil, "hidden bot refuses dispatch without deleting jobs")
        custom.hidden = false
        custom.defaultWorkspace = "/tmp/bot-scope"
        try jobs.saveBotProfile(custom)
        try require(jobs.add(text: "자료 조사", codingFolder: "/tmp/other", botID: custom.id).state == .failed, "explicit workspace mismatch fails")
        try jobs.setDefaultBot(custom.id)
        try require(jobs.add(text: "자료 조사", codingFolder: "/tmp/other").state == .failed, "automatic workspace mismatch fails")
        try jobs.setDefaultBot(BotCatalog.darvisID)
        jobs.bind(id: first.id, taskID: parent, requestID: UUID())
        let record = TaskRecord(id: parent, kind: .conversation, title: "조사", prompt: "자료", target: "Darvis", status: .completed, result: "private context")
        _ = jobs.apply(record)
        let other = jobs.add(text: "자료 조사", botID: BotCatalog.researchID)
        try require(jobs.startPlan(for: other.id) == .freshResearch, "research context does not cross bot identity")
        let same = jobs.add(text: "자료 조사", codingFolder: "/tmp/bot-scope", botID: custom.id)
        try require(jobs.startPlan(for: same.id) == .followUpResearch(parent), "same identity retains research context")
        let before = jobs.botCatalog
        store.beforeWrite = { if $0 == .manifest { throw SwarmStore.Failure.write } }
        do { try jobs.saveBotProfile(BotProfile(name: "phantom")); throw CheckError.failed("write accepted") }
        catch SwarmStore.Failure.write {}
        try require(jobs.botCatalog == before, "failed write does not project phantom profile")
        let missing = jobs.add(text: "자료 조사", botID: UUID())
        try require(missing.state == .failed && jobs.handoff(for: missing.id) == nil, "missing identity cannot dispatch")
    }
    do {
        let store = try SwarmStore(directory: directory)
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        try require(jobs.botCatalog.profile(id: custom.id) == custom, "restart preserves identity and every profile field")
        let other = jobs.add(text: "자료 조사", botID: BotCatalog.researchID)
        try require(jobs.startPlan(for: other.id) == .freshResearch && jobs.swarm.research.contextBotID == custom.id, "restart preserves context identity isolation")
        var changed = custom
        changed.name = "저장된 이름"
        store.beforeWrite = { if $0 == .directorySync { throw SwarmStore.Failure.write } }
        do { try jobs.saveBotProfile(changed); throw CheckError.failed("degraded write accepted") }
        catch SwarmStore.Failure.write {}
        try require(jobs.botCatalog.profile(id: custom.id) == changed && jobs.persistenceError != nil && jobs.handoff(for: other.id) == nil, "degraded commit projects saved catalog and blocks dispatch")
    }
    let legacy = CallJob(id: "legacy", state: .queued, kind: "conversation", text: "자료", usesScreen: false, steerable: true)
    let jobs = CallJobRegistry()
    let automatic = BotProfile(name: "자유 담당", role: .automatic)
    try jobs.saveBotProfile(automatic)
    let selection = CallJobSelection(catalog: jobs.botCatalog, botID: automatic.id, codingFolder: nil)
    let draft = try selection.prepare("테스트 코드를 수정해 줘", addressedText: "서울 날씨 알려줘")
    let admitted = try jobs.add(draft: draft)
    try require(draft.assignment.lane == .research && admitted.lane == .research && admitted.botAssignment == draft.assignment,
                "rewritten body cannot change an automatic bot's prepared lane or selection reason")
    var hidden = automatic; hidden.hidden = true
    try jobs.saveBotProfile(hidden)
    do {
        _ = try jobs.add(draft: draft)
        throw CheckError.failed("registry admitted a hidden prepared bot")
    } catch BotProfileError.hiddenBot {}
    try require(jobs.jobs.count == 1, "registry rejects stale drafts before creating another job")
    let bytes = try JSONEncoder().encode(legacy)
    let decoded = try JSONDecoder().decode(CallJob.self, from: bytes)
    try require(decoded.botAssignment == nil, "legacy job without assignment decodes")
    try require(DarvisViewModel.botPrompt(for: decoded, text: "원래 요청") == "원래 요청", "legacy prompt remains unchanged")
    try await legacyTaskRecordCheck()
    try botPromptFastPathCheck()
    try botPreambleMustKeepCheck()
    try await fastCommandBotRulesCheck()
    try await botContextStoreCheck()
    print("bot profiles: PASS")
}

@MainActor
private func botPromptFastPathCheck() throws {
    let jobs = CallJobRegistry()
    let weather = jobs.add(text: "서울 날씨 어때?", botID: BotCatalog.researchID)
    try require(weather.botAssignment?.botID == BotCatalog.researchID, "built-in research bot assigned")
    let weatherPrompt = DarvisViewModel.botPrompt(for: weather, text: weather.text)
    try require(weatherPrompt == "서울 날씨 어때?" && Weather.question(weatherPrompt) != nil,
                "an untouched built-in profile sends the words unchanged, so the weather answer still runs")
    let written = BotProfile(name: "음악 담당", role: .research, responsibility: "음악 틀기")
    try jobs.saveBotProfile(written)
    let music = jobs.add(text: "다음 곡", botID: written.id)
    let musicPrompt = DarvisViewModel.botPrompt(for: music, text: music.text)
    try require(FastIntent.match("다음 곡") != nil && musicPrompt == "다음 곡" && FastIntent.match(musicPrompt) != nil,
                "a fast command goes out as the words alone even with a written profile")
    let research = DarvisViewModel.botPrompt(for: music, text: "자료 찾아 줘")
    try require(research.hasPrefix(music.botAssignment!.promptContext) && research.hasSuffix("자료 찾아 줘"),
                "other words keep the written profile preamble")
    var long = BotProfile(name: "긴 담당", role: .research, responsibility: String(repeating: "자료를 조사하고 출처를 확인한다. ", count: 60),
                          completionCriteria: "출처 링크를 3개 포함한다.", forbiddenActions: "추측을 사실처럼 쓰지 않는다.")
    try long.validate()
    try jobs.saveBotProfile(long)
    let short = jobs.add(text: "자료 찾아 줘", botID: long.id)
    let shortPrompt = DarvisViewModel.botPrompt(for: short, text: short.text)
    try require(shortPrompt.utf8.count <= LocalConversation.maximumPromptBytes && shortPrompt.hasSuffix("자료 찾아 줘"),
                "a long saved profile still leaves a short request under the host's prompt limit (\(shortPrompt.utf8.count) bytes)")
    let shortLines = shortPrompt.components(separatedBy: "\n")
    try require(shortLines.contains("완료 기준: 출처 링크를 3개 포함한다.") && shortLines.contains("금지 행동: 추측을 사실처럼 쓰지 않는다."),
                "a long saved 담당 keeps 완료 기준 and 금지 행동 in the request")
}

@MainActor
private func botPreambleMustKeepCheck() throws {
    let jobs = CallJobRegistry()
    let market = BotProfile(name: "시장 조사", role: .research, responsibility: String(repeating: "자료를 조사하고 출처를 확인한다. ", count: 24),
                            completionCriteria: "출처 링크를 3개 포함한다.", forbiddenActions: "추측을 사실처럼 쓰지 않는다.")
    try jobs.saveBotProfile(market)
    let job = jobs.add(text: "자료 찾아 줘", botID: market.id)
    let prompt = DarvisViewModel.botPrompt(for: job, text: job.text)
    let lines = prompt.components(separatedBy: "\n")
    try require(lines.contains("완료 기준: 출처 링크를 3개 포함한다."), "R3: 완료 기준 line is sent whole")
    try require(lines.contains("금지 행동: 추측을 사실처럼 쓰지 않는다."), "R3: 금지 행동 line is sent whole")
    try require(lines.contains { $0.hasPrefix("작업 범위: ") }, "R3: 작업 범위 line is sent")
    try require(prompt.hasSuffix("자료 찾아 줘") && prompt.utf8.count <= LocalConversation.maximumPromptBytes,
                "R3: the request ends with the words and stays under the host limit (\(prompt.utf8.count) bytes)")
    print("PASS: R3 long 담당 keeps 완료 기준 and 금지 행동")
    let over = BotProfile(name: "긴 규칙", role: .research, completionCriteria: String(repeating: "출처 링크를 3개 포함한다. ", count: 40),
                          forbiddenActions: String(repeating: "추측을 사실처럼 쓰지 않는다. ", count: 40))
    let before = jobs.botCatalog
    var refused = false
    do { try jobs.saveBotProfile(over) } catch { refused = true }
    try require(refused, "R3: a profile whose 완료 기준 and 금지 행동 cannot fit is refused at save")
    try require(jobs.botCatalog == before, "R3: a refused save leaves the catalog unchanged")
    print("PASS: R3 over-budget profile refused at save")
}

private func legacyTaskRecordCheck() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bots-legacy-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("tasks.json")
    let old: TaskRecord
    do {
        let store = try TaskStore(directory: directory)
        old = try await store.submit(TaskRequest(kind: .conversation, prompt: "예전 요청", target: "Darvis"))
    }
    try require(!(try String(contentsOf: file, encoding: .utf8)).contains("botReference"), "a record with no bot writes no botReference key")
    let store = try TaskStore(directory: directory)
    let reopened = await store.get(old.id)
    try require(reopened != nil && reopened?.botReference == nil && reopened?.prompt == old.prompt, "legacy record reopens as no bot")
    _ = try await store.submit(TaskRequest(kind: .conversation, prompt: "다른 요청", target: "Darvis"))
    try require(!(try String(contentsOf: file, encoding: .utf8)).contains("botReference"), "an unrelated write adds no botReference key")
    print("PASS: legacy tasks.json reopens and stays without botReference")
}

private actor ModelTexts {
    var texts: [String] = []
    var executed = 0
    func add(_ text: String) { texts.append(text) }
    func ran() { executed += 1 }
}

@MainActor
private func fastCommandBotRulesCheck() async throws {
    let jobs = CallJobRegistry()
    let bot = BotProfile(name: "음악 담당", role: .research, responsibility: "음악 틀기",
                         completionCriteria: "재생한 곡 이름을 말한다.", forbiddenActions: "결제하지 않는다.")
    try jobs.saveBotProfile(bot)
    let criteria = "완료 기준: 재생한 곡 이름을 말한다.", forbidden = "금지 행동: 결제하지 않는다."
    func conversation(_ outcome: FastIntentOutcome, _ seen: ModelTexts) -> LocalConversation {
        LocalConversation(responder: { prompt, _, _, _ in await seen.add(prompt); return "모델 답" },
                          weather: { _ in throw DarvisError.invalidRequest },
                          fastIntents: FastIntentRunner(execute: { _, _ in await seen.ran(); return outcome }))
    }
    func reply(_ conversation: LocalConversation, _ request: TaskRequest, decisionPending: Bool = false) async throws -> String {
        try await ConversationTurn.$decisionPending.withValue(decisionPending) {
            try await ConversationTurn.$botContext.withValue(request.botContext) {
                try await conversation.reply(to: request.prompt, context: [])
            }
        }
    }

    let job = jobs.add(text: "다음 곡", botID: bot.id)
    let request = DarvisViewModel.conversationRequest(for: job, text: job.text, requestID: UUID(), namespace: jobs.namespace)
    try require(request.prompt == "다음 곡", "A1: the fast command's words go out alone")
    let context = request.botContext ?? ""
    let contextLines = context.components(separatedBy: "\n")
    try require(contextLines.contains(criteria) && contextLines.contains(forbidden)
                && context.utf8.count <= BotAssignment.promptContextBytes,
                "A1: the request carries the bot's rules beside the words (\(context.utf8.count) bytes)")
    print("PASS: A1 app request carries the bot context beside the fast command")

    let failed = ModelTexts()
    _ = try await reply(conversation(.failed("재생 중인 앱이 없어요."), failed), request)
    let failedTexts = await failed.texts
    let failedLines = failedTexts.first?.components(separatedBy: "\n") ?? []
    try require(failedTexts.count == 1 && failedLines.contains(criteria) && failedLines.contains(forbidden)
                && failedTexts[0].contains("다음 곡") && failedTexts[0].contains("재생 중인 앱이 없어요."),
                "A2: a failed recipe hands the model the rules, the words and the note: \(failedTexts)")
    print("PASS: A2 failed fast command keeps the bot rules")

    let done = ModelTexts()
    let doneReply = try await reply(conversation(.done("다음 곡으로 넘겼어요."), done), request)
    let doneTexts = await done.texts
    try require(doneTexts.isEmpty && doneReply == "다음 곡으로 넘겼어요.", "A3: a recipe that works calls no model and answers as today")
    print("PASS: A3 working fast command makes no model call")

    let pending = ModelTexts()
    _ = try await reply(conversation(.done("다음 곡으로 넘겼어요."), pending), request, decisionPending: true)
    let pendingTexts = await pending.texts
    let pendingLines = pendingTexts.first?.components(separatedBy: "\n") ?? []
    let pendingRan = await pending.executed
    try require(pendingTexts.count == 1 && pendingLines.contains(criteria) && pendingLines.contains(forbidden) && pendingRan == 0,
                "A4: an abstaining host hands the model the rules: \(pendingTexts)")
    print("PASS: A4 abstained fast command keeps the bot rules")

    let research = jobs.add(text: "자료 찾아 줘", botID: bot.id)
    let researchRequest = DarvisViewModel.conversationRequest(for: research, text: research.text, requestID: UUID(), namespace: jobs.namespace)
    try require(researchRequest.prompt.hasPrefix(research.botAssignment!.promptContext) && researchRequest.botContext == nil,
                "A5: other words carry the preamble inside the prompt and nothing beside it")
    let once = ModelTexts()
    _ = try await reply(conversation(.failed("재생 중인 앱이 없어요."), once), researchRequest)
    let onceTexts = await once.texts
    try require(onceTexts.count == 1 && onceTexts[0].components(separatedBy: "완료 기준:").count == 2,
                "A5: the model sees 완료 기준 exactly once: \(onceTexts)")
    print("PASS: A5 no second preamble")

    let plain = jobs.add(text: "다음 곡")
    let plainRequest = DarvisViewModel.conversationRequest(for: plain, text: plain.text, requestID: UUID(), namespace: jobs.namespace)
    let none = ModelTexts()
    _ = try await reply(conversation(.failed("재생 중인 앱이 없어요."), none), plainRequest)
    let noneTexts = await none.texts
    try require(plainRequest.botContext == nil
                && noneTexts == [FastIntentRunner.handOff("다음 곡", note: "재생 중인 앱이 없어요.", english: false)],
                "A6: no bot rules means today's hand-off text: \(noneTexts)")
    print("PASS: A6 no bot keeps today's hand-off")

    var oversized = request
    oversized.botContext = context + String(repeating: "가", count: BotAssignment.promptContextBytes)
    let refusedSeen = ModelTexts()
    var refused = false
    do { _ = try await reply(conversation(.failed("재생 중인 앱이 없어요."), refusedSeen), oversized) }
    catch DarvisError.invalidRequest { refused = true }
    let refusedTexts = await refusedSeen.texts, refusedRan = await refusedSeen.executed
    try require(refused && refusedTexts.isEmpty && refusedRan == 0,
                "A7: an oversized bot context is refused before any fast intent or model runs")
    print("PASS: A7 oversized bot context refused")
}

private func botContextStoreCheck() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-bots-context-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("tasks.json")
    let store = try TaskStore(directory: directory)
    _ = try await store.submit(TaskRequest(kind: .conversation, prompt: "다음 곡", target: "Darvis"))
    try require(!(try String(contentsOf: file, encoding: .utf8)).contains("botContext"), "a record with no bot context writes no botContext key")
    var request = TaskRequest(kind: .conversation, prompt: "다음 곡", target: "Darvis")
    request.botContext = "완료 기준: 재생한 곡 이름을 말한다."
    let first = try await store.submit(request)
    let retried = try await store.submit(request)
    try require(first.botContext == request.botContext && retried.id == first.id && retried.botContext == request.botContext,
                "a retried request keeps its bot context")
    var changed = request
    changed.botContext = nil
    var conflict = false
    do { _ = try await store.submit(changed) } catch DarvisError.replayConflict { conflict = true }
    try require(conflict, "the same request id with a different bot context is a replay conflict")
}
