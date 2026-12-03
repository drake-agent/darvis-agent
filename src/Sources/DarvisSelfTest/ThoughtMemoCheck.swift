import Foundation
import AVFoundation
import DarvisCore
import DarvisHost

func thoughtMemoCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-thought-check-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ThoughtStore(root: root)

    var record = try store.create()
    try require(store.load(record.id)?.status == .recording, "a new thought is saved as recording before any sound")
    let writer = ThoughtSegmentWriter(directory: store.folder(record.id), segmentSeconds: 2, maxSeconds: 30)
    let finished = LockedBox<[[String]]>([])
    writer.onSegment = { names, _ in finished.mutate { $0.append(names) } }
    let input = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    for second in 0..<5 {
        for slice in 0..<10 {
            let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4_800)!
            buffer.frameLength = 4_800
            for channel in 0..<2 {
                for frame in 0..<4_800 {
                    let t = Double(second * 48_000 + slice * 4_800 + frame) / 48_000
                    buffer.floatChannelData![channel][frame] = Float(0.2 * sin(2 * .pi * 440 * t))
                }
            }
            writer.append(buffer)
        }
    }
    try require(finished.value.last == ["segment-000.caf", "segment-001.caf"], "a piece is finished every 2 s while recording goes on")
    let result = writer.finish()
    try require(result.segments == ["segment-000.caf", "segment-001.caf", "segment-002.caf"] && result.error == nil, "finish closes the last piece")
    try require(abs(result.seconds - 5) < 0.05, "5 s of audio kept (\(result.seconds))")
    let piece = try AVAudioFile(forReading: store.folder(record.id).appendingPathComponent("segment-000.caf"))
    try require(piece.fileFormat.sampleRate == 16_000 && piece.fileFormat.channelCount == 1, "pieces are 16 kHz mono")
    let lastSeconds = ThoughtAudio.duration(store.folder(record.id).appendingPathComponent("segment-002.caf")) ?? 0
    try require(abs(lastSeconds - 1) < 0.1,
                "the last piece holds the remaining second (\(lastSeconds))")
    try require(!ThoughtAudio.isSilent(store.folder(record.id).appendingPathComponent("segment-000.caf")), "a tone is not silence")

    let limited = try store.create()
    let limitWriter = ThoughtSegmentWriter(directory: store.folder(limited.id), segmentSeconds: 30, maxSeconds: 1)
    let limits = LockedBox(0)
    limitWriter.onLimit = { limits.mutate { $0 += 1 } }
    let silent = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 48_000)!
    silent.frameLength = 48_000
    for _ in 0..<3 { limitWriter.append(silent) }
    let limitResult = limitWriter.finish()
    try require(limits.value == 1 && abs(limitResult.seconds - 1) < 0.01, "audio stops at the hour (here 1 s), limit reported once")
    try require(ThoughtAudio.isSilent(store.folder(limited.id).appendingPathComponent("segment-000.caf")), "silence is recognised")

    let recovered = store.recoverInterrupted(durationOf: ThoughtAudio.duration)
    try require(recovered.count == 2, "both records left in recording are recovered")
    record = try unwrapOrFail(store.load(record.id), "the first record reloads")
    try require(record.status == .interrupted && record.segments.count == 3 && abs(record.duration - 5) < 0.05,
                "interrupted keeps its 3 pieces and 5 s")
    try require(store.recoverInterrupted().isEmpty, "recovery runs once")

    let calls = LockedBox<[String]>([])
    let failSecond = LockedBox(true)
    let fake: ThoughtPipeline.Transcribe = { url in
        calls.mutate { $0.append(url.lastPathComponent) }
        if url.lastPathComponent == "segment-001.caf", failSecond.value { throw DarvisError.transport("Studio 연결 끊김") }
        return ThoughtPieceText(text: ["segment-000.caf": "첫 생각은 노치 앱이야.", "segment-001.caf": "  두 번째는 메모를 다시 쓰는 거.  ",
                                       "segment-002.caf": "세 번째는 매일 아침 정리."][url.lastPathComponent] ?? "")
    }
    let states = LockedBox<[ThoughtStatus]>([])
    var failed = await ThoughtPipeline.transcribe(record, store: store, engine: "fake", transcribe: fake, changed: { record in states.mutate { $0.append(record.status) } })
    try require(failed.status == .transcribeFailed && failed.segmentTexts[0] != nil && failed.segmentTexts[1] == nil && failed.transcript == nil,
                "a failed piece stops with transcribeFailed and keeps the first piece's text")
    try require(failed.error?.contains("2/3") == true, "the failure says which piece")
    try require(FileManager.default.fileExists(atPath: store.folder(record.id).appendingPathComponent("segment-001.caf").path), "audio stays after a failure")
    failSecond.set(false)
    calls.set([])
    failed = await ThoughtPipeline.transcribe(failed, store: store, engine: "fake", transcribe: fake, changed: { _ in })
    try require(calls.value == ["segment-001.caf", "segment-002.caf"], "the retry writes down only the missing pieces")
    try require(failed.transcript == "첫 생각은 노치 앱이야. 두 번째는 메모를 다시 쓰는 거. 세 번째는 매일 아침 정리.", "pieces joined in order")
    try require(ThoughtTranscript.join(["가", nil, "", " 나 "]) == "가 나", "empty pieces leave no gap")
    calls.set([])
    let silentRecord = await ThoughtPipeline.transcribe(try unwrapOrFail(store.load(limited.id), "limited reloads"), store: store, engine: "fake",
                                                        transcribe: fake, isSilent: { ThoughtAudio.isSilent($0) }, changed: { _ in })
    try require(calls.value.isEmpty && silentRecord.transcript == "", "silent pieces are never sent to the recognizer")

    try require(ThoughtOrganizer.system.contains("그가 말한 순서") && ThoughtOrganizer.system.contains("무엇부터 할지 묻지 마세요")
                && ThoughtOrganizer.system.contains("비밀 정보") && ThoughtOrganizer.system.contains("estate, personal, beauty"),
                "the prompt carries the ramble rules (his order, no 'which first', no secrets, the tags)")
    try require(!ThoughtOrganizer.system.contains("wiki-claim"), "no estate claim in the prompt")
    let good = #"{"echo":"노치 앱을 만들고 싶어.\n\n메모는 다시 써야 해.","memos":[{"title":"노치 앱","body":"노치에 사는 비서를 만든다.","tag":"tech"},{"title":"메모 재사용","body":"메모는 다시 꺼내 쓸 수 있어야 한다.","tag":"건강"}],"openQuestions":["언제 시작하지?"],"nextActions":["노치 시안 그리기"],"notes":[]}"#
    let parsed = try unwrapOrFail(ThoughtOrganizer.parse("```json\n" + good + "\n```"), "fenced JSON parses")
    try require(parsed.memos.count == 2 && parsed.memos[1].tag == "etc" && parsed.openQuestions == ["언제 시작하지?"],
                "memos, unknown tag → etc, open questions")
    try require(ThoughtOrganizer.parse(#"{"echo":"한 생각","memos":"x"}"#) == nil, "memos of the wrong shape are refused")
    try require(ThoughtOrganizer.parse(#"{"memos":[]}"#) == nil && ThoughtOrganizer.parse("정리했어요!") == nil, "no echo / no JSON is refused")
    try require(ThoughtOrganizer.parse(#"{"echo":"한 생각"}"#)?.memos.isEmpty == true, "missing lists are empty")

    let repairs = LockedBox(0)
    let repairing: ThoughtOrganizer.Writer = { system, input in
        if system == ThoughtOrganizer.repairSystem { repairs.mutate { $0 += 1 }; return good }
        return "정리: {\"echo\": \"끊긴"
    }
    let repairedResult = await ThoughtOrganizer.organize(transcript: "노치 앱을 만들고 싶어.", writer: repairing)
    try require((try? repairedResult.get())?.memos.count == 2 && repairs.value == 1, "a broken answer gets exactly one repair")
    let broken: ThoughtOrganizer.Writer = { _, _ in "형식 없음" }
    var organizedRecord = await ThoughtPipeline.organize(failed, store: store, writer: broken, changed: { _ in })
    try require(organizedRecord.status == .organizeFailed && organizedRecord.transcript == failed.transcript && organizedRecord.organized == nil,
                "broken twice: organizeFailed, transcript kept")
    let down: ThoughtOrganizer.Writer = { _, _ in throw DarvisError.transport("down") }
    try require(await ThoughtOrganizer.organize(transcript: "생각", writer: down).isFailure, "a model failure is a failure, not a crash")
    let slow: ThoughtOrganizer.Writer = { _, _ in try await Task.sleep(for: .seconds(5)); return good }
    try require(await ThoughtOrganizer.organize(transcript: "생각", writer: slow, timeout: .milliseconds(200)).isFailure, "a call is bounded by its timeout")
    let echoing: ThoughtOrganizer.Writer = { _, _ in good }
    organizedRecord = await ThoughtPipeline.organize(organizedRecord, store: store, writer: echoing, changed: { _ in })
    try require(organizedRecord.status == .done && organizedRecord.organized?.memos.count == 2, "다시 정리 succeeds from the kept transcript")

    let secret = "API 키 정리. password: hunter2secret99 이건 지워야 해. 내일은 노치 시안."
    let redacted = ThoughtOrganizer.redact(secret)
    try require(redacted.removed == 1 && !redacted.text.contains("hunter2") && redacted.text.contains("노치 시안") && redacted.text.contains("이건 지워야 해"),
                "a password span never leaves the Mac; the words around it stay")
    let dotted = ThoughtOrganizer.redact("메모해 둘게. 비밀번호는 abc.def123! 그리고 내일 회의.")
    try require(dotted.removed == 1 && !dotted.text.contains("def123") && !dotted.text.contains("abc.") && !ConversationPrompting.containsCredentials(dotted.text)
                && dotted.text.contains("내일 회의"), "a password with a dot inside is cut as one span (\(dotted.text))")
    let armour = "RSA " + "PRIVATE" + " KEY"
    let key = ThoughtOrganizer.redact("키는 이거야 -----BEGIN \(armour)-----\nMIIEowIBAAKCAQEA7\n-----END \(armour)----- 끝.")
    try require(!key.text.contains("MIIE") && key.text.contains("끝"), "a private key goes from BEGIN to END")
    for (joined, tail) in [("비밀번호는 abcdef123/remainingSecret99 다음 회의", "remainingSecret99"),
                           ("비밀번호는 abcdef123:remainingSecret99 다음 회의", "remainingSecret99"),
                           ("비밀번호는 abcdef123,remainingSecret99 다음 회의", "remainingSecret99"),
                           ("password=abcdef123=remainingSecret99 다음 회의", "remainingSecret99")] {
        let cutJoined = ThoughtOrganizer.redact(joined)
        try require(!cutJoined.text.contains(tail) && !cutJoined.text.contains("abcdef123") && cutJoined.text.hasSuffix("다음 회의"),
                    "a secret joined by a symbol is cut whole: \(cutJoined.text)")
    }
    let repairInputs = LockedBox<[String]>([])
    let brokenWithSecret: ThoughtOrganizer.Writer = { system, input in
        if system == ThoughtOrganizer.repairSystem { repairInputs.mutate { $0.append(input) }; return good }
        return "정리: {\"echo\": \"키는 sk-abcdefghijklmnop1234 이고 비밀번호는 abcdef123/remainingSecret99 끊긴"
    }
    try require((try? await ThoughtOrganizer.organize(transcript: "노치 생각.", writer: brokenWithSecret).get()) != nil
                && repairInputs.value.count == 1 && !repairInputs.value[0].contains("sk-abc") && !repairInputs.value[0].contains("remainingSecret99")
                && !ConversationPrompting.containsCredentials(repairInputs.value[0]), "the repair input carries no secret")
    let sentInputs = LockedBox<[String]>([])
    let leaky: ThoughtOrganizer.Writer = { _, input in
        sentInputs.mutate { $0.append(input) }
        return #"{"echo":"키는 sk-abcdefghijklmnop1234 이야. 비밀번호는 qwe.rty789! 이고 노치 시안을 그린다.","memos":[{"title":"키","body":"token: ghp_abcdefghijklmnop1234","tag":"tech"},{"title":"노치","body":"노치 시안","tag":"tech"}],"nextActions":["Bearer abcdefghijklmnopqrstu 로 호출"]}"#
    }
    let scrubbed = try unwrapOrFail(try? await ThoughtOrganizer.organize(transcript: secret + " 비밀번호는 abc.def123! 끝.", writer: leaky).get(),
                              "organize with secrets")
    try require(!sentInputs.value.joined().contains("hunter2") && !sentInputs.value.joined().contains("def123")
                && !sentInputs.value.contains(where: ConversationPrompting.containsCredentials), "the text sent to the model has no secret")
    let fields = [scrubbed.echo] + scrubbed.memos.flatMap { [$0.title, $0.body] } + scrubbed.openQuestions + scrubbed.nextActions + scrubbed.notes
    try require(!fields.contains(where: ConversationPrompting.containsCredentials) && !scrubbed.echo.contains("sk-") && !scrubbed.echo.contains("rty789")
                && scrubbed.echo.contains("노치 시안") && scrubbed.memos.map(\.title) == ["키", "노치"],
                "secrets the model wrote are cut out of every field, the rest stays")
    try require(scrubbed.notes.contains(ThoughtOrganizer.secretNote), "a note says something was left out")

    let sentence = "오늘은 노치 앱에서 길게 말한 생각을 메모로 바꾸는 방법을 계속 생각했다. "
    let hour = String(repeating: sentence, count: 600)
    let parts = ThoughtOrganizer.chunks(hour)
    try require(parts.count >= 2 && parts.count <= ThoughtOrganizer.maxChunks, "an hour goes in 2…\(ThoughtOrganizer.maxChunks) parts (\(parts.count))")
    try require(parts.allSatisfy { $0.hasSuffix(".") }, "parts end at sentence ends")
    try require(parts.joined(separator: " ").count >= hour.trimmingCharacters(in: .whitespaces).count - parts.count, "no text is lost between parts")
    try require(ThoughtOrganizer.chunks(String(repeating: "가", count: 9_000), limit: 4_000).count == 3, "a sentence longer than a part is cut by length")
    let partInputs = LockedBox<[String]>([])
    let perPart: ThoughtOrganizer.Writer = { _, input in
        partInputs.mutate { $0.append(input) }
        let number = partInputs.value.count
        return #"{"echo":"부분 \#(number)","memos":[{"title":"공통 생각","body":"같다","tag":"tech"},{"title":"부분 \#(number) 생각","body":"다르다","tag":"side"}],"openQuestions":["같은 질문?"],"nextActions":["할 일 \#(number)"]}"#
    }
    let merged = try unwrapOrFail(try? await ThoughtOrganizer.organize(transcript: hour, writer: perPart).get(), "long transcript organizes")
    try require(partInputs.value.count == parts.count && partInputs.value.first?.contains("1번째") == true, "one call per part, each told its place")
    try require(merged.echo.hasPrefix("부분 1") && merged.echo.contains("부분 \(parts.count)"), "echoes stay in order")
    try require(merged.memos.filter { $0.title == "공통 생각" }.count == 1 && merged.memos.count == parts.count + 1, "repeated memos merge, others stay")
    try require(merged.openQuestions == ["같은 질문?"] && merged.nextActions.count == parts.count, "repeated questions merge")
    let empty = try unwrapOrFail(try? await ThoughtOrganizer.organize(transcript: "  ", writer: down).get(), "empty organizes without a call")
    try require(empty.echo.isEmpty && !empty.notes.isEmpty, "an empty transcript says no speech was found, without calling the model")

    let reloaded = try unwrapOrFail(store.load(organizedRecord.id), "the done record reloads")
    try require(reloaded == organizedRecord, "a record round-trips exactly")
    try require(store.all().first?.startedAt ?? .distantPast >= store.all().last?.startedAt ?? .distantFuture, "newest first")
    let bin = root.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try store.trash(limited.id) { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
    try require(store.load(limited.id) == nil && FileManager.default.fileExists(atPath: bin.appendingPathComponent(limited.id.uuidString).path),
                "삭제 moves the folder away, not a hard delete")
    try require(ThoughtRecord.clock(185) == "3:05" && ThoughtRecord.clock(3730) == "1:02:10", "durations read m:ss / h:mm:ss")

    let failing = try store.create()
    let failWriter = ThoughtSegmentWriter(directory: store.folder(failing.id), segmentSeconds: 1, maxSeconds: 30)
    let failures = LockedBox(0)
    failWriter.onFailure = { _ in failures.mutate { $0 += 1 } }
    let second = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 48_000)!
    second.frameLength = 48_000
    for frame in 0..<48_000 { second.floatChannelData![0][frame] = 0.2; second.floatChannelData![1][frame] = 0.2 }
    failWriter.append(second); failWriter.append(second)
    let kept = store.segmentFiles(failing.id)
    let moved = root.appendingPathComponent("moved-\(failing.id)")
    try FileManager.default.moveItem(at: store.folder(failing.id), to: moved)
    for _ in 0..<3 { failWriter.append(second) }
    let failResult = failWriter.finish()
    try require(failures.value == 1 && failResult.error != nil && failResult.segments.count == kept.count && kept.count >= 1,
                "the first write error is reported once, the finished pieces are kept (\(failures.value), \(kept))")
    try FileManager.default.moveItem(at: moved, to: store.folder(failing.id))

    var cut = try store.create()
    let cutWriter = ThoughtSegmentWriter(directory: store.folder(cut.id), segmentSeconds: 1, maxSeconds: 30)
    for _ in 0..<3 { cutWriter.append(second) }
    _ = cutWriter.finish()
    try Data("not audio".utf8).write(to: store.folder(cut.id).appendingPathComponent("segment-002.caf"))
    cut = try unwrapOrFail(store.recoverInterrupted(durationOf: ThoughtAudio.duration).first { $0.id == cut.id }, "the cut record recovers")
    let strict: ThoughtPipeline.Transcribe = { url in
        guard ThoughtAudio.duration(url) != nil else { throw DarvisError.transport("읽을 수 없는 파일") }
        return ThoughtPieceText(text: "\(url.lastPathComponent) 생각.")
    }
    cut = await ThoughtPipeline.process(cut, store: store, engine: "fake", transcribe: strict,
                                        readable: { ThoughtAudio.duration($0) != nil }, writer: echoing, changed: { _ in })
    try require(cut.status == .done && cut.missingSegments == ["segment-002.caf"] && cut.transcript?.contains("segment-001.caf") == true
                && FileManager.default.fileExists(atPath: store.folder(cut.id).appendingPathComponent("segment-002.caf").path),
                "the unreadable piece is kept and left out; the good pieces are organized")
    try require(cut.organized?.notes.contains { $0.contains("3/3") } == true, "the memos say a part was missing")

    var early = try store.create()
    try Data("not audio".utf8).write(to: store.folder(early.id).appendingPathComponent("segment-000.caf"))
    let earlyWriter = ThoughtSegmentWriter(directory: store.folder(early.id).appendingPathComponent("tmp", isDirectory: true), segmentSeconds: 1, maxSeconds: 30)
    try FileManager.default.createDirectory(at: earlyWriter.directory, withIntermediateDirectories: true)
    for _ in 0..<3 { earlyWriter.append(second) }
    for (index, name) in earlyWriter.finish().segments.enumerated() {
        try FileManager.default.moveItem(at: earlyWriter.directory.appendingPathComponent(name),
                                         to: store.folder(early.id).appendingPathComponent(String(format: "segment-%03d.caf", index + 1)))
    }
    try FileManager.default.removeItem(at: earlyWriter.directory)
    early = try unwrapOrFail(store.recoverInterrupted(durationOf: ThoughtAudio.duration).first { $0.id == early.id }, "early recovers")
    let flaky = LockedBox(true)
    let failsLast: ThoughtPipeline.Transcribe = { url in
        if url.lastPathComponent == "segment-002.caf", flaky.value { throw DarvisError.transport("Studio 끊김") }
        return ThoughtPieceText(text: "\(url.lastPathComponent) 생각.")
    }
    early = await ThoughtPipeline.process(early, store: store, engine: "fake", transcribe: failsLast,
                                          readable: { ThoughtAudio.duration($0) != nil }, writer: echoing, changed: { _ in })
    try require(early.status == .transcribeFailed && store.load(early.id)?.missingSegments == ["segment-000.caf"],
                "the unreadable piece is saved as missing before the later failure")
    flaky.set(false)
    early = await ThoughtPipeline.process(try unwrapOrFail(store.load(early.id), "early reloads"), store: store, engine: "fake", transcribe: failsLast,
                                          readable: { ThoughtAudio.duration($0) != nil }, writer: echoing, changed: { _ in })
    try require(early.status == .done && early.organized?.notes.contains { $0.contains("1/3") } == true,
                "after the retry the memos still say piece 1 was missing")

    let defaults = UserDefaults(suiteName: "darvis-thought-check-\(UUID())")!
    try require(ThoughtShortcut.load(defaults) == ThoughtShortcut.standard && ThoughtShortcut.standard.display == "⌃⌥R", "default ⌃⌥R")
    let f6 = TalkShortcut(keyCode: 97, modifiers: 0, key: "F6")
    ThoughtShortcut.save(f6, defaults)
    try require(ThoughtShortcut.load(defaults) == f6 && defaults.string(forKey: ThoughtShortcut.storageKey) != nil, "a chosen key is stored")
    ThoughtShortcut.save(ThoughtShortcut.standard, defaults)
    try require(defaults.string(forKey: ThoughtShortcut.storageKey) == nil, "기본값 removes the stored key")
    let talk = [TalkShortcut.Role.voice.standard, TalkShortcut.Role.point.standard]
    let textGrab = TalkShortcut(keyCode: 19, modifiers: TalkShortcut.command | TalkShortcut.shift, key: "2")
    try require(ThoughtShortcut.refusal(ThoughtShortcut.standard, talk: talk, textGrab: textGrab) == nil, "⌃⌥R is allowed")
    try require(ThoughtShortcut.refusal(TalkShortcut(modifiers: TalkShortcut.control | TalkShortcut.option), talk: talk, textGrab: textGrab) != nil,
                "a modifier-only pair (the talk hold) is refused")
    try require(ThoughtShortcut.refusal(textGrab, talk: talk, textGrab: textGrab)?.contains("화면 글자 복사") == true, "the grab key is refused")
    try require(ThoughtShortcut.refusal(ThoughtShortcut.stop, talk: talk, textGrab: textGrab)?.contains("멈추기") == true, "⌃⌥S is refused")
    try require(ThoughtShortcut.refusal(TalkShortcut.legacyLetter, talk: talk + [TalkShortcut.legacyLetter], textGrab: textGrab) != nil,
                "a letter talk key (⌃⌥D fallback) is refused")
    try require(ThoughtShortcut.refusal(TalkShortcut(keyCode: 15, modifiers: TalkShortcut.shift, key: "R"), talk: talk, textGrab: textGrab) != nil,
                "shift-only steals typing")
    var detector = ModifierHoldDetector(pairs: [.voice: TalkShortcut.control | TalkShortcut.option, .point: TalkShortcut.control | TalkShortcut.shift])
    try require(detector.flagsChanged(TalkShortcut.control | TalkShortcut.option, at: 0) == .arm(.voice), "⌃⌥ down arms the talk hold")
    try require(detector.keyDown(at: 0.08) == .cancel, "R within 200 ms cancels the talk hold")
    try require(detector.tick(at: 0.3) == nil && !detector.isActive, "so ⌃⌥R never starts listening")
    try require(detector.flagsChanged(0, at: 0.4) == nil && detector.flagsChanged(TalkShortcut.control | TalkShortcut.option, at: 0.5) == .arm(.voice),
                "after release the talk hold works again")

    let readOnly = try store.create()
    let readOnlyFolder = store.folder(readOnly.id)
    try Data().write(to: readOnlyFolder.appendingPathComponent("segment-000.caf"))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnlyFolder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyFolder.path) }
    try require((try? store.save(readOnly)) == nil, "a 0500 folder refuses the save") // pattern-ok:
    let seen = LockedBox<[ThoughtRecord]>([])
    let unsavedResult = await ThoughtPipeline.transcribe(readOnly, store: store, engine: "fake", transcribe: { _ in ThoughtPieceText(text: "저장 실패 시험") },
                                                         changed: { r in seen.mutate { $0.append(r) } })
    try require(unsavedResult.transcript == "저장 실패 시험", "the transcript stays in memory when the save fails")
    try require(unsavedResult.saveError?.hasPrefix("저장하지 못했어요") == true, "the record says it was not saved")
    try require(seen.value.contains { $0.saveError != nil }, "changed sees the failed save")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnlyFolder.path)
    var again = unsavedResult
    try require(store.saveReporting(&again) && again.saveError == nil, "a later good save clears saveError")
    let resaved = store.load(readOnly.id)
    try require(resaved?.transcript == "저장 실패 시험" && resaved?.saveError == nil, "the good save is on disk without saveError")
    print("THOUGHT-SAVE-FAIL-OK")

    let stuckStore = ThoughtStore(root: root.appendingPathComponent("recover-save-fail", isDirectory: true))
    let stuck = try stuckStore.create()
    let stuckFolder = stuckStore.folder(stuck.id)
    let stuckJSON = stuckFolder.appendingPathComponent(ThoughtStore.recordName)
    let stuckPiece = stuckFolder.appendingPathComponent("segment-000.caf")
    try Data("piece left by the crash".utf8).write(to: stuckPiece)
    let jsonBefore = try Data(contentsOf: stuckJSON), pieceBefore = try Data(contentsOf: stuckPiece)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stuckFolder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stuckFolder.path) }
    let refused = stuckStore.recoverInterrupted()
    try require(!refused.contains { $0.id == stuck.id }, "a record whose save fails is not reported as recovered")
    try require((try? Data(contentsOf: stuckJSON)) == jsonBefore && stuckStore.load(stuck.id)?.status == .recording,
                "thought.json is unchanged and still says recording after the failed recovery")
    try require((try? Data(contentsOf: stuckPiece)) == pieceBefore, "the audio piece stays with the same bytes")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stuckFolder.path)
    let retried = try unwrapOrFail(stuckStore.recoverInterrupted().first { $0.id == stuck.id }, "the next launch recovers the record once it can be written")
    try require(retried.status == .interrupted && retried.segments == ["segment-000.caf"], "the retry marks it interrupted with its piece")
    let retriedOnDisk = stuckStore.load(stuck.id)
    try require(retriedOnDisk?.status == .interrupted && retriedOnDisk?.segments == ["segment-000.caf"], "the recovered record is on disk")
    try require(stuckStore.all().allSatisfy { $0.status != .recording }, "no record is left recording")
    print("THOUGHT-RECOVER-SAVE-FAIL-OK")

    let oldJSON = """
    {"id":"6F1C2D3E-4A5B-4C6D-8E7F-901234567890","startedAt":"2026-10-01T09:00:00Z","duration":42,"status":"done",
     "segments":["segment-000.caf","segment-001.caf"],"segmentTexts":["첫 생각",""],"transcript":"첫 생각"}
    """
    let oldDecoder = JSONDecoder()
    oldDecoder.dateDecodingStrategy = .iso8601
    let old = try oldDecoder.decode(ThoughtRecord.self, from: Data(oldJSON.utf8))
    try require(old.saveError == nil && old.transcript == "첫 생각" && old.status == .done, "an old thought.json decodes with no saveError")
    print("THOUGHT-SAVE-OLD-JSON-OK")
    try await thoughtWordRows(store: store)
    print("THOUGHT_MEMO_CHECK_OK")
}

