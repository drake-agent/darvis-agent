import Foundation
import DarvisCore
import DarvisHost

@MainActor func guestProfileDocumentCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-guest-profile-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    DarvisProfile.setGuestForTesting(true)
    defer { DarvisProfile.setGuestForTesting(true) }

    var taste = GuestTaste()
    try require(taste.length == .normal && taste.tone == .polite && taste.language == .automatic && taste.format == .prose && taste.proactive == .sometimes,
                "taste defaults: 보통, 존댓말, 자동, 줄글, 가끔")
    taste.length = .short
    taste.tone = .casual
    let document = GuestProfileDocument.compose(name: " 민준 ", taste: taste, workingStyle: "- 결론부터", learned: ["나는 Swift를 쓴다"])
    try require(document.contains("## 이름\n민준\n") && document.contains("- 답 길이: 짧게") && document.contains("- 말투: 반말")
                && document.contains("## 나와 일하는 법\n- 결론부터") && document.contains("## 작업 기록에서 알게 된 것\n- 나는 Swift를 쓴다"),
                "name, taste, working style and learned items are sections of the document")
    let unnamed = GuestProfileDocument.compose(name: "  ", taste: GuestTaste(), workingStyle: nil, learned: [])
    try require(!unnamed.contains("## 이름") && !unnamed.contains("## 나와 일하는 법") && unnamed.contains("## 취향"),
                "an empty name and missing parts leave their sections out")
    let many = (0..<400).map { "작업 기록 사실 \($0)번: 노치 앱을 Swift로 만들고 테스트를 먼저 돌린다" }
    let capped = GuestProfileDocument.compose(name: "민준", taste: taste, workingStyle: String(repeating: "- 긴 줄\n", count: 50), learned: many)
    try require(capped.utf8.count <= GuestProfileDocument.maxBytes && capped.contains("사실 0번") && !capped.contains("사실 399번"),
                "the document stays within 12,000 bytes by dropping learned items from the end (\(capped.utf8.count) B)")
    let appended = GuestProfileDocument.appendLearned(["새 사실", "나는 Swift를 쓴다"], to: document)
    try require(appended.components(separatedBy: "- 나는 Swift를 쓴다").count == 2 && appended.contains("- 나는 Swift를 쓴다\n- 새 사실"),
                "append adds under the learned heading without repeats")
    let fresh = GuestProfileDocument.appendLearned(["새 사실"], to: unnamed)
    try require(fresh.hasSuffix("## 작업 기록에서 알게 된 것\n- 새 사실\n"), "append makes the heading when it is missing")

    let support = root.appendingPathComponent("support", isDirectory: true)
    let store = GuestProfileStore(directory: support)
    try require(store.load() == nil && !FileManager.default.fileExists(atPath: support.path), "nothing exists before 저장")
    try store.save(document)
    let attributes = try FileManager.default.attributesOfItem(atPath: store.file.path)
    try require(store.load() == document && (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "profile.md saved owner-only")
    try require(try FileManager.default.contentsOfDirectory(atPath: support.path) == ["profile.md"], "no temporary file is left behind")
    do { try store.save(String(repeating: "가", count: 4_001)); throw CheckError.failed("12,003 B saved") }
    catch let error as GuestProfileStore.SaveError { try require(error == .tooLarge(12_003) && store.load() == document, "over 12,000 bytes is refused, old file kept") }
    do { try store.save(document + "\n비밀번호: Abc12345!x"); throw CheckError.failed("credential saved") }
    catch let error as GuestProfileStore.SaveError { try require(error == .credential, "credential-shaped text is refused") }
    for (label, bad) in [("an HTML comment", "<!-- 숨긴 메모 -->"), ("a key marker", "-----BEGIN \("")OPENSSH PRIVATE KEY-----"),
                         ("a value on the next line", "API key:\nsk-\("")proj-abcdefghijklmnopqrstuvwx"), ("an odd line break", "줄\u{2028}바꿈")] {
        do { try store.save(document + "\n" + bad + "\n"); throw CheckError.failed("\(label) saved") }
        catch let error as GuestProfileStore.SaveError { try require(error == .credential && store.load() == document, "save refuses \(label)") }
    }
    for bad in ["비밀번호: 1234", "비밀번호는 1234", "PIN: 0000", "pin=1", "OTP: 123456", "api_key = x", "token: a", "시크릿: x", "인증번호는 99", "password = hi"] {
        do { try store.save(document + "\n" + bad + "\n"); throw CheckError.failed("\(bad) saved") }
        catch let error as GuestProfileStore.SaveError { try require(error == .credential, "save refuses \(bad)") }
        try require(LearnedFactGuard.reject(bad) == "credential", "a learned item \(bad) is refused")
    }
    for fine in ["암호화는 AES로 한다", "pinned 메시지를 먼저 본다", "token 수를 줄여 달라고 한다", "spinning 아이콘은 싫다"] {
        try require(!SecretLabelRule.violates(fine), "\(fine) is not a secret label")
    }
    for bad in ["<!-- 숨긴 메모 -->", "password:\n  hunter2-but-longer-value", "-----BEGIN \("")RSA PRIVATE KEY-----", "줄\r바꿈", "비밀번호: 1234"] {
        try Data((document + "\n" + bad + "\n").utf8).write(to: store.file)
        store.reload()
        try require(store.current() == nil, "a hand-edited profile with a refused line is not sent")
    }
    try store.save(document)
    try require(store.current()?.text == document, "save refreshes the cache at once")

    let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
    let cachedStore = GuestProfileStore(directory: cacheDir, recheck: 3_600)
    try cachedStore.save("# 나에 대해\n## 이름\n첫째\n")
    try require(cachedStore.current()?.text.contains("첫째") == true, "first read")
    try Data("# 나에 대해\n## 이름\n둘째\n".utf8).write(to: cachedStore.file)
    let clock = ContinuousClock()
    let elapsed = clock.measure { for _ in 0..<200 { _ = cachedStore.current() } }
    try require(cachedStore.current()?.text.contains("첫째") == true && elapsed < .milliseconds(200),
                "turns read the cache (200 calls in \(elapsed)) and do not reread the file before the recheck")
    cachedStore.reload()
    try require(cachedStore.current()?.text.contains("둘째") == true, "a refresh picks up an edit made outside Darvis")
    try FileManager.default.removeItem(at: cachedStore.file)
    try FileManager.default.createSymbolicLink(at: cachedStore.file, withDestinationURL: store.file)
    cachedStore.reload()
    try require(cachedStore.current() == nil && cachedStore.load() == nil, "a symlinked profile.md is not followed")
    try FileManager.default.removeItem(at: cachedStore.file)
    try Data(String(repeating: "가", count: 4_001).utf8).write(to: cachedStore.file)
    cachedStore.reload()
    try require(cachedStore.current() == nil && cachedStore.load() == nil, "a profile.md over 12,000 bytes is not read")
    let firstDigest = store.current()?.digest
    DarvisProfile.setGuestForTesting(false)
    try require(store.current()?.digest == firstDigest, "the public build sends the user's own profile")
    DarvisProfile.setGuestForTesting(true)

    let home = root.appendingPathComponent("home", isDirectory: true)
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    let claudeMD = """
    # 내 규칙
    - 답은 결론부터 짧게
    - 바꾼 것은 돌려 본 증거와 함께
    연락은 friend@example.com 으로 EMAILLINE
    급하면 010-1234-5678 PHONELINE
    내 연봉과 주식 계좌 SENSITIVELINE
    - 큰 작업은 계획 먼저
    """
    try claudeMD.write(to: home.appendingPathComponent(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
    try "- 테스트를 먼저 돌린다\n".write(to: home.appendingPathComponent(".codex/AGENTS.md"), atomically: true, encoding: .utf8)
    try String(repeating: "x", count: 70_000).write(to: home.appendingPathComponent(".codex/AGENTS.override.md"), atomically: true, encoding: .utf8)
    let found = GuestInstructions.find(home: home)
    try require(found.map(\.name) == ["CLAUDE.md", ".codex/AGENTS.md", ".codex/AGENTS.override.md"]
                && found.map(\.tooLarge) == [false, false, true], "three files found by metadata; the 70 KB one is marked too large")
    let read = GuestInstructions.read(found)
    for marker in ["CREDLINE", "EMAILLINE", "PHONELINE", "SENSITIVELINE", "xxxxxxxx"] {
        try require(!read.text.contains(marker), "\(marker) never leaves the Mac")
    }
    try require(read.text.contains("답은 결론부터 짧게") && read.text.contains("테스트를 먼저 돌린다") && read.droppedLines == 3 && read.skippedFiles.isEmpty,
                "safe lines of both files are kept; three unsafe lines dropped (\(read.droppedLines), skipped \(read.skippedFiles))")
    let secretHome = root.appendingPathComponent("secret-home", isDirectory: true)
    try FileManager.default.createDirectory(at: secretHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secretHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    try "- 결론부터\nAPI key:\n  NEXTLINEVALUEabcdefghijkl\n".write(to: secretHome.appendingPathComponent(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
    let body = (0..<4).map { _ in String(repeating: "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo", count: 2) }.joined(separator: "\n")
    try ("- 테스트 먼저\n" + body + "\n").write(to: secretHome.appendingPathComponent(".codex/AGENTS.md"), atomically: true, encoding: .utf8)
    let secretRead = GuestInstructions.read(GuestInstructions.find(home: secretHome))
    try require(secretRead.skippedFiles == ["CLAUDE.md", ".codex/AGENTS.md"] && secretRead.text.isEmpty
                && !secretRead.text.contains("NEXTLINEVALUE") && !secretRead.text.contains("QUJDREVG"),
                "files with a value on the next line or a key body are skipped whole: \(secretRead.skippedFiles)")
    for leaked in [#"{"section": "- 결론부터\n- 비밀번호는 1234"}"#, #"{"section": "- 결론부터\n- password:\n  hunter2-but-longer"}"#,
                   #"{"section": "- 결론부터\n- <!-- 메모 -->"}"#] {
        let leaking: ThoughtOrganizer.Writer = { _, _ in leaked }
        let result = await GuestInstructions.summarize(GuestInstructions.Read(text: "- 결론부터", keptLines: 1, droppedLines: 0), writer: leaking, timeout: .seconds(5))
        try require(result == .discarded, "a summary holding a secret is discarded whole: \(leaked)")
    }
    let linkedHome = root.appendingPathComponent("linked", isDirectory: true)
    try FileManager.default.createDirectory(at: linkedHome, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: linkedHome.appendingPathComponent(".claude"), withDestinationURL: home.appendingPathComponent(".claude"))
    try FileManager.default.createDirectory(at: linkedHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: linkedHome.appendingPathComponent(".codex/AGENTS.md"), withDestinationURL: home.appendingPathComponent(".codex/AGENTS.md"))
    try require(GuestInstructions.find(home: linkedHome).isEmpty, "a symlinked ~/.claude and a symlinked AGENTS.md are not read")

    let inputs = Locked<[(String, String)]>([])
    let goodSection = #"{"section": "- 결론부터 짧게 듣고 싶다\n- 내 계좌 번호는 알려 주지 않는다\n- 김민수님과 같이 일한다\n- 바꾼 것은 돌려 본 증거와 함께 받고 싶다"}"#
    let writer: ThoughtOrganizer.Writer = { system, input in
        inputs.mutate { $0.append((system, input)) }
        return system.hasPrefix("아래 글은") ? goodSection : (input.contains("REPAIR") ? "broken {" : goodSection)
    }
    let section = await GuestInstructions.summarize(read, writer: writer, timeout: .seconds(5))
    try require(section == .section("- 결론부터 짧게 듣고 싶다\n- 바꾼 것은 돌려 본 증거와 함께 받고 싶다"), "sensitive and other-person lines leave the section: \(section)")
    try require(inputs.value.count == 1 && !inputs.value[0].1.contains("CREDLINE") && inputs.value[0].1.contains("답은 결론부터 짧게"),
                "one call carries only the safe lines")
    let repaired = await GuestInstructions.summarize(GuestInstructions.Read(text: "REPAIR 결론부터", keptLines: 1, droppedLines: 0), writer: writer, timeout: .seconds(5))
    try require(repaired != .failed && inputs.value.filter { $0.0.hasPrefix("아래 글은") }.count == 1, "a broken answer is repaired once")
    let long = GuestInstructions.clean((0..<200).map { "- 긴 규칙 \($0)번은 결론부터 쓴다" }.joined(separator: "\n"))
    try require((long?.count ?? 0) <= GuestInstructions.maxSectionCharacters && long?.hasSuffix("쓴다") == true, "the section is cut at a line within 1,200 characters")

    for secret in ["**PIN**: 0000", "`password`: x", "PIN:\n0000", "비밀번호:\n\n  1234", "- __token__ = a"] {
        try require(SecretLabelRule.violates(secret), "label rule catches \(secret.debugDescription)")
    }
    try require(!SecretLabelRule.violates("마지막 줄 PIN:") && !SecretLabelRule.violates("PIN:\n\n  "), "a bare label with nothing after it is not a secret")
    let line60 = String(repeating: "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo", count: 2)
    try require(SecretLabelRule.keyBody(line60 + "\n" + line60) && SecretLabelRule.refuses("- 결론부터\n" + line60 + "\n" + line60),
                "two base64-only lines of 60 characters are a key body")
    try require(!SecretLabelRule.keyBody(line60 + line60) && !SecretLabelRule.keyBody(String(repeating: "a1", count: 20) + "\n" + String(repeating: "b2", count: 20)),
                "one long line, or two 40-character lines (80 in all), are not")
    let repairCalls = Locked(0)
    let brokenSecret: ThoughtOrganizer.Writer = { system, _ in
        if system.hasPrefix("아래 글은") { repairCalls.mutate { $0 += 1 } }
        return "형식이 깨졌어요 PIN: 0000"
    }
    let discardedBeforeRepair = await GuestInstructions.summarize(GuestInstructions.Read(text: "- 결론부터", keptLines: 1, droppedLines: 0),
                                                                  writer: brokenSecret, timeout: .seconds(5))
    try require(discardedBeforeRepair == .discarded && repairCalls.value == 0, "a broken summary with a secret is discarded, never sent to repair")
    let historyRepairs = Locked(0)
    let brokenHistory: ThoughtOrganizer.Writer = { system, _ in
        if system == WorkHistorySummarizer.repairSystem { historyRepairs.mutate { $0 += 1 } }
        return "broken token: abc"
    }
    let historySample = WorkHistorySample(messages: [WorkHistoryMessage(text: "답은 짧게", date: Date(), tool: .claude, project: nil)],
                                          stats: WorkHistoryStats(), dropped: [:], candidates: 1)
    _ = await WorkHistorySummarizer.summarize(historySample, writer: brokenHistory, timeout: .seconds(5))
    try require(historyRepairs.value == 0, "a broken work-history answer with a secret is never sent to repair")

    let bothHome = root.appendingPathComponent("both-home", isDirectory: true)
    try FileManager.default.createDirectory(at: bothHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: bothHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    try "- CLAUDEONLY 결론부터\n".write(to: bothHome.appendingPathComponent(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
    try "- CODEXONLY 테스트 먼저\n".write(to: bothHome.appendingPathComponent(".codex/AGENTS.md"), atomically: true, encoding: .utf8)
    let bothFound = GuestInstructions.find(home: bothHome)
    let sentInputs = Locked<[String]>([])
    let capture: ThoughtOrganizer.Writer = { _, input in sentInputs.mutate { $0.append(input) }; return #"{"section": "- 결론부터"}"# }
    let codexSession = GuestInstructionsSession(found: bothFound, engineName: "OpenAI Codex", writer: capture)
    try require(codexSession.readable.map(\.name) == [".codex/AGENTS.md"] && codexSession.otherProvider.map(\.name) == ["CLAUDE.md"],
                "Codex reads only AGENTS.md; CLAUDE.md is left out with a note")
    codexSession.start()
    for _ in 0..<100 where codexSession.section == nil { try await Task.sleep(for: .milliseconds(50)) }
    try require(sentInputs.value.count == 1 && sentInputs.value[0].contains("CODEXONLY") && !sentInputs.value[0].contains("CLAUDEONLY"),
                "CLAUDE.md never reaches Codex")
    let claudeSession = GuestInstructionsSession(found: bothFound, engineName: "Anthropic Claude", writer: capture)
    claudeSession.start()
    for _ in 0..<100 where claudeSession.section == nil { try await Task.sleep(for: .milliseconds(50)) }
    try require(sentInputs.value.count == 2 && sentInputs.value[1].contains("CLAUDEONLY") && !sentInputs.value[1].contains("CODEXONLY"),
                "AGENTS.md never reaches Claude")
    let onlyAgents = GuestInstructionsSession(found: bothFound.filter { $0.name != "CLAUDE.md" }, engineName: "Anthropic Claude", writer: capture)
    try require(!onlyAgents.canStart && onlyAgents.otherProvider.count == 1, "no file of the engine's own provider: no start")
    try require(GuestInstructions.Provider.codex.only == "이 파일은 Codex로만 정리해요", "the note names the provider")

    let raceDir = root.appendingPathComponent("race", isDirectory: true)
    let gateOnce = Locked(false)
    let release = DispatchSemaphore(value: 0)
    let raceStore = GuestProfileStore(directory: raceDir, recheck: 0, reader: { descriptor, limit in
        if gateOnce.mutate({ value -> Bool in defer { value = false }; return value }) { release.wait() }
        return EstateProfile.descriptorReader(descriptor, limit)
    })
    try raceStore.save(document)
    gateOnce.mutate { $0 = true }
    _ = raceStore.profileState()
    try await Task.sleep(for: .milliseconds(100))
    try raceStore.save("")
    try require(raceStore.profileState() == .absent, "save(\"\") is absent at once")
    release.signal()
    raceStore.waitForRefresh()
    try require(raceStore.profileState() == .absent, "the refresh that read the old file does not bring the profile back")

    try require(ProfileDelivery.plan(.unavailable, last: .some("d"), newThread: false) == .init(text: nil, record: nil)
                && ProfileDelivery.plan(.absent, last: .some("d"), newThread: false) == .init(text: "", record: .some(nil))
                && ProfileDelivery.plan(.absent, last: .some(nil), newThread: false) == .init(text: nil, record: .some(nil))
                && ProfileDelivery.plan(.unavailable, last: nil, newThread: true) == .init(text: nil, record: .some(nil)),
                "only absent sends \"\", and only to a conversation that holds a profile")
    let flaky = Locked(false)
    let flakyReader: EstateProfile.Reader = { descriptor, limit in flaky.value ? nil : EstateProfile.descriptorReader(descriptor, limit) }
    let guestFlaky = GuestProfileStore(directory: root.appendingPathComponent("flaky", isDirectory: true), recheck: 0, reader: flakyReader)
    try guestFlaky.save(document)
    flaky.mutate { $0 = true }
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: guestFlaky.file.path)
    guestFlaky.reload()
    try require(guestFlaky.profileState() == .present(GuestProfileStore.state(for: document).slice!), "guest: a read error keeps the last good profile")
    flaky.mutate { $0 = false }
    let neverRead = GuestProfileStore(directory: root.appendingPathComponent("flaky", isDirectory: true), reader: { _, _ in nil })
    neverRead.reload()
    try require(neverRead.profileState() == .unavailable, "guest: a read error before any good read is unavailable")

    for person in ["나는 동료 김민수의 취향을 기억한다. 김민수는 긴 답변을 좋아한다.", "김민수는 긴 답변을 좋아한다", "민지가 디자인을 맡는다",
                   "형이 코드를 봐 준다", "팀장에게 먼저 보고한다", "고객 요청을 먼저 본다", "my colleague likes long answers", "the client wants charts",
                   "박서준의 리뷰를 기다린다"] {
        try require(LearnedFactGuard.mentionsOtherPerson(person), "other person: \(person)")
    }
    for own in ["답변은 짧게 받고 싶다", "커밋 메시지는 영어로 쓴다", "형식을 맞춘다", "모르는 것은 먼저 묻는다", "나는 Swift로 앱을 만든다",
                "만드는 순서는 계획부터", "테스트가 먼저다"] {
        try require(!LearnedFactGuard.mentionsOtherPerson(own), "not another person: \(own)")
    }
    try require(LearnedFactGuard.mentionsOtherPerson("민준은 Swift를 쓴다")
                && LearnedFactGuard.$ownName.withValue("민준") { !LearnedFactGuard.mentionsOtherPerson("민준은 Swift를 쓴다") },
                "the user's own name is not another person")

    let reads = Locked(0)
    let counting: @Sendable ([GuestInstructions.Found]) -> GuestInstructions.Read = { files in reads.mutate { $0 += 1 }; return GuestInstructions.read(files) }
    let skipped = GuestInstructionsSession(found: found, engineName: "Anthropic Claude", writer: writer, readFiles: counting)
    skipped.skip()
    try require(skipped.phase == .skipped && reads.value == 0, "건너뛰기 reads no file content")
    let sentBefore = inputs.value.count
    let session = GuestInstructionsSession(found: found, engineName: "Anthropic Claude", writer: writer, readFiles: counting)
    try require(reads.value == 0 && inputs.value.count == sentBefore, "listing the files reads and sends nothing")
    session.start()
    for _ in 0..<100 where session.section == nil { try await Task.sleep(for: .milliseconds(50)) }
    try require(session.section != nil && reads.value == 1, "읽고 정리하기 reads once and returns the section")
    try require(!GuestInstructionsSession(found: [], engineName: "Anthropic Claude", writer: writer).canStart, "no file, no start")

    let lunaRoot = root.appendingPathComponent("luna", isDirectory: true)
    try FileManager.default.createDirectory(at: lunaRoot, withIntermediateDirectories: true)
    let log = lunaRoot.appendingPathComponent("turns.log")
    let script = try SelfTest.fakeMemoryLuna(root: lunaRoot, log: log)
    let memory = ConversationMemory(directory: lunaRoot)
    let server = CodexConversationServer(executable: script, tools: ConversationTools(memory: memory, profile: store))
    let chain = UUID(), other = UUID()
    do {
        for prompt in ["안녕", "두 번째"] { _ = try await server.turn(chain: chain, prompt: prompt, history: [], effort: "low", onDelta: { _ in }) }
        try store.save(document + "\n- 바뀐 줄\n")
        _ = try await server.turn(chain: chain, prompt: "세 번째", history: [], effort: "low", onDelta: { _ in })
        _ = try await server.turn(chain: chain, prompt: "네 번째", history: [], effort: "low", onDelta: { _ in })
        _ = try await server.turn(chain: other, prompt: "새 대화", history: [], effort: "low", onDelta: { _ in })
    } catch { await server.stop(); throw error }
    await server.stop()
    let entries = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    let payloads = entries.filter { $0["kind"] as? String == "turn" }.compactMap { $0["value"] as? [String: Any] }
    try require(payloads.count == 5, "five ChatGPT turns")
    try require(payloads[0]["profile"] as? String == document && payloads[1]["profile"] == nil, "ChatGPT: profile on the new thread, not again unchanged")
    try require((payloads[2]["profile"] as? String)?.contains("바뀐 줄") == true && payloads[3]["profile"] == nil, "ChatGPT: a changed profile is sent once")
    try require(payloads[4]["profile"] is String, "ChatGPT: a new chain gets the profile")
    let threads = entries.filter { $0["kind"] as? String == "thread" }.compactMap { $0["value"] as? [String: Any] }
    try require(threads.allSatisfy { (($0["developerInstructions"] as? String) ?? "").components(separatedBy: "profile = ").count == 2 },
                "ChatGPT threads carry the one profile glossary, once")
    let laterDigest = store.current()?.digest
    try require(firstDigest != nil && firstDigest != laterDigest, "the digest follows the text")

    try require(threads.allSatisfy { (($0["developerInstructions"] as? String) ?? "").contains("profile이 빈 문자열이면 이전 profile을 잊으세요.") },
                "ChatGPT glossary says an empty profile means forget")
    let forgetRoot = root.appendingPathComponent("forget", isDirectory: true)
    let forgetLog = forgetRoot.appendingPathComponent("turns.log")
    let forgetScript = try SelfTest.fakeMemoryLuna(root: try forgetRoot.creatingDirectory(), log: forgetLog)
    let forgetStore = GuestProfileStore(directory: forgetRoot.appendingPathComponent("support", isDirectory: true))
    try forgetStore.save(document)
    let forgetServer = CodexConversationServer(executable: forgetScript, tools: ConversationTools(memory: memory, profile: forgetStore))
    let forgetChain = UUID()
    do {
        _ = try await forgetServer.turn(chain: forgetChain, prompt: "하나", history: [], effort: "low", onDelta: { _ in })
        try forgetStore.save("")
        _ = try await forgetServer.turn(chain: forgetChain, prompt: "둘", history: [], effort: "low", onDelta: { _ in })
        _ = try await forgetServer.turn(chain: forgetChain, prompt: "셋", history: [], effort: "low", onDelta: { _ in })
    } catch { await forgetServer.stop(); throw error }
    await forgetServer.stop()
    let forgetPayloads = try String(contentsOf: forgetLog, encoding: .utf8).split(separator: "\n")
        .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        .filter { $0["kind"] as? String == "turn" }.compactMap { $0["value"] as? [String: Any] }
    try require(forgetPayloads.count == 3 && forgetPayloads[0]["profile"] as? String == document && forgetPayloads[1]["profile"] as? String == ""
                && forgetPayloads[2]["profile"] == nil, "ChatGPT (guest): an emptied profile is sent once as \"\"")

    DarvisProfile.setGuestForTesting(false)
    let userMD = forgetRoot.appendingPathComponent("about-me.md")
    try "# USER\n\n## 1. 사실\n- 테스트 사실 한 줄.\n\n## 4. 생각\n- 결론부터 말한다.\n".write(to: userMD, atomically: true, encoding: .utf8)
    let estateOn = Locked(true)
    let estate = EstateProfile(url: userMD, enabled: { estateOn.value }, recheck: 3_600)
    estate.warm(); estate.waitForRefresh()
    try require(estate.current() != nil, "the about-me.md fixture has a slice")
    let estateLog = forgetRoot.appendingPathComponent("estate.log")
    let estateScript = try SelfTest.fakeMemoryLuna(root: try forgetRoot.appendingPathComponent("estate", isDirectory: true).creatingDirectory(), log: estateLog)
    let estateServer = CodexConversationServer(executable: estateScript, tools: ConversationTools(memory: memory, profile: estate))
    let estateChain = UUID()
    do {
        _ = try await estateServer.turn(chain: estateChain, prompt: "하나", history: [], effort: "low", onDelta: { _ in })
        estateOn.mutate { $0 = false }
        _ = try await estateServer.turn(chain: estateChain, prompt: "둘", history: [], effort: "low", onDelta: { _ in })
        _ = try await estateServer.turn(chain: estateChain, prompt: "셋", history: [], effort: "low", onDelta: { _ in })
    } catch { await estateServer.stop(); DarvisProfile.setGuestForTesting(true); throw error }
    await estateServer.stop()
    let estatePayloads = try String(contentsOf: estateLog, encoding: .utf8).split(separator: "\n")
        .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        .filter { $0["kind"] as? String == "turn" }.compactMap { $0["value"] as? [String: Any] }
    try require(estatePayloads.count == 3 && (estatePayloads[0]["profile"] as? String)?.contains("테스트 사실") == true
                && estatePayloads[1]["profile"] as? String == "" && estatePayloads[2]["profile"] == nil,
                "ChatGPT (Alex): turning the profile off sends \"\" once")

    func claudeForget(_ source: any ConversationProfileSource, folder: String, drop: () throws -> Void) async throws -> [[String: Any]] {
        let claudeBin = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: claudeBin, withIntermediateDirectories: true)
        let fake = claudeBin.appendingPathComponent("claude")
        try SelfTest.fakeClaude.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let conversation = ClaudeConversation(executable: fake, tools: ConversationTools(memory: memory, profile: source),
                                              workingDirectory: claudeBin.appendingPathComponent("work", isDirectory: true), timeout: .seconds(20),
                                              logDirectory: claudeBin.appendingPathComponent("logs", isDirectory: true))
        let chain = UUID()
        _ = try await conversation.turn(chain: chain, prompt: "하나", history: []) { _ in }
        try drop()
        _ = try await conversation.turn(chain: chain, prompt: "둘", history: []) { _ in }
        _ = try await conversation.turn(chain: chain, prompt: "셋", history: []) { _ in }
        return try (0..<3).map { try JSONSerialization.jsonObject(with: Data(contentsOf: claudeBin.appendingPathComponent("stdin-\($0)"))) as? [String: Any] ?? [:] }
    }
    estateOn.mutate { $0 = true }
    let estateClaude = try await claudeForget(estate, folder: "claude-estate") { estateOn.mutate { $0 = false } }
    try require(estateClaude[0]["profile"] is String && estateClaude[1]["profile"] as? String == "" && estateClaude[2]["profile"] == nil,
                "Claude (Alex): turning the profile off sends \"\" once")
    DarvisProfile.setGuestForTesting(true)
    try forgetStore.save(document)
    let guestClaude = try await claudeForget(forgetStore, folder: "claude-guest") { try forgetStore.save("") }
    try require(guestClaude[0]["profile"] as? String == document && guestClaude[1]["profile"] as? String == "" && guestClaude[2]["profile"] == nil,
                "Claude (guest): an emptied profile is sent once as \"\"")
    let claudeArgs = try String(contentsOf: root.appendingPathComponent("claude-guest/argv-0"), encoding: .utf8)
    try require(claudeArgs.contains("profile이 빈 문자열이면 이전 profile을 잊으세요."), "Claude glossary says an empty profile means forget")

    DarvisProfile.setGuestForTesting(false)
    let readFails = Locked(false)
    let alexReader: EstateProfile.Reader = { descriptor, limit in readFails.value ? nil : EstateProfile.descriptorReader(descriptor, limit) }
    func touchUserMD() throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double.random(in: 10...1_000))], ofItemAtPath: userMD.path)
    }
    let alexLog = forgetRoot.appendingPathComponent("alex-flaky.log")
    let alexScript = try SelfTest.fakeMemoryLuna(root: try forgetRoot.appendingPathComponent("alex-flaky", isDirectory: true).creatingDirectory(), log: alexLog)
    let lunaEstate = EstateProfile(url: userMD, enabled: { true }, recheck: 3_600, reader: alexReader)
    lunaEstate.warm(); lunaEstate.waitForRefresh()
    let alexServer = CodexConversationServer(executable: alexScript, tools: ConversationTools(memory: memory, profile: lunaEstate))
    let alexChain = UUID()
    do {
        _ = try await alexServer.turn(chain: alexChain, prompt: "하나", history: [], effort: "low", onDelta: { _ in })
        readFails.mutate { $0 = true }; try touchUserMD(); lunaEstate.reload()
        try require(lunaEstate.current() != nil, "Alex: a read error keeps the last good slice")
        _ = try await alexServer.turn(chain: alexChain, prompt: "둘", history: [], effort: "low", onDelta: { _ in })
        readFails.mutate { $0 = false }; try touchUserMD(); lunaEstate.reload()
        _ = try await alexServer.turn(chain: alexChain, prompt: "셋", history: [], effort: "low", onDelta: { _ in })
    } catch { await alexServer.stop(); DarvisProfile.setGuestForTesting(true); throw error }
    await alexServer.stop()
    let alexPayloads = try String(contentsOf: alexLog, encoding: .utf8).split(separator: "\n")
        .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        .filter { $0["kind"] as? String == "turn" }.compactMap { $0["value"] as? [String: Any] }
    try require(alexPayloads.count == 3 && alexPayloads[0]["profile"] is String && alexPayloads[1]["profile"] == nil && alexPayloads[2]["profile"] == nil,
                "ChatGPT (Alex): a read error sends no \"\" and recovery does not resend the unchanged slice")
    let coldEstate = EstateProfile(url: userMD, enabled: { true }, recheck: 3_600, reader: { _, _ in nil })
    coldEstate.reload()
    try require(coldEstate.profileState() == .unavailable, "Alex: a read error before any good read is unavailable, not absent")

    let claudeEstate = EstateProfile(url: userMD, enabled: { true }, recheck: 3_600, reader: alexReader)
    claudeEstate.warm(); claudeEstate.waitForRefresh()
    let flakyBin = root.appendingPathComponent("claude-alex-flaky", isDirectory: true)
    try FileManager.default.createDirectory(at: flakyBin, withIntermediateDirectories: true)
    let flakyFake = flakyBin.appendingPathComponent("claude")
    try SelfTest.fakeClaude.write(to: flakyFake, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: flakyFake.path)
    let flakyClaude = ClaudeConversation(executable: flakyFake, tools: ConversationTools(memory: memory, profile: claudeEstate),
                                         workingDirectory: flakyBin.appendingPathComponent("work", isDirectory: true), timeout: .seconds(20),
                                         logDirectory: flakyBin.appendingPathComponent("logs", isDirectory: true))
    let flakyChain = UUID()
    _ = try await flakyClaude.turn(chain: flakyChain, prompt: "하나", history: []) { _ in }
    readFails.mutate { $0 = true }; try touchUserMD(); claudeEstate.reload()
    _ = try await flakyClaude.turn(chain: flakyChain, prompt: "둘", history: []) { _ in }
    readFails.mutate { $0 = false }; try touchUserMD(); claudeEstate.reload()
    _ = try await flakyClaude.turn(chain: flakyChain, prompt: "셋", history: []) { _ in }
    let flakyInputs = try (0..<3).map { try JSONSerialization.jsonObject(with: Data(contentsOf: flakyBin.appendingPathComponent("stdin-\($0)"))) as? [String: Any] ?? [:] }
    try require(flakyInputs[0]["profile"] is String && flakyInputs[1]["profile"] == nil && flakyInputs[2]["profile"] == nil,
                "Claude (Alex): a read error sends no \"\" and recovery does not resend the unchanged slice")
    DarvisProfile.setGuestForTesting(true)

    let plainLog = lunaRoot.appendingPathComponent("plain.log")
    let plainScript = try SelfTest.fakeMemoryLuna(root: lunaRoot.appendingPathComponent("plain", isDirectory: true).creatingDirectory(), log: plainLog)
    let plain = CodexConversationServer(executable: plainScript, tools: ConversationTools(memory: memory))
    do { _ = try await plain.turn(chain: UUID(), prompt: "안녕", history: [], effort: "low", onDelta: { _ in }) } catch { await plain.stop(); throw error }
    await plain.stop()
    let plainEntries = try String(contentsOf: plainLog, encoding: .utf8).split(separator: "\n")
        .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    try require(plainEntries.allSatisfy { (($0["value"] as? [String: Any])?["profile"]) == nil },
                "no profile source: no profile key")

    let bin = root.appendingPathComponent("fake-claude", isDirectory: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let claudeScript = bin.appendingPathComponent("claude")
    try SelfTest.fakeClaude.write(to: claudeScript, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claudeScript.path)
    let claude = ClaudeConversation(executable: claudeScript, tools: ConversationTools(memory: memory, profile: store),
                                    workingDirectory: root.appendingPathComponent("claude-work", isDirectory: true), timeout: .seconds(20),
                                    logDirectory: root.appendingPathComponent("logs", isDirectory: true))
    func stdin(_ n: Int) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: bin.appendingPathComponent("stdin-\(n)"))) as? [String: Any] ?? [:]
    }
    let claudeChain = UUID()
    _ = try await claude.turn(chain: claudeChain, prompt: "안녕?", history: []) { _ in }
    _ = try await claude.turn(chain: claudeChain, prompt: "두 번째", history: []) { _ in }
    try store.save(document + "\n- 또 바뀐 줄\n")
    _ = try await claude.turn(chain: claudeChain, prompt: "세 번째", history: []) { _ in }
    try require(try stdin(0)["profile"] is String && stdin(1)["profile"] == nil
                && String(decoding: try Data(contentsOf: bin.appendingPathComponent("stdin-0")), as: UTF8.self).components(separatedBy: "\"profile\"").count == 2 && (try stdin(2)["profile"] as? String)?.contains("또 바뀐 줄") == true,
                "Claude: profile on the new session, not again unchanged, once after a change")
    let argv0 = try String(contentsOf: bin.appendingPathComponent("argv-0"), encoding: .utf8)
    try require(argv0.components(separatedBy: EstateProfile.glossary).count == 2, "Claude's system prompt carries the one profile glossary, once")
    for quoted in [#"{"pin":"0000"}"#, #"{"token":"a"}"#, #"broken {"pin":"0000""#] {
        try require(SecretLabelRule.refuses(quoted), "a quoted short secret is refused (Sol round 3)")
    }
    print("GUEST_PROFILE_DOCUMENT_OK")
}

private extension URL {
    func creatingDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
        return self
    }
}

