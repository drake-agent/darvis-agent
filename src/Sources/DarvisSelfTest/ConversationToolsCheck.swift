import Foundation
import DarvisCore
import DarvisHost

struct CodexReply {
    let executable: URL
    var tools: ConversationTools = .init()

    func reply(_ prompt: String, context: [ConversationMessage]) async throws -> String {
        let server = CodexConversationServer(executable: executable, tools: tools)
        do {
            let answer = try await server.turn(chain: UUID(), prompt: prompt, history: context, effort: "low", onDelta: { _ in })
            await server.stop()
            return answer
        } catch {
            await server.stop()
            throw error
        }
    }
}

extension SelfTest {
    static func conversationToolsCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-conversation-tools-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try weatherCheck()
        try await weatherFastPathCheck(root: root)
        try await toolDispatchCheck()
        try replyLanguageOverrideCheck()
        try spokenAnswerCheck()
        try await lunaToolProtocolCheck(root: root)
        try await conversationConfirmationCheck(root: root)
        print("DARVIS_CONVERSATION_TOOLS_OK")
    }

    static func approvalRaceCheck(duringDrain: Bool = false) async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-approval-race-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = try fakeLuna(root: root, scenario: "confirm", log: root.appendingPathComponent("confirm.log"))
        let calls = CallLog()
        let tools = ConversationTools(confirmationWindow: 60) { call in await calls.record("\(call)"); return "입력 완료" }
        let lateTimeouts = CallLog()
        for (mode, ended) in [("accept", false), ("decline", false), ("accept", true), ("decline", true)] {
            let label = ended ? "\(mode), turn ended first" : mode
            let store = try TaskStore(directory: root.appendingPathComponent(ended ? "\(mode)-ended" : mode))
            let conversation = LocalConversation(responder: { prompt, context, _, _ in
                try await CodexReply(executable: script, tools: tools).reply(prompt, context: context)
            }, weather: { _ in throw DarvisError.invalidRequest })
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation,
                                  approvalDirectory: root.appendingPathComponent(ended ? "\(mode)-ended" : mode))
            let before = await calls.entries.count
            let task = try await host.submit(.init(kind: .conversation, prompt: "텍스트 편집기에 인사 써 줘", target: "Darvis"))
            var waiting: TaskRecord?
            for _ in 0..<500 {
                if let record = await store.get(task.id), record.status == .awaitingApproval, record.pendingApproval != nil {
                    waiting = record
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let waiting, let approval = waiting.pendingApproval else { throw CheckError.failed("conversation approval not raised (\(mode))") }
            let taskID = task.id
            let approvalID = approval.id
            let drain = duringDrain ? Task { try await host.withMigrationDrain(timeout: .seconds(20)) { _ in true } } : nil
            if duringDrain { try await drainWait { await host.migrationDraining } }
            await host.setAfterApprovalClaimed {
                await host.expireConversationApprovalForTesting(taskID, approvalID: approvalID)
                guard ended else { return }
                for _ in 0..<500 {
                    if await store.get(taskID)?.status.isTerminal == true, await !host.conversationTaskLiveForTesting(taskID) { return }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                await lateTimeouts.record("\(mode)")
            }
            let decision: CodexApprovalDecision = mode == "accept" ? .accept : .decline
            let submission = CodexApprovalSubmission(approval: approval, decision: decision)
            let decided: TaskRecord
            do { decided = try await host.decideApproval(task.id, submission: submission) }
            catch {
                await host.setAfterApprovalClaimed(nil)
                throw CheckError.failed("\(label): a decision the expiry handed off is refused (\(error))")
            }
            await host.setAfterApprovalClaimed(nil)
            if ended { try require(await !lateTimeouts.entries.contains(mode), "\(label): the handed-off turn ended within 10 s") }
            try require(decided.approvalHistory?.contains { $0.submission.approvalID == approvalID && $0.submission.decision == decision } == true,
                        "\(label): claim stays recorded when expiry runs in the same window")
            let finished = try await conversationResult(store, host: host, id: task.id, attempts: 1_000)
            if let drain { try require(try await drain.value, "\(label): drain permits the existing decision and waits for its final response") }
            let executed = await calls.entries.count - before
            let entry = finished.approvalHistory?.first { $0.submission.requestID == submission.requestID }
            try require(entry?.sentAt != nil && entry?.lapsed != true, "\(label): the delivered decision is recorded as sent, not lapsed")
            if mode == "accept" {
                try require(finished.status == .completed && finished.result == "성공: 입력 완료" && executed == 1
                            && finished.result?.hasPrefix("실패: 확인 시간이 지났어요") != true,
                            "\(label): accept still executes when expiry wins the gate after the claim")
            } else {
                try require(finished.status == .completed && finished.result?.hasPrefix("실패: 사용자가 거절했어요") == true && executed == 0,
                            "\(label): decline still blocks execution when expiry wins the gate after the claim")
            }
        }
        if !duringDrain {
            try await standingAfterTurnCheck(root: root.appendingPathComponent("standing"))
            try await standingDuringFailedEndCheck(root: root.appendingPathComponent("standing-failed"))
        }
        print("APPROVAL_RACE_OK")
    }

    private static func standingAfterTurnCheck(root: URL) async throws {
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: root)
        var press = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget, reason: "r")
        press.standing = CallApproval.binding(action: "press", bundleID: "com.apple.iWork.Numbers", label: "새 문서")
        try require(CallApproval.offersStanding(press), "the standing fixture offers option 2")
        var record = TaskRecord(kind: .conversation, title: "끝난 대화", prompt: "끝난 대화", target: "Darvis", status: .completed)
        record.pendingApproval = press
        await host.noteConversationDecisionForTesting(record, submission: .init(approval: press, decision: .acceptForSession))
        try require(await host.conversationStandingForTesting(record.id).isEmpty,
                    "a standing allow recorded after the turn ended does not outlive it")
    }

    private static func standingDuringFailedEndCheck(root: URL) async throws {
        let store = try TaskStore(directory: root)
        let conversation = LocalConversation(responder: { _, _, _, _ in throw DarvisError.unsupported("답변 생성 실패") },
                                             weather: { _ in throw DarvisError.invalidRequest })
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root)
        var press = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget, reason: "r")
        press.standing = CallApproval.binding(action: "press", bundleID: "com.apple.iWork.Numbers", label: "새 문서")
        let seen = CallLog()
        TimingFaults.shared.setHooks(hold: { point, id in
            guard point == "host.execute.failed", var record = await store.get(id) else { return }
            record.pendingApproval = press
            await host.noteConversationDecisionForTesting(record, submission: .init(approval: press, decision: .acceptForSession))
            await seen.record(await host.conversationStandingForTesting(id).isEmpty ? "none" : "added")
        }, note: nil)
        defer { TimingFaults.shared.setHooks(hold: nil, note: nil) }
        let task = try await host.submit(.init(kind: .conversation, prompt: "숫자 앱에서 새 문서 눌러 줘", target: "Darvis"))
        for _ in 0..<500 {
            if await store.get(task.id)?.status.isTerminal == true, await !host.conversationTaskLiveForTesting(task.id) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(await seen.entries == ["added"], "the late decision lands while the failed turn is still live (\(await seen.entries))")
        try require(await store.get(task.id)?.status == .failed, "the turn ended failed")
        try require(await host.conversationStandingForTesting(task.id).isEmpty,
                    "a standing allow added while the failed turn saved its end is gone after the teardown")
    }

    private static let weatherFixture = #"{"current":{"time":"2026-09-23T23:15","temperature_2m":19.7,"apparent_temperature":22.7,"precipitation":0.00,"weather_code":0},"daily":{"time":["2026-09-23","2026-09-24"],"weather_code":[2,3],"temperature_2m_max":[26.8,24.4],"temperature_2m_min":[17.1,17.1],"precipitation_probability_max":[25,0]}}"#

    private static func weatherCheck() throws {
        let report = try Weather.parse(Data(weatherFixture.utf8), place: "서울")
        try require(report.temperature == 19.7 && report.apparent == 22.7 && report.code == 0 && report.today.high == 26.8
                    && report.today.low == 17.1 && report.today.rainChance == 25 && report.tomorrow?.code == 3 && report.tomorrow?.rainChance == 0,
                    "Open-Meteo current, today and tomorrow fields parse")
        let json = try JSONSerialization.jsonObject(with: Data(report.json.utf8)) as? [String: Any]
        try require(json?["place"] as? String == "서울" && json?["source"] as? String == "Open-Meteo"
                    && (json?["now"] as? [String: Any])?["condition"] as? String == "맑음", "weather tool output is compact labelled JSON")
        for bad in ["{}", #"{"current":{"temperature_2m":"hot"},"daily":{}}"#, "not json"] {
            do { _ = try Weather.parse(Data(bad.utf8), place: "서울"); throw CheckError.failed("malformed weather accepted") }
            catch is CheckError { throw CheckError.failed("malformed weather accepted") } catch {}
        }
        try require(Weather.label(0) == ("맑음", "맑아요") && Weather.label(3).noun == "흐림" && Weather.label(63).noun == "비"
                    && Weather.label(95).noun == "뇌우" && Weather.label(73).noun == "눈" && Weather.label(42).noun == "알 수 없는 날씨",
                    "WMO weather codes have Korean labels")
        try require(Weather.sentence(report, tomorrow: false, roll: 2) == "서울은 맑고 딱 좋아요, 지금 20도예요. 내일 아침은 17도, 낮엔 24도예요."
                    && Weather.sentence(report, tomorrow: false, roll: 0)?.hasSuffix(" 우산은 내일 쉬는 날이에요.") == true
                    && Weather.sentence(report, tomorrow: false, roll: 1)?.hasSuffix(" 비 소식은 없어요.") == true,
                    "late-evening weather leads with feel, looks at tomorrow morning, and sometimes adds a light remark")
        try require(Weather.sentence(report, tomorrow: true, roll: 2) == "내일 서울은 흐리고 딱 좋아요, 아침 17도에 낮 24도예요.",
                    "tomorrow weather sentence")
        let hourly = #"{"current":{"time":"2026-09-25T11:00","temperature_2m":22.0,"apparent_temperature":23.4,"precipitation":0.0,"weather_code":2},"hourly":{"time":["2026-09-25T10:00","2026-09-25T11:00","2026-09-25T12:00","2026-09-25T13:00","2026-09-25T14:00"],"precipitation_probability":[90,0,2,28,63]},"daily":{"time":["2026-09-25","2026-09-26"],"weather_code":[53,51],"temperature_2m_max":[26.1,26.1],"temperature_2m_min":[17.6,18.0],"precipitation_probability_max":[95,31]}}"#
        let noon = try Weather.parse(Data(hourly.utf8), place: "서울")
        try require(noon.rainFrom == "2026-09-25T14:00" && noon.hourlyChecked && noon.localTime == "2026-09-25T11:00",
                    "hourly rain start skips past hours and finds the first 50%+ hour")
        try require(Weather.sentence(noon, tomorrow: false, roll: 0) == "서울은 구름이 조금 끼고 딱 좋아요, 지금 22도예요. 오후엔 26도까지 올라요. 오후 2시쯤부터 비 소식이 있으니 우산 챙기세요.",
                    "morning weather says when the rain starts")
        let noonJSON = try JSONSerialization.jsonObject(with: Data(noon.json.utf8)) as? [String: Any]
        try require(noonJSON?["rain_likely_from"] as? String == "2026-09-25T14:00" && noonJSON?["local_time"] as? String == "2026-09-25T11:00",
                    "weather tool output tells the model when rain starts")
        var dry = noon; dry.rainFrom = nil
        try require(Weather.sentence(dry, tomorrow: false, roll: 2) == "서울은 구름이 조금 끼고 딱 좋아요, 지금 22도예요. 오후엔 26도까지 올라요.",
                    "a dry next 24 hours ignores the earlier daily rain chance")
        var pouring = noon; pouring.code = 63; pouring.rainFrom = "2026-09-25T11:00"
        try require(Weather.sentence(pouring, tomorrow: false, roll: 0)?.hasSuffix("우산 꼭 챙기세요.") == true, "rain now asks for an umbrella")
        var soon = noon; soon.rainFrom = "2026-09-25T11:00"
        try require(Weather.sentence(soon, tomorrow: false, roll: 0)?.hasSuffix("곧 비가 올 것 같으니 우산 챙기세요.") == true, "rain this hour says soon")
        var dawn = noon; dawn.localTime = "2026-09-25T01:10"; dawn.rainFrom = "2026-09-26T08:00"
        try require(Weather.sentence(dawn, tomorrow: false, roll: 0) == "서울은 구름이 조금 끼고 딱 좋아요, 지금 22도예요. 낮엔 26도까지 올라요. 내일 오전 8시쯤부터 비 소식이 있으니 우산 챙기세요.",
                    "small hours look at the coming day and name tomorrow's rain hour")
        var cold = report; cold.place = "도쿄"; cold.temperature = -3.24; cold.apparent = -8; cold.today.rainChance = nil
        try require(Weather.sentence(cold, tomorrow: false, roll: 0) == "도쿄는 맑고 추워요, 지금 영하 3도예요. 내일 아침은 17도, 낮엔 24도예요. 겉옷은 협상 불가예요.",
                    "below-zero, particle and missing rain chance wording")
        let places = #"{"results":[{"name":"Pusan","latitude":36.38,"longitude":128.36},{"name":"부산광역시","latitude":35.1,"longitude":129.0,"population":3285147},{"name":"Busano","latitude":45.3,"longitude":7.6,"population":1467}]}"#
        try require(try Weather.bestPlace(Data(places.utf8), query: "Busan").name == "부산광역시", "geocoding keeps the most populous real place")
        do { _ = try Weather.bestPlace(Data(#"{"results":[{"name":"강남","latitude":35.4,"longitude":126.5}]}"#.utf8), query: "강남"); throw CheckError.failed("unpopulated village accepted") }
        catch is CheckError { throw CheckError.failed("unpopulated village accepted") } catch {}
        try require(Weather.knownPlace("서울")?.latitude == 37.5665 && Weather.knownPlace("부산광역시")?.name == "부산", "Korean city names bypass unreliable geocoding")
        let positives: [(String, String, Bool)] = [
            ("서울 지금 날씨 어때?", "서울", false), ("내일 부산 날씨 어때?", "부산", true), ("부산은 내일 날씨 어때요?", "부산", true),
            ("오늘 날씨", "", false), ("날씨 알려줘", "", false), ("지금 몇 도야?", "", false), ("내일 비 와?", "", true),
            ("우산 챙겨야 해?", "", false), ("오늘 추워?", "", false), ("밖에 더워요?", "", false), ("제주 기온 알려줘", "제주", false),
            ("What's the weather in Tokyo tomorrow?", "tokyo", true), ("weather", "", false), ("Is it going to rain today?", "", false)]
        for (prompt, location, tomorrow) in positives {
            let question = Weather.question(prompt)
            try require(question?.location == location && question?.tomorrow == tomorrow, "weather fast path: \(prompt)")
        }
        for prompt in ["날씨 앱 열어줘", "오늘 날씨를 영어로 번역해줘", "오늘은 날씨가 좋아요.를 영어로 번역해 줘", "날씨가 좋아서 산책하고 싶은데 어디 갈까?",
                       "비 오는 날 듣기 좋은 노래 추천해줘", "우산 어디서 사?", "추워서 감기 걸렸어", "물 끓는 점은 몇 도야?", "체온 몇 도야?",
                       "weather app 열어줘", "오늘 원달러 환율 얼마야?", "노트 앱 열어줘", "영어로 날씨 알려줘"] {
            try require(Weather.question(prompt) == nil, "not the weather fast path: \(prompt)")
        }
    }

    private static func weatherFastPathCheck(root: URL) async throws {
        let log = CallLog()
        let conversation = LocalConversation(responder: { prompt, context, _, _ in
            await log.record("responder:\(prompt)|\(context.map(\.text).joined(separator: "|"))"); return "모델 답변"
        }, weather: { location in
            await log.record("weather:\(location)")
            guard location != "없는곳" else { throw DarvisError.unsupported("위치를 찾지 못했어요.") }
            return try Weather.parse(Data(weatherFixture.utf8), place: location.isEmpty ? "서울" : location)
        })
        let now = try await conversation.reply(to: "서울 지금 날씨 어때?", context: [])
        var entries = await log.entries
        try require(now.hasPrefix("서울은 맑고 딱 좋아요, 지금 20도예요. 내일 아침은 17도, 낮엔 24도예요.") && entries == ["weather:서울"],
                    "weather question answers from the weather lookup without the model")
        let tomorrow = try await conversation.reply(to: "내일 부산 날씨 어때?", context: [])
        entries = await log.entries
        try require(tomorrow.hasPrefix("내일 부산은 흐리고 딱 좋아요") && entries.last == "weather:부산", "tomorrow question uses the named city and tomorrow's forecast")
        let mixed = try await conversation.reply(to: "날씨 앱 열어줘", context: [])
        entries = await log.entries
        try require(mixed == "모델 답변" && entries.last == "responder:날씨 앱 열어줘|", "mixed request goes to the model")
        let failed = try await conversation.reply(to: "없는곳 날씨 어때?", context: [])
        entries = await log.entries
        try require(failed == "모델 답변" && entries.suffix(2) == ["weather:없는곳", "responder:없는곳 날씨 어때?|"], "weather lookup failure falls through to the model")
        let store = try TaskStore(directory: root.appendingPathComponent("weather-store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root.appendingPathComponent("weather-store"))
        let first = try await host.submit(.init(kind: .conversation, prompt: "오늘 날씨 알려줘", target: "Darvis"))
        let answered = try await conversationResult(store, host: host, id: first.id)
        let next = try await host.followUp(first.id, text: "그럼 뭐 입을까?", requestID: UUID())
        _ = try await conversationResult(store, host: host, id: next.id)
        entries = await log.entries
        try require(answered.status == .completed && entries.last == "responder:그럼 뭐 입을까?|오늘 날씨 알려줘|\(answered.result ?? "-")",
                    "fast-path answer is recorded as conversation context for the follow-up")
    }

    private static func replyLanguageOverrideCheck() throws {
        try require(ConversationPrompting.replyLanguage(for: "Why are whales not fish? Answer in Korean in one sentence.") == "Korean"
                    && ConversationPrompting.replyLanguage(for: "Translate good morning into Korean") == "Korean"
                    && ConversationPrompting.replyLanguage(for: "What's the weather in Seoul?") == "English"
                    && ConversationPrompting.replyLanguage(for: "Is Korean food spicy?") == "English"
                    && ConversationPrompting.replyLanguage(for: "Hello를 한국어로 번역해 줘") == "Korean",
                    "an English request that names Korean gets a Korean reply")
        print("PASS: an English request that names Korean gets a Korean reply")
    }

    private static func spokenAnswerCheck() throws {
        let cited = "1달러에 약 1,370원이에요. 은행 환전가는 달라요. [Hamariweb 환율 조회](https://hamariweb.com/finance/forex/usd-to-krw-rate/)"
        try require(ConversationPrompting.spoken(cited) == "1달러에 약 1,370원이에요. 은행 환전가는 달라요.", "trailing citation links are not read aloud")
        try require(ConversationPrompting.spoken("**연합뉴스** 기준 [1,364원](https://example.com/a)이에요.") == "연합뉴스 기준 1,364원이에요.",
                    "inline links keep their text and bold markers drop")
        try require(ConversationPrompting.spoken("자세한 건 https://example.com/x 에 있어요.") == "자세한 건 에 있어요.", "bare URLs are removed")
        try require(ConversationPrompting.spoken("열었어요.") == "열었어요.", "plain answers are unchanged")
        print("PASS: spoken answers drop links, URLs and bold markers")
    }

    private static func toolNameContractCheck() throws {
        let catalog = ConversationToolCatalog.all.map(\.name), schemas = ConversationTools.allDefinitionNames
        try require(Set(catalog).count == catalog.count, "catalog names a tool twice")
        try require(Set(schemas).count == schemas.count, "two schemas share a tool name")
        try require(Set(catalog) == Set(schemas), "catalog vs schemas differ: catalog only \(Set(catalog).subtracting(schemas).sorted()), schemas only \(Set(schemas).subtracting(catalog).sorted())")
        func handled(_ name: String) -> Bool {
            do { _ = try ConversationTools.parse(name, arguments: [String: Any](), allowComputer: true); return true }
            catch DarvisError.unsupported(let line) where line == ConversationTools.unregisteredTool { return false }
            catch { return true }
        }
        let unhandled = catalog.filter { !handled($0) }
        try require(unhandled.isEmpty, "catalog tools parse does not handle: \(unhandled)")
        try require(!handled("no_such_tool") && !handled("open_any_app_x"), "parse handles a name outside the catalog")
        print("PASS: catalog, schemas and parse name the same \(catalog.count) tools")
    }

    private static func toolDispatchCheck() async throws {
        try require(ConversationTools.names == ["get_weather", "read_page", "open_app", "open_in_browser", "calculate", "current_apps",
                                                "hide_app", "read_chrome_tab", "textedit_new_document", "textedit_write", "remember", "forget", "recall",
                                                "arrange_windows", "start_mission", "dasks_turns", "dasks_status", "dasks_ready", "dasks_doing",
                                                "dasks_create_card", "dasks_steer", "dasks_stop_card", "dasks_reprioritize", "dasks_handoff"], "registered tool allowlist")
        let valid: [(String, Any?, ConversationToolCall)] = [
            ("get_weather", ["location": "부산"], .weather("부산")), ("get_weather", #"{"location":""}"#, .weather("")),
            ("read_page", ["url": "https://www.example.org/a"], .readPage(URL(string: "https://www.example.org/a")!)),
            ("open_app", ["app": "Notes"], .openApp(.notes)), ("hide_app", ["app": "Safari"], .hide(.safari)),
            ("open_in_browser", ["browser": "chrome", "operation": "search", "value": "원달러 환율"], .openBrowser(.init(browser: .chrome, operation: .search, value: "원달러 환율"))),
            ("current_apps", ["mode": "list"], .appState(.list)), ("read_chrome_tab", nil, .readChromeTab),
            ("textedit_new_document", [String: Any](), .newDocument), ("textedit_write", ["text": "첫 줄\n둘째 줄"], .write("첫 줄\n둘째 줄"))]
        for (tool, arguments, expected) in valid {
            try require(try ConversationTools.parse(tool, arguments: arguments) == expected, "tool arguments decode: \(tool)")
        }
        guard case .calculate(let result) = try ConversationTools.parse("calculate", arguments: ["expression": "(12 + 3) / 5"]), result.value == "3" else {
            throw CheckError.failed("calculate tool uses the Darvis calculator")
        }
        let invalid: [(String, Any?)] = [
            ("shell", ["command": "ls"]), ("exec", nil), ("get_weather", ["location": "서울", "extra": true]), ("get_weather", "[1]"),
            ("read_page", ["url": "http://example.com"]), ("read_page", ["url": "https://192.168.0.1/"]), ("read_page", ["url": "https://localhost/"]),
            ("open_app", ["app": "Terminal"]), ("open_app", ["app": "notes"]), ("open_in_browser", ["browser": "chrome", "operation": "interact", "value": "x"]),
            ("open_in_browser", ["browser": "firefox", "operation": "search", "value": "x"]), ("open_in_browser", ["browser": "chrome", "operation": "openPage", "value": "file:///etc/passwd"]),
            ("calculate", ["expression": "rm -rf /"]), ("current_apps", ["mode": "quit"]), ("current_apps", ["mode": "hide"]),
            ("textedit_write", ["text": "password=synthetic-test-only"]), ("textedit_write", ["text": "bell\u{07}"]), ("textedit_write", ["text": "  "]),
            ("textedit_write", ["text": String(repeating: "가", count: 3_000)]), ("read_chrome_tab", ["tab": 1])]
        for (tool, arguments) in invalid {
            do { _ = try ConversationTools.parse(tool, arguments: arguments); throw CheckError.failed("invalid tool call accepted: \(tool)") }
            catch is CheckError { throw CheckError.failed("invalid tool call accepted: \(tool)") } catch {}
        }
        print("PASS: unregistered tools and invalid arguments are rejected by the direct-command validators")
        try toolNameContractCheck()
        let tools = ConversationTools()
        for call in [ConversationToolCall.readChromeTab, .newDocument, .write("안녕")] {
            guard let approval = await tools.approval(for: call) else { throw CheckError.failed("confirmed tool lacks approval") }
            try approval.validate()
            let reason = call == .readChromeTab ? ChromeTabConsent.conversationReason : "Darvis 대화에서 요청한 동작이에요."
            try require(approval.kind == .browser && approval.reason == reason && approval.files.isEmpty
                        && abs(approval.expiresAt.timeIntervalSinceNow - 60) < 2, "confirmed tool uses a validated .browser approval: \(approval.command ?? "")")
        }
        try require(await tools.approval(for: .readChromeTab).map(ChromeTabConsent.isRead) == true,
                    "the Chrome tool's confirmation comes from the shared tab-read check")
        let written = await tools.approval(for: .write("안녕"))
        try require(written?.command == "텍스트 편집기에 입력: 안녕" && written?.cwd == "텍스트 편집기",
                    "approval shows the exact text and target app")
        for call in [ConversationToolCall.weather(""), .openApp(.notes), .appState(.frontmost), .hide(.notes), .readPage(URL(string: "https://example.org")!)] {
            try await require(tools.approval(for: call) == nil, "unconfirmed tool runs without approval: \(call)")
        }
        let long = String(repeating: "가나다", count: 4_000)
        let limited = ConversationTools.limited(long)
        try require(limited.utf8.count <= ConversationTools.maximumOutputBytes && limited.hasSuffix("잘림]") && long.hasPrefix(limited.components(separatedBy: "\n…").first!),
                    "tool output is capped at 8,000 bytes on a character boundary with a marker")
        try require(ConversationTools.limited("짧은 결과") == "짧은 결과", "short tool output is unchanged")
    }

    private static func lunaToolProtocolCheck(root: URL) async throws {
        let log = root.appendingPathComponent("tools.log")
        let script = try fakeLuna(root: root, scenario: "tools", log: log)
        let calls = CallLog()
        let tools = ConversationTools { call in
            await calls.record("\(call)")
            if case .weather("long") = call { return String(repeating: "긴 결과 ", count: 3_000) }
            return "stub"
        }
        let context = [ConversationMessage(role: .user, text: "이전 질문"), ConversationMessage(role: .assistant, text: "이전 답")]
        let answer = try await CodexReply(executable: script, tools: tools).reply("도구 확인", context: context)
        try require(answer == "도구 확인 답변", "webSearch and dynamicToolCall items are accepted")
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let args = lines.first { $0["kind"] as? String == "args" }?["value"] as? [String] ?? []
        try require(args.contains("web_search=\"live\"") && args.contains("features.code_mode=false") && !args.contains("features.code_mode_host=false")
                    && ["shell_tool", "unified_exec", "browser_use", "computer_use", "apps", "plugins"].allSatisfy { args.contains("features.\($0)=false") }
                    && !args.contains("web_search=\"disabled\""), "live web search on; shell, browser, computer use, apps and plugins stay off")
        let thread = lines.first { $0["kind"] as? String == "thread" }?["value"] as? [String: Any] ?? [:]
        let definitions = thread["dynamicTools"] as? [[String: Any]] ?? []
        try require(definitions.compactMap { $0["name"] as? String } == ConversationTools.names && definitions.allSatisfy { $0["type"] as? String == "function" }
                    && thread["sandbox"] as? String == "read-only" && thread["approvalPolicy"] as? String == "never",
                    "thread registers exactly the Darvis dynamic tools in a read-only, no-approval sandbox")
        var replies: [Int: [String: Any]] = [:]
        for line in lines where line["kind"] as? String == "reply" {
            if let reply = line["value"] as? [String: Any], let id = reply["id"] as? Int { replies[id] = reply }
        }
        func result(_ id: Int) -> (success: Bool?, text: String) {
            let body = replies[id]?["result"] as? [String: Any]
            let item = (body?["contentItems"] as? [[String: Any]])?.first
            return (body?["success"] as? Bool, item?["type"] as? String == "inputText" ? item?["text"] as? String ?? "" : "")
        }
        try require(result(100).success == true && result(100).text == "stub" && (replies[100]?["result"] as? [String: Any])?.count == 2,
                    "item/tool/call reply carries contentItems inputText and success")
        try require(result(101).success == false && result(102).success == false && result(102).text.contains("등록되지"),
                    "invalid arguments and unregistered tools reply success:false")
        let refused = replies[103]?["error"] as? [String: Any]
        try require(refused?["code"] as? Int == -32601 && replies[103]?["result"] == nil, "other server requests get a JSON-RPC error reply")
        try require(result(104).success == true && result(104).text.utf8.count <= ConversationTools.maximumOutputBytes && result(104).text.hasSuffix("잘림]"),
                    "large tool output is truncated before reaching the model")
        try require((105...108).allSatisfy { result($0).success == true } && (109...110).allSatisfy { result($0).success == false && result($0).text.contains("tool budget exceeded") },
                    "the ninth tool call in a turn is refused")
        let executed = await calls.entries.count
        try require(executed == 6, "only valid calls within budget reach the executor")
        let unknownLog = root.appendingPathComponent("unknown.log")
        let unknown = try fakeLuna(root: root, scenario: "unknown-item", log: unknownLog)
        do { _ = try await CodexReply(executable: unknown, tools: tools).reply("안녕", context: []); throw CheckError.failed("unknown item accepted") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("도구 차단"), "unknown item type still fails closed") }
    }

    private static func conversationConfirmationCheck(root: URL) async throws {
        let script = try fakeLuna(root: root, scenario: "confirm", log: root.appendingPathComponent("confirm.log"))
        let calls = CallLog()
        let tools: @Sendable (TimeInterval) -> ConversationTools = { window in
            ConversationTools(confirmationWindow: window) { call in await calls.record("\(call)"); return "입력 완료" }
        }
        let direct = try await CodexReply(executable: script, tools: tools(60)).reply("텍스트 편집기에 인사 써 줘", context: [])
        let unconfirmed = await calls.entries
        try require(direct.hasPrefix("실패: 화면에서 확인을 받을 수 없어") && unconfirmed.isEmpty,
                    "confirmed tool without a confirmation screen never executes")
        for mode in ["accept", "decline", "expire", "cancel"] {
            let store = try TaskStore(directory: root.appendingPathComponent("confirm-\(mode)"))
            let window: TimeInterval = mode == "expire" ? 1.5 : 60
            let conversation = LocalConversation(responder: { prompt, context, _, _ in
                try await CodexReply(executable: script, tools: tools(window)).reply(prompt, context: context)
            }, weather: { _ in throw DarvisError.invalidRequest })
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root.appendingPathComponent("confirm-\(mode)"))
            let before = await calls.entries.count
            let task = try await host.submit(.init(kind: .conversation, prompt: "텍스트 편집기에 인사 써 줘", target: "Darvis"))
            var waiting: TaskRecord?
            for _ in 0..<500 {
                if let record = await store.get(task.id), record.status == .awaitingApproval, record.pendingApproval != nil { waiting = record; break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let waiting, let approval = waiting.pendingApproval else { throw CheckError.failed("conversation approval not raised (\(mode))") }
            try approval.validate()
            let pendingCount = await calls.entries.count
            try require(approval.kind == .browser && approval.command == "텍스트 편집기에 입력: 안녕 Darvis" && approval.cwd == "텍스트 편집기"
                        && pendingCount == before, "\(mode): approval waits on screen before any execution")
            switch mode {
            case "accept":
                do { _ = try await host.decideApproval(task.id, submission: CodexApprovalSubmission(approval: approval, decision: .accept).withForeignID()); throw CheckError.failed("foreign approval accepted") }
                catch is CheckError { throw CheckError.failed("foreign approval accepted") } catch {}
                let submission = CodexApprovalSubmission(approval: approval, decision: .accept)
                let decided = try await host.decideApproval(task.id, submission: submission)
                try require([.running, .completed].contains(decided.status), "accept returns the conversation to running")
                _ = try await host.decideApproval(task.id, submission: submission)
            case "decline":
                _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: .decline))
            case "cancel":
                _ = try await host.cancel(task.id)
            default: break
            }
            let finished = try await conversationResult(store, host: host, id: task.id, attempts: 1_000)
            try await Task.sleep(for: .milliseconds(100))
            let executed = await calls.entries.count - before
            switch mode {
            case "accept":
                try require(finished.status == .completed && finished.result == "성공: 입력 완료" && executed == 1
                            && finished.approvalHistory?.count == 1 && finished.approvalHistory?.first?.sentAt != nil,
                            "accept executes the confirmed tool exactly once and replay does not repeat it")
            case "decline":
                try require(finished.status == .completed && finished.result?.hasPrefix("실패: 사용자가 거절했어요") == true && executed == 0,
                            "decline returns success:false and never executes")
            case "expire":
                try require(finished.status == .completed && finished.result?.hasPrefix("실패: 확인 시간이 지났어요") == true && executed == 0
                            && finished.pendingApproval == nil, "expiry returns success:false and never executes")
                do { _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: .accept)); throw CheckError.failed("expired approval accepted") }
                catch is CheckError { throw CheckError.failed("expired approval accepted") } catch {}
            default:
                try require(finished.status == .cancelled && finished.pendingApproval == nil && executed == 0, "cancel while awaiting approval never executes")
            }
        }
    }

    static func workPlanTextCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-text-only-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("text.log")
        let script = try fakeLuna(root: root, scenario: "text-only", log: log)
        let generator = WorkTextGenerator.codex(executable: script, logDirectory: root)
        let text = try await generator.complete(system: "Return literal JSON", input: "public synthetic input")
        try require(text == #"{"url":"https://example.com","text":"**literal**"}"#, "text-only response preserves JSON, URLs and formatting")
        let events = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let thread = events.first { $0["kind"] as? String == "thread" }?["value"] as? [String: Any] ?? [:]
        let turn = events.first { $0["kind"] as? String == "turn" }?["value"] as? [String: Any] ?? [:]
        let input = (turn["input"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        let payload = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
        try require((thread["dynamicTools"] as? [Any])?.isEmpty == true && (thread["config"] as? [String: Any])?["web_search"] as? String == "disabled"
                    && payload?["memory"] == nil, "planner registers no tools, disables web search and excludes personal memory")
        let deniedScript = try fakeLuna(root: root, scenario: "text-tool-denied", log: root.appendingPathComponent("denied.log"))
        do {
            _ = try await WorkTextGenerator.codex(executable: deniedScript, logDirectory: root).complete(system: "Text only", input: "synthetic")
            throw CheckError.failed("text-only model invoked TextEdit")
        } catch is DarvisError {}
        try require(true, "text-only mode rejects unexpected app tool calls")
        try await lunaToolProtocolCheck(root: root)
        print("DARVIS_WORK_PLAN_TEXT_OK")
    }

    private static func fakeLuna(root: URL, scenario: String, log: URL) throws -> URL {
        let script = root.appendingPathComponent("fake-luna-\(scenario)")
        let source = #"""
        #!/usr/bin/python3
        import json, sys
        LOG = "LOGPATH"
        def record(kind, value):
            with open(LOG, "a") as f: f.write(json.dumps({"kind": kind, "value": value}, ensure_ascii=False) + "\n")
        def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
        def read():
            line = sys.stdin.readline()
            if not line: sys.exit(0)
            return json.loads(line)
        def item(kind, extra=None):
            body = {"type": kind, "id": "item-" + kind}
            body.update(extra or {})
            for method in ("item/started", "item/completed"):
                out({"method": method, "params": {"threadId": "fake-thread", "turnId": "fake-turn", "item": body}})
        def tool(request_id, name, arguments):
            out({"id": request_id, "method": "item/tool/call", "params": {"threadId": "fake-thread", "turnId": "fake-turn",
                 "callId": "call-%d" % request_id, "namespace": None, "tool": name, "arguments": arguments}})
            reply = read()
            record("reply", reply)
            return reply
        def usage(total):
            out({"method": "thread/tokenUsage/updated", "params": {"threadId": "fake-thread", "turnId": "fake-turn", "tokenUsage": {"total": total, "last": total, "modelContextWindow": 258400}}})
        def finish(text):
            item("agentMessage", {"text": text})
            out({"method": "turn/completed", "params": {"threadId": "fake-thread", "turn": {"id": "fake-turn", "status": "completed"}}})
        record("args", sys.argv[1:])
        while True:
            value = read()
            method = value.get("method")
            if method == "initialized": continue
            if method == "initialize": result = {}
            elif method == "config/read": result = {"config": {"mcp_servers": {}}}
            elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}, {"reasoningEffort": "max"}]}]}
            elif method == "thread/start":
                record("thread", value["params"])
                result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": "fake-thread"}}
            elif method == "mcpServerStatus/list": result = {"data": []}
            elif method == "turn/start":
                record("turn", value["params"])
                result = {"turn": {"id": "fake-turn"}}
            else: raise RuntimeError(method)
            out({"id": value["id"], "result": result})
            if method == "turn/start": break
        if "SCENARIO" == "tools":
            usage({"totalTokens": 9234, "inputTokens": 9208, "cachedInputTokens": 0, "outputTokens": 26, "reasoningOutputTokens": 0})
            item("webSearch", {"query": "USD KRW"})
            item("dynamicToolCall", {"tool": "get_weather", "arguments": {"location": "부산"}, "status": "completed"})
            tool(100, "get_weather", {"location": "부산"})
            tool(101, "read_page", {"url": "http://example.com/insecure"})
            tool(102, "shell", {"command": "ls"})
            out({"id": 103, "method": "item/commandExecution/requestApproval", "params": {"threadId": "fake-thread"}})
            record("reply", read())
            tool(104, "get_weather", json.dumps({"location": "long"}))
            for n in range(105, 111): tool(n, "calculate", {"expression": "1 + %d" % n})
            usage({"totalTokens": 18527, "inputTokens": 18470, "cachedInputTokens": 8960, "outputTokens": 57, "reasoningOutputTokens": 0})
            finish("도구 확인 답변")
        elif "SCENARIO" == "text-only":
            finish('{"url":"https://example.com","text":"**literal**"}')
        elif "SCENARIO" == "unknown-item":
            item("commandExecution", {"command": "ls"})
            finish("열면 안 되는 답변")
        else:
            reply = tool(200, "textedit_write", {"text": "안녕 Darvis"})
            body = reply.get("result", {})
            finish(("성공: " if body.get("success") else "실패: ") + body.get("contentItems", [{}])[0].get("text", ""))
        for _ in sys.stdin: pass
        """#.replacingOccurrences(of: "SCENARIO", with: scenario).replacingOccurrences(of: "LOGPATH", with: log.path)
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    static func conversationToolsLiveCheck() async throws {
        setbuf(stdout, nil)
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        func timed(_ label: String, _ question: String, _ run: () async throws -> String) async throws -> String {
            let start = Date()
            let answer = try await run()
            print("LIVE \(label) question=\(question) seconds=\(String(format: "%.1f", Date().timeIntervalSince(start))) answer=\(answer)")
            try require(answer.range(of: #"직접 확인|확인해 ?보세요|확인하시기|직접 검색"#, options: .regularExpression) == nil, "\(label) does not send the user to check it")
            return answer
        }
        let fast = try await timed("FAST_WEATHER", "서울 지금 날씨 어때?") {
            try await LocalConversation(responder: { _, _, _, _ in throw CheckError.failed("weather fast path fell through") })
                .reply(to: "서울 지금 날씨 어때?", context: [])
        }
        try require(fast.hasPrefix("서울은 ") && fast.range(of: #"지금 (?:영하 )?[0-9]+도예요"#, options: .regularExpression) != nil,
                    "live Open-Meteo fast path answers with a temperature")
        let weather = try await timed("LUNA_WEATHER", "서울 지금 날씨 어때?") {
            try await CodexReply(executable: executable).reply("서울 지금 날씨 어때?", context: [])
        }
        try require(weather.range(of: #"[0-9]+(?:\.[0-9])?\s*(?:도|°)"#, options: .regularExpression) != nil, "ChatGPT weather tool answer has a temperature")
        let rate = try await timed("LUNA_EXCHANGE", "오늘 원달러 환율 얼마야?") {
            try await CodexReply(executable: executable).reply("오늘 원달러 환율 얼마야?", context: [])
        }
        try require(rate.range(of: #"[0-9],?[0-9]{3}"#, options: .regularExpression) != nil, "ChatGPT web search answer has an exchange-rate number")
        let calls = CallLog()
        let opened = try await timed("LUNA_OPEN_APP", "노트 앱 열어줘") {
            try await CodexReply(executable: executable, tools: .init { call in
                await calls.record("\(call)"); return "Notes 앱을 열었어요."
            }).reply("노트 앱 열어줘", context: [])
        }
        let recorded = await calls.entries
        print("LIVE_TOOL_CALLS \(recorded)")
        try require(recorded == ["\(ConversationToolCall.openApp(.notes))"] && !opened.isEmpty, "conversation text requests open_app for Notes (stub executor)")
        print("DARVIS_CONVERSATION_TOOLS_LIVE_OK")
    }
}

actor CallLog {
    var entries: [String] = []
    var values: [String] { entries }
    func record(_ entry: String) { entries.append(entry) }
}