private func thoughtWordRows(store: ThoughtStore) async throws {
    var record = try store.create()
    let names = ["segment-000.caf", "segment-001.caf", "segment-002.caf", "segment-003.caf"]
    for name in names { try Data("piece".utf8).write(to: store.folder(record.id).appendingPathComponent(name)) }
    record.status = .interrupted
    let lengths: [String: TimeInterval] = ["segment-000.caf": 30, "segment-001.caf": 30, "segment-002.caf": 12.5]
    let failThird = LockedBox(true)
    let calls = LockedBox<[String]>([])
    let timed: ThoughtPipeline.Transcribe = { url in
        calls.mutate { $0.append(url.lastPathComponent) }
        switch url.lastPathComponent {
        case "segment-000.caf":
            return ThoughtPieceText(text: "오늘은 노치", words: [ThoughtWord(text: " 노치", start: 1.4, end: 1.9),
                                                                 ThoughtWord(text: " 오늘은 ", start: 0.5, end: 1.2)])
        case "segment-001.caf":
            return ThoughtPieceText(text: "타이밍 없는 조각", words: nil)
        default:
            if failThird.value { throw DarvisError.transport("Studio 끊김") }
            return ThoughtPieceText(text: "마지막 조각", words: [
                ThoughtWord(text: "마지막", start: 0.2, end: 0.6),
                ThoughtWord(text: "조각", start: 12.4, end: 13.2),
                ThoughtWord(text: "넘침", start: 12.9, end: 13.5),
                ThoughtWord(text: "음수", start: -0.1, end: 0.2),
                ThoughtWord(text: "거꾸로", start: 5, end: 4),
                ThoughtWord(text: "숫자아님", start: .nan, end: 1),
                ThoughtWord(text: "멀리", start: 13.1, end: 13.4),
                ThoughtWord(text: "  ", start: 2, end: 2.1),
            ])
        }
    }
    let silent: @Sendable (URL) -> Bool = { $0.lastPathComponent == "segment-003.caf" }
    let measured: @Sendable (URL) -> TimeInterval? = { lengths[$0.lastPathComponent] ?? 4 }
    var words = await ThoughtPipeline.transcribe(record, store: store, engine: "fake", transcribe: timed, isSilent: silent,
                                                 duration: measured, changed: { _ in })
    try require(words.status == .transcribeFailed && words.segmentWords?.count == 4, "word timings stay aligned with the pieces")
    try require(words.segmentWords?[0] == [ThoughtWord(text: "오늘은", start: 0.5, end: 1.2), ThoughtWord(text: "노치", start: 1.4, end: 1.9)],
                "a piece's words are stored trimmed and sorted by start")
    try require(words.segmentWords?[1] == .some(nil) && words.segmentTexts[1] == "타이밍 없는 조각", "text without timings keeps words nil")
    try require(words.segmentDurations?[0] == 30 && words.segmentDurations?[1] == 30, "each piece's measured length is stored")
    try require(store.load(words.id)?.segmentWords?[0]?.count == 2, "the words are on disk before the failure")
    failThird.set(false)
    calls.set([])
    words = await ThoughtPipeline.transcribe(words, store: store, engine: "fake", transcribe: timed, isSilent: silent,
                                             duration: measured, changed: { _ in })
    try require(calls.value == ["segment-002.caf"], "the retry writes down only the missing piece")
    try require(words.segmentWords?[0]?.count == 2 && words.segmentWords?[1] == .some(nil), "the retry keeps the earlier pieces' words")
    try require(words.segmentWords?[2] == [ThoughtWord(text: "마지막", start: 0.2, end: 0.6), ThoughtWord(text: "조각", start: 12.4, end: 12.5),
                                           ThoughtWord(text: "넘침", start: 12.5, end: 12.5)],
                "bad timings are dropped and the rest clamped into the piece (12.5 s)")
    try require(words.segmentWords?[3] == [] && words.segmentDurations == [30, 30, 12.5, 4], "a silent piece gets no words and its length")
    let reloaded = try unwrapOrFail(store.load(words.id), "the timed record reloads")
    try require(reloaded.segmentWords == words.segmentWords && reloaded.segmentDurations == words.segmentDurations, "word timings survive a reload")
    print("THOUGHT-WORDS-STORED-OK")

    let oldJSON = """
    {"id":"7A1C2D3E-4A5B-4C6D-8E7F-901234567890","startedAt":"2026-10-01T09:00:00Z","duration":42,"status":"done",
     "segments":["segment-000.caf"],"segmentTexts":["첫 생각"],"transcript":"첫 생각"}
    """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let old = try decoder.decode(ThoughtRecord.self, from: Data(oldJSON.utf8))
    try require(old.segmentWords == nil && old.segmentDurations == nil && old.transcript == "첫 생각", "an old thought.json without word keys still loads")
    try require(ThoughtTimeline(record: old, durations: [42]).words.isEmpty && ThoughtTimeline(record: old, durations: [42]).index(at: 3) == nil,
                "an old record has no timed words")
    print("THOUGHT-WORDS-OLD-OK")

    var three = ThoughtRecord()
    three.status = .done
    three.segments = ["segment-000.caf", "segment-001.caf", "segment-002.caf"]
    three.segmentTexts = ["가 나", "중간", "다 라"]
    three.segmentWords = [[ThoughtWord(text: "가", start: 1, end: 1.5), ThoughtWord(text: "나", start: 29, end: 29.8)], nil,
                          [ThoughtWord(text: "다", start: 0.5, end: 1), ThoughtWord(text: "라", start: 12, end: 12.5)]]
    three.segmentDurations = [30, 30, 12.5]
    let timeline = ThoughtTimeline(record: three, durations: [30, 30, 12.5])
    try require(timeline.words.map(\.start) == [1, 29, 60.5, 72] && timeline.words.map(\.end) == [1.5, 29.8, 61, 72.5]
                && timeline.words.map(\.piece) == [0, 0, 2, 2], "global word times use the earlier pieces' lengths")
    try require(timeline.offsets == [0, 30, 60] && timeline.total == 72.5, "piece offsets and the total")
    let expected: [(Double, Int?)] = [(0.5, nil), (1.2, 0), (28.9, 0), (29.9, 1), (30.5, nil), (59.9, nil), (60.2, nil), (61, 2), (72.4, 3), (72.6, nil)]
    for (time, index) in expected {
        let got = timeline.index(at: time)
        try require(got == index, "index(at: \(time)) is \(index.map(String.init) ?? "nil") (got \(got.map(String.init) ?? "nil"))")
    }
    try require(timeline.start(of: 2) == 60.5 && timeline.start(of: timeline.index(at: 61) ?? 0) == 60.5, "a click on 다 seeks to 60.5 s")
    let short = ThoughtTimeline.words(three, durations: [30])
    try require(short.map(\.start) == [1, 29, 30.5, 42], "a missing duration counts as 0")
    var backwards = three
    backwards.segmentWords?[1] = [ThoughtWord(text: "뒤로", start: 0.1, end: 0.2)]
    try require(ThoughtTimeline.words(backwards, durations: [10, 30, 12.5]).map(\.text) == ["가", "나", "다", "라"],
                "a word starting before the previous kept word is dropped (starts never go back)")
    try require(ThoughtWords.clean([ThoughtWord(text: "a", start: 3, end: 3.4), ThoughtWord(text: "b", start: 1, end: 1.2)], duration: 0.4).isEmpty,
                "words past the piece length + 0.5 s are dropped")
    print("THOUGHT-WORDS-TIMELINE-OK")
}

private extension Result {
    var isFailure: Bool { if case .failure = self { return true }; return false }
}