func guestInstructionsLive(engine: String) async throws {
    let fake = """
    # 작업 규칙
    - 답은 결론부터, 세 줄 이내로
    - 코드를 바꾸면 테스트를 돌린 결과를 붙여 줘
    - 큰 변경은 먼저 계획을 보여 주고 내가 고르게 해 줘
    - 커밋 메시지는 영어, 설명은 한국어
    - 모르면 추측하지 말고 물어봐
    - src/legacy 폴더는 건드리지 마
    """
    let support = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-guest-instructions-live-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: support) }
    let writer: ThoughtOrganizer.Writer
    if engine == "codex" {
        let inner = AgentBrief.lunaWriter(executable: URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
                                          logDirectory: support, effort: "low",
                                          environment: SealedEnvironment.build(for: .codex), extraConfig: SealedEnvironment.codexConfig)
        writer = { try await inner($0, $1, []) }
    } else {
        let inner = AgentBrief.claudeWriter(executable: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude"),
                                            directory: support.appendingPathComponent("run"), log: ProcessLog(directory: support, name: "live"),
                                            timeout: 200, environment: SealedEnvironment.build(for: .claude))
        writer = { try await inner($0, $1, []) }
    }
    let start = Date()
    let summary = await GuestInstructions.summarize(GuestInstructions.Read(text: "### CLAUDE.md\n" + fake, keptLines: 7, droppedLines: 0), writer: writer)
    var section: String?
    if case .section(let text) = summary { section = text }
    let lines = section?.components(separatedBy: "\n") ?? []
    print("INSTRUCTIONS_LIVE engine=\(engine) ok=\(section != nil) characters=\(section?.count ?? 0) lines=\(lines.count) bullets=\(lines.filter { $0.hasPrefix("-") }.count) mentionsLegacyPath=\(section?.contains("src/legacy") ?? false) seconds=\(Int(Date().timeIntervalSince(start)))")
}
