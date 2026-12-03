import Foundation
import DarvisCore
import DarvisHost

private final class ProfileClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 2_000_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

private final class ProfileCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
    var count: Int { lock.withLock { value } }
}

private final class ProfileSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var on: Bool { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

private final class RecordingDS4: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []
    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        lock.withLock { bodies.append(body) }
        return AsyncThrowingStream { continuation in
            continuation.yield(#"data: {"choices":[{"delta":{"content":"네."}}]}"#)
            continuation.yield("data: [DONE]")
            continuation.finish()
        }
    }
    func system(_ index: Int) -> String {
        let body = lock.withLock { bodies[index] }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return ((json?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    }
}

extension SelfTest {
    static let profileTitles = [1: "Alex는 누구인가 — 사실 층", 2: "하루와 삶의 결", 3: "무엇을 위해 사는가", 4: "어떻게 생각하는가",
                                5: "명리 모델", 6: "결함과 보정", 7: "가치와 취향", 8: "estate는 왜", 9: "데이터 수확", 10: "정렬 질문",
                                11: "경계와 권한", 12: "정본 지도", 13: "공백", 14: "유지 계약"]

    static func profileFixture(marker: String = "v1", bigFirst: Bool = false) -> String {
        var lines = ["# about-me.md — fixture", "", "> **이 문서의 지위**: blockquote-line 최상위", "> 정본은 eve", ""]
        for number in 1...14 {
            lines.append("## \(number). \(profileTitles[number]!)")
            lines.append("")
            lines.append("BODY-\(number) \(marker) 내용 한 줄.")
            if number == 3 { lines.append("### 3.1 하위 절"); lines.append("SUB-3 하위 내용.") }
            if number == 1 && bigFirst { lines += (0..<400).map { "BIG-1 줄 \($0) — 아주 긴 사실 층 문장입니다." } }
            if number == 4 { lines += (0..<60).map { "THINK-4 줄 \($0) 판단 방식." } }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func userProfileCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-user-profile-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try sliceCheck()
        try changeCheck(root: root.appendingPathComponent("change", isDirectory: true))
        try missingGraceCheck(root: root.appendingPathComponent("grace", isDirectory: true))
        try await lunaProfileCheck(root: root.appendingPathComponent("luna", isDirectory: true))
        try await claudeProfileCheck(root: root.appendingPathComponent("claude", isDirectory: true))
        try await ds4ProfileCheck(root: root.appendingPathComponent("ds4", isDirectory: true))
        try guestProfileOffCheck(root: root.appendingPathComponent("guest", isDirectory: true))
        try parserHardeningCheck()
        try multiLineSecretCheck()
        try boundaryFormsCheck()
        try commentCheck()
        try refusalLogCheck(root: root.appendingPathComponent("refusal-log", isDirectory: true))
        try await fileSafetyCheck(root: root.appendingPathComponent("safety", isDirectory: true))
        try require(EstateProfile.refusal("## 1. 사실\rPUBLIC-1\r## 5. 비공개\rLEAK-5")?.rule == .oddLineBreak
                    && EstateProfile.slice("## 1. 사실\rPUBLIC-1\r## 5. 비공개\rLEAK-5") == nil,
                    "a lone CR (or another non-LF separator) refuses the profile (Sol round 5)")
        try require(EstateProfile.refusal("## 1. 사실\r\nPUBLIC-1\r\n") == nil, "CRLF files are still read")
        for bold in ["## 1. 사실\n**password**: Hunter2Value!x9", "## 1. 사실\n`api_key` = sk-\("")FAKEFAKEFAKE1234567", "## 1. 사실\n__비밀번호__:\nHunter2Value!x9"] {
            try require(EstateProfile.slice(bold) == nil && EstateProfile.refusal(bold) != nil,
                        "a credential name dressed in Markdown emphasis still refuses the profile (Sol round 5)")
        }
        print("USER_PROFILE_OK")
    }

    private static func sliceCheck() throws {
        guard let slice = EstateProfile.slice(profileFixture()) else { throw CheckError.failed("the fixture has a slice") }
        let headingNumbers = slice.headings.compactMap { heading in profileTitles.first { heading == "## \($0.key). \($0.value)" }?.key }
        try require(headingNumbers == [1, 2, 3, 4, 7] && slice.headings.count == 5, "the slice keeps exactly sections 1, 2, 3, 4, 7 in file order")
        let bodyLines = slice.text.components(separatedBy: "\n").filter { $0.hasPrefix("BODY-") }.map { String($0.prefix(7)).trimmingCharacters(in: .whitespaces) }
        try require(bodyLines == ["BODY-1", "BODY-2", "BODY-3", "BODY-4", "BODY-7"], "only the kept sections' bodies are in the slice")
        try require(!slice.text.contains("BODY-5") && !slice.text.contains("BODY-6") && !slice.text.contains("BODY-10") && !slice.text.contains("BODY-14")
                    && !slice.text.contains("## 10.") && !slice.text.contains("## 5.") && !slice.text.contains("## 6."),
                    "sections 5, 6 and 8–14 (incl. 10, which starts with 1) are dropped")
        try require(!slice.text.contains("blockquote-line") && !slice.text.contains("# about-me.md") && !slice.text.hasPrefix(">"),
                    "the title and top blockquote are dropped")
        let keyInSix = profileFixture().replacingOccurrences(of: "BODY-6 v1 내용 한 줄.", with: "BODY-6 v1\napi_key = sk-\("")FAKEFAKEFAKEFAKE1234567890")
        try require(EstateProfile.slice(keyInSix) == nil && EstateProfile.refusal(keyInSix)?.rule == .credentialLine,
                    "a credential line anywhere in the file, even in a dropped section, refuses the whole profile")
        try require(slice.text.contains("### 3.1 하위 절") && slice.text.contains("SUB-3"), "subsections stay with their section")
        try require(slice.text.utf8.count <= EstateProfile.maximumBytes && !slice.text.contains(EstateProfile.omitted), "a small file is not cut")
        try require(slice.compact.contains("## 1.") && slice.compact.contains("## 4.") && !slice.compact.contains("## 2.")
                    && !slice.compact.contains("## 3.") && !slice.compact.contains("## 7.") && slice.compact.utf8.count <= EstateProfile.compactBytes,
                    "the compact form has only sections 1 and 4 within 3,000 bytes")
        guard let big = EstateProfile.slice(profileFixture(bigFirst: true)) else { throw CheckError.failed("the big fixture has a slice") }
        try require(big.text.utf8.count <= EstateProfile.maximumBytes && big.text.hasSuffix("\n" + EstateProfile.omitted)
                    && big.text.components(separatedBy: "\n").dropLast().allSatisfy { !$0.hasPrefix("BIG-1") || $0.hasSuffix("문장입니다.") },
                    "a long slice is cut at a line boundary within 12,000 bytes and says …(생략)")
        try require(big.compact.utf8.count <= EstateProfile.compactBytes && big.compact.contains("## 4."),
                    "the compact form keeps section 4 even when section 1 is long")
        try require(EstateProfile.slice("# 제목\n\n> 인용\n\n## 5. 명리\n내용") == nil, "a file without kept sections has no slice")
        try require(EstateProfile.slice(profileFixture())?.digest == slice.digest && EstateProfile.slice(profileFixture(marker: "v2"))?.digest != slice.digest,
                    "the digest follows the slice content")
    }

    private static func missingGraceCheck(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("about-me.md")
        try profileFixture(marker: "v1").write(to: file, atomically: true, encoding: .utf8)
        let clock = ProfileClock(), toggle = ProfileSwitch()
        let profile = EstateProfile(url: file, enabled: { toggle.on }, recheck: 60, now: { clock.now })
        profile.warm(); profile.waitForRefresh()
        guard case .present(let first) = profile.profileState() else { throw CheckError.failed("profile loads") }
        try FileManager.default.removeItem(at: file)
        clock.advance(61); profile.reload()
        guard case .present(let during) = profile.profileState(), during == first else {
            throw CheckError.failed("a briefly missing about-me.md keeps the loaded profile (no wipe)")
        }
        print("PASS: a briefly missing about-me.md keeps the loaded profile (no wipe)")
        try profileFixture(marker: "v1").write(to: file, atomically: true, encoding: .utf8)
        clock.advance(5); profile.reload()
        guard case .present = profile.profileState() else { throw CheckError.failed("the file coming back is read again") }
        try FileManager.default.removeItem(at: file)
        clock.advance(61); profile.reload()
        clock.advance(EstateProfile.missingGrace + 1); profile.reload()
        guard case .absent = profile.profileState() else {
            throw CheckError.failed("a about-me.md gone longer than the grace is absent")
        }
        print("PASS: a about-me.md gone longer than the grace is absent")
    }

    private static func changeCheck(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("about-me.md")
        try profileFixture(marker: "v1").write(to: file, atomically: true, encoding: .utf8)
        let clock = ProfileClock(), toggle = ProfileSwitch()
        let profile = EstateProfile(url: file, enabled: { toggle.on }, recheck: 60, now: { clock.now })
        profile.warm(); profile.waitForRefresh()
        let first = profile.current()
        try require(first?.text.contains("BODY-1 v1") == true, "the profile reads the file")
        try profileFixture(marker: "v2-longer").write(to: file, atomically: true, encoding: .utf8)
        clock.advance(30)
        try require(profile.current() == first, "within a minute the file is not looked at again")
        clock.advance(31)
        try require(profile.current() == first, "a stale read returns the cached slice at once and refreshes in the background")
        profile.waitForRefresh()
        let second = profile.current()
        try require(second?.text.contains("BODY-1 v2-longer") == true && second?.digest != first?.digest, "after a minute a changed size is noticed")
        try profileFixture(marker: "v3-longer").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: file.path)
        clock.advance(61)
        let third = settled(profile)
        try require(third?.text.contains("BODY-1 v3-longer") == true, "a same-size file with a new date is read again")
        clock.advance(61)
        try require(settled(profile) == third, "an unchanged date and size keep the cached slice")
        toggle.on = false
        try require(profile.current() == nil, "setting off gives no profile")
        toggle.on = true
        try FileManager.default.removeItem(at: file)
        clock.advance(61)
        try require(settled(profile) == third, "a just-removed file keeps the profile for the grace period")
        clock.advance(EstateProfile.missingGrace + 1)
        try require(settled(profile) == nil, "a missing file gives no profile after the grace period, without an error")
        try Data([0xff, 0xfe, 0x00, 0xd8]).write(to: file)
        clock.advance(61)
        try require(settled(profile) == nil, "an unreadable file gives no profile, without an error")
    }

    private static func lunaProfileCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("about-me.md")
        try profileFixture(marker: "v1").write(to: file, atomically: true, encoding: .utf8)
        let toggle = ProfileSwitch()
        let profile = EstateProfile(url: file, enabled: { toggle.on }, recheck: 3600)
        let log = root.appendingPathComponent("turns.log")
        let script = try fakeMemoryLuna(root: root, log: log)
        profile.warm(); profile.waitForRefresh()
        let server = CodexConversationServer(executable: script, tools: ConversationTools(memory: ConversationMemory(directory: root), profile: profile))
        let chain = UUID()
        func turn(_ chain: UUID, _ prompt: String) async throws {
            _ = try await server.turn(chain: chain, prompt: prompt, history: [], effort: "low", onDelta: { _ in })
        }
        do {
            try await turn(chain, "안녕")
            try await turn(chain, "날씨 어때")
            try profileFixture(marker: "v2-changed").write(to: file, atomically: true, encoding: .utf8)
            _ = settled(profile)
            try await turn(chain, "고마워")
            try await turn(chain, "또 고마워")
            toggle.on = false
            try await turn(chain, "꺼진 뒤")
            try await turn(UUID(), "꺼진 새 대화")
            toggle.on = true
            _ = settled(profile)
            try await turn(chain, "다시 켠 뒤")
            try await turn(UUID(), "켜진 새 대화")
        } catch { await server.stop(); throw error }
        await server.stop()
        let entries = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let payloads = entries.filter { $0["kind"] as? String == "turn" }.compactMap { $0["value"] as? [String: Any] }
        let profiles = payloads.map { $0["profile"] as? String }
        try require(payloads.count == 8, "eight turns reached the fake app-server")
        try require(profiles[0]?.contains("BODY-1 v1") == true && profiles[0]?.contains("BODY-5") == false, "ChatGPT: a new thread gets the profile slice")
        try require(profiles[1] == nil, "ChatGPT: the next turn on the same thread does not resend it")
        try require(profiles[2]?.contains("BODY-1 v2-changed") == true, "ChatGPT: a changed file is sent again on the same thread")
        try require(profiles[3] == nil, "ChatGPT: and not again after that")
        try require(profiles[4] == "" && profiles[5] == nil,
                    "ChatGPT: turning the setting off sends an empty profile once on the old thread (forget it) and nothing on a new thread")
        try require(profiles[6]?.contains("v2-changed") == true && profiles[7]?.contains("v2-changed") == true,
                    "ChatGPT: turning it on again sends it once on the old thread and on a new one")
        let threads = entries.filter { $0["kind"] as? String == "thread" }.compactMap { $0["value"] as? [String: Any] }
        try require(!threads.isEmpty && threads.allSatisfy { ($0["developerInstructions"] as? String)?.contains(EstateProfile.glossary) == true },
                    "ChatGPT threads carry the profile glossary line")
    }

    private static func claudeAcceptedCheck(root: URL, bin: URL, file: URL, profile: EstateProfile, tools: ConversationTools) async throws {
        let script = bin.appendingPathComponent("claude")
        let failAfter = #"if [ -f "$dir/failafter" ]; then echo '{"type":"system","subtype":"init","session_id":"'$sid'"}'; "#
            + #"echo '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}},"session_id":"'$sid'","parent_tool_use_id":null}'; exit 1; fi"#
        let marker = #"echo '{"type":"system","subtype":"init","session_id":"'$sid'","tools""#
        guard let at = fakeClaude.range(of: marker) else { throw CheckError.failed("fake claude has its init line") }
        var source = fakeClaude
        source.insert(contentsOf: failAfter + "\n", at: at.lowerBound)
        try source.write(to: script, atomically: true, encoding: .utf8)
        let conversation = ClaudeConversation(executable: script, tools: tools, workingDirectory: root.appendingPathComponent("work2", isDirectory: true),
                                              timeout: .seconds(20), logDirectory: root.appendingPathComponent("logs2", isDirectory: true))
        let chain = UUID()
        let start = (try FileManager.default.contentsOfDirectory(atPath: bin.path)).filter { $0.hasPrefix("stdin-") }.count
        func sent(_ n: Int) throws -> String? {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: bin.appendingPathComponent("stdin-\(start + n)"))) as? [String: Any]
            return json?["profile"] as? String
        }
        _ = try await conversation.turn(chain: chain, prompt: "안녕", history: []) { _ in }
        try profileFixture(marker: "v3-accepted").write(to: file, atomically: true, encoding: .utf8)
        profile.reload()
        FileManager.default.createFile(atPath: bin.appendingPathComponent("failafter").path, contents: Data())
        do { _ = try await conversation.turn(chain: chain, prompt: "실패할 턴", history: []) { _ in }; throw CheckError.failed("the failing turn answered") }
        catch let error as CheckError { throw error } catch {}
        try FileManager.default.removeItem(at: bin.appendingPathComponent("failafter"))
        _ = try await conversation.turn(chain: chain, prompt: "다음 턴", history: []) { _ in }
        try require(try sent(1)?.contains("v3-accepted") == true && sent(2) == nil,
                    "Claude: a changed profile taken by a turn that then failed is not sent again on the next resumed turn")
    }

    private static func claudeProfileCheck(root: URL) async throws {
        let bin = root.appendingPathComponent("fake-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("claude")
        try fakeClaude.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let file = root.appendingPathComponent("about-me.md")
        try profileFixture(marker: "v1").write(to: file, atomically: true, encoding: .utf8)
        let toggle = ProfileSwitch()
        let profile = EstateProfile(url: file, enabled: { toggle.on }, recheck: 3600)
        profile.warm(); profile.waitForRefresh()
        let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory", isDirectory: true)), profile: profile,
                                      perform: { _ in "fake" })
        let conversation = ClaudeConversation(executable: script, tools: tools, workingDirectory: root.appendingPathComponent("work", isDirectory: true),
                                              timeout: .seconds(20), logDirectory: root.appendingPathComponent("logs", isDirectory: true))
        let chain = UUID()
        func turn(_ chain: UUID, _ prompt: String) async throws {
            _ = try await conversation.turn(chain: chain, prompt: prompt, history: []) { _ in }
        }
        func sent(_ n: Int) throws -> String? {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: bin.appendingPathComponent("stdin-\(n)"))) as? [String: Any]
            return json?["profile"] as? String
        }
        try await turn(chain, "안녕")
        try await turn(chain, "날씨 어때")
        try profileFixture(marker: "v2-changed").write(to: file, atomically: true, encoding: .utf8)
        _ = settled(profile)
        try await turn(chain, "고마워")
        try await turn(chain, "또 고마워")
        toggle.on = false
        try await turn(chain, "꺼진 뒤")
        try await turn(UUID(), "꺼진 새 대화")
        try require(try sent(0)?.contains("BODY-1 v1") == true && sent(0)?.contains("BODY-6") == false, "Claude: a new session gets the profile slice")
        try require(try sent(1) == nil, "Claude: a resumed turn does not resend it")
        try require(try sent(2)?.contains("v2-changed") == true && sent(3) == nil, "Claude: a change is sent once on the same session")
        try require(try sent(4) == "" && sent(5) == nil,
                    "Claude: turning the setting off sends an empty profile once on the old session (forget it) and nothing in a new session")
        let argv = try String(contentsOf: bin.appendingPathComponent("argv-0"), encoding: .utf8)
        try require(argv.contains(EstateProfile.glossary), "Claude's system prompt carries the profile glossary line")
        toggle.on = true
        try await claudeAcceptedCheck(root: root, bin: bin, file: file, profile: profile, tools: tools)
    }

    private static func ds4ProfileCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("about-me.md")
        try profileFixture(bigFirst: true).write(to: file, atomically: true, encoding: .utf8)
        let toggle = ProfileSwitch()
        let profile = EstateProfile(url: file, enabled: { toggle.on }, recheck: 3600)
        profile.warm(); profile.waitForRefresh()
        let transport = RecordingDS4()
        let ds4 = DS4Conversation(transport: transport, tools: ConversationTools(memory: ConversationMemory(directory: root), profile: profile))
        let fallback: DS4Conversation.Fallback = { _, _, _ in "fallback" }
        _ = try await ds4.turn(prompt: "안녕", history: [], onDelta: { _ in }, fallback: fallback)
        toggle.on = false
        _ = try await ds4.turn(prompt: "안녕", history: [], onDelta: { _ in }, fallback: fallback)
        let on = transport.system(0), off = transport.system(1)
        let compact = EstateProfile.slice(profileFixture(bigFirst: true))?.compact ?? "missing"
        try require(on.hasPrefix("[사용자 프로필") && on.contains(compact) && compact.utf8.count <= EstateProfile.compactBytes,
                    "DS4's system message starts with the compact profile (≤ 3,000 bytes)")
        try require(on.contains("## 1.") && on.contains("## 4.") && !on.contains("## 2.") && !on.contains("## 3.") && !on.contains("## 7.") && !on.contains("BODY-5"),
                    "DS4 gets only sections 1 and 4")
        try require(!off.contains("[사용자 프로필") && !off.contains("BODY-1") && on.hasSuffix(off),
                    "with the setting off DS4's system message is the plain one")
    }

    private static func guestProfileOffCheck(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("about-me.md")
        try profileFixture().write(to: file, atomically: true, encoding: .utf8)
        let profile = EstateProfile(url: file, enabled: { true }, recheck: 0)
        DarvisProfile.setGuestForTesting(true)
        defer { DarvisProfile.setGuestForTesting(nil) }
        try require(profile.current() == nil, "a guest has no profile")
    }

    private static func settled(_ profile: EstateProfile) -> EstateProfile.Slice? {
        profile.reload()
        return profile.current()
    }

    private static func parserHardeningCheck() throws {
        let leakInFence = ["## 5. 명리 모델", "BODY-5 비밀 명리", "```text", "## 1. 가짜 사실 층", "LEAK-5 fenced", "```", "AFTER-5 still five",
                           "## 7. 가치와 취향", "BODY-7 ok"].joined(separator: "\n")
        let fenced = EstateProfile.slice(leakInFence)
        try require(fenced?.headings == ["## 7. 가치와 취향"] && fenced?.text.contains("LEAK-5") == false && fenced?.text.contains("AFTER-5") == false
                    && fenced?.text.contains("BODY-5") == false, "a ## 1. line inside a ``` fence in section 5 does not open section 1")
        let tilde = ["## 6. 결함", "~~~~", "## 2. 가짜", "TILDE-6", "~~~", "still fenced", "~~~~", "OUT-6", "## 2. 하루", "BODY-2"].joined(separator: "\n")
        let tildeSlice = EstateProfile.slice(tilde)
        try require(tildeSlice?.headings == ["## 2. 하루"] && tildeSlice?.text.contains("TILDE-6") == false && tildeSlice?.text.contains("still fenced") == false
                    && tildeSlice?.text.contains("OUT-6") == false,
                    "a ~~~~ fence closes only on a ~~~~ or longer line; a shorter one stays inside")
        let keptFence = ["## 4. 판단", "```", "## 5. 안의 글", "```", "BODY-4 after"].joined(separator: "\n")
        let keptSlice = EstateProfile.slice(keptFence)
        try require(keptSlice?.headings == ["## 4. 판단"] && keptSlice?.text.contains("## 5. 안의 글") == true && keptSlice?.text.contains("BODY-4 after") == true,
                    "a fence inside a kept section stays in that section as text")
        let unclosed = ["## 1. 사실", "BODY-1", "## 3. 목표", "```", "## 5. 명리", "UNCLOSED-5", "## 7. 가치", "BODY-7"].joined(separator: "\n")
        let unclosedSlice = EstateProfile.slice(unclosed)
        try require(unclosedSlice?.headings == ["## 1. 사실"] && unclosedSlice?.text.contains("UNCLOSED-5") == false && unclosedSlice?.text.contains("BODY-7") == false,
                    "a fence left open to the end of the file drops the section it opened in and everything after")
        let quoted = ["## 5. 명리", "> ## 1. 인용 속 제목", "QUOTED-5", " ## 2. 들여쓴 제목", "INDENT-5", "## 7. 가치", "BODY-7"].joined(separator: "\n")
        let quotedSlice = EstateProfile.slice(quoted)
        try require(quotedSlice?.headings == ["## 7. 가치"] && quotedSlice?.text.contains("QUOTED-5") == false && quotedSlice?.text.contains("INDENT-5") == false,
                    "headings count only at column 0: > ## 1. and an indented ## 2. stay body text of section 5")
        let crlf = EstateProfile.slice(profileFixture().replacingOccurrences(of: "\n", with: "\r\n"))
        let lf = EstateProfile.slice(profileFixture())
        try require(crlf != nil && crlf?.text == lf?.text && crlf?.text.contains("\r") == false, "CRLF line endings give the same slice as LF")
        let bom = EstateProfile.slice("\u{FEFF}## 1. 사실\nBOM-1\n## 5. 명리\nBODY-5")
        try require(bom?.headings == ["## 1. 사실"] && bom?.text.contains("BOM-1") == true && bom?.text.unicodeScalars.contains("\u{FEFF}") == false,
                    "a UTF-8 BOM before the first heading is ignored")
        let keyHeading = ["## 1. api_key=sk-\("")FAKEFAKEFAKEFAKE123456", "HEADKEY-1 body", "## 2. 하루", "BODY-2"].joined(separator: "\n")
        try require(EstateProfile.slice(keyHeading) == nil && EstateProfile.refusal(keyHeading) == .init(rule: .credentialLine, line: 1),
                    "a heading holding a credential refuses the whole profile")
        let keyBoundary = ["## 3. 목표", "BODY-3", "## 9. password: hunter2hunter2", "NINE-9 body", "## 4. 판단", "BODY-4"].joined(separator: "\n")
        try require(EstateProfile.slice(keyBoundary) == nil && EstateProfile.refusal(keyBoundary) == .init(rule: .credentialLine, line: 3),
                    "a credential in a dropped section's heading refuses the whole profile")
        try require(EstateProfile.slice(profileFixture()).map { $0.text.components(separatedBy: "\n").allSatisfy { !ConversationPrompting.containsCredentials($0) } } == true,
                    "no output line matches the credential filter")
    }

    private static func fileSafetyCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let big = root.appendingPathComponent("big.md")
        try (profileFixture() + "\n" + String(repeating: "가", count: 100_000)).write(to: big, atomically: true, encoding: .utf8)
        let bigProfile = EstateProfile(url: big, enabled: { true }, recheck: 0)
        bigProfile.warm(); bigProfile.waitForRefresh()
        try require(bigProfile.current() == nil, "a file over 256 KB is refused")
        let folder = EstateProfile(url: root, enabled: { true }, recheck: 0)
        folder.warm(); folder.waitForRefresh()
        try require(folder.current() == nil, "a folder is refused")
        let fifo = root.appendingPathComponent("fifo.md")
        try require(mkfifo(fifo.path, 0o600) == 0, "made a named pipe")
        let pipeProfile = EstateProfile(url: fifo, enabled: { true }, recheck: 0)
        let pipeStart = Date()
        pipeProfile.warm()
        try require(pipeProfile.waitForRefresh(timeout: 2) && pipeProfile.current() == nil && Date().timeIntervalSince(pipeStart) < 1,
                    "a named pipe is refused without being opened")

        let file = root.appendingPathComponent("about-me.md")
        try profileFixture(marker: "slow").write(to: file, atomically: true, encoding: .utf8)
        let slow: EstateProfile.Reader = { descriptor, limit in
            Thread.sleep(forTimeInterval: 1.5)
            return EstateProfile.descriptorReader(descriptor, limit)
        }
        let profile = EstateProfile(url: file, enabled: { true }, recheck: 0, reader: slow)
        let transport = RecordingDS4()
        let ds4 = DS4Conversation(transport: transport, tools: ConversationTools(memory: ConversationMemory(directory: root), profile: profile))
        let start = Date()
        let answer = try await ds4.turn(prompt: "안녕", history: [], onDelta: { _ in }, fallback: { _, _, _ in "fallback" })
        let elapsed = Date().timeIntervalSince(start)
        try require(answer == "네." && elapsed < 0.5 && !transport.system(0).contains("[사용자 프로필"),
                    "with a slow reader the first turn waits at most ~50 ms and goes without the profile (\(Int(elapsed * 1000)) ms)")
        try require(profile.waitForRefresh(timeout: 5) && profile.current()?.text.contains("BODY-1 slow") == true, "the background load finishes later")
        try profileFixture(marker: "slow-two").write(to: file, atomically: true, encoding: .utf8)
        let staleStart = Date()
        let stale = profile.current()
        let staleElapsed = Date().timeIntervalSince(staleStart)
        _ = try await ds4.turn(prompt: "또", history: [], onDelta: { _ in }, fallback: { _, _, _ in "fallback" })
        try require(stale?.text.contains("BODY-1 slow") == true && staleElapsed < 0.1 && Date().timeIntervalSince(staleStart) < 0.5
                    && transport.system(1).contains("BODY-1 slow"),
                    "a stale profile is used at once while the slow refresh runs (\(Int(staleElapsed * 1000)) ms)")
        try require(profile.waitForRefresh(timeout: 5) && profile.current()?.text.contains("BODY-1 slow-two") == true, "the refresh lands for a later turn")
        profile.waitForRefresh(timeout: 5)

        let once = EstateProfile(url: file, enabled: { true }, recheck: 3600, reader: slow)
        let firstCall = Date()
        _ = once.current()
        let firstElapsed = Date().timeIntervalSince(firstCall)
        let secondCall = Date()
        _ = once.current()
        let secondElapsed = Date().timeIntervalSince(secondCall)
        try require(firstElapsed >= 0.04 && secondElapsed < 0.02,
                    "only the first call waits for the first load (\(Int(firstElapsed * 1000)) ms, then \(Int(secondElapsed * 1000)) ms)")
        once.waitForRefresh(timeout: 5)

        let calls = ProfileCounter()
        let flips = EstateProfile(url: file, enabled: { calls.next() == 1 }, recheck: 3600)
        try require(flips.current() == nil && calls.count >= 2, "a setting turned off during the first-load wait gives no profile")
        flips.waitForRefresh(timeout: 5)

        let seen = ProfileCounter()
        let oversized: EstateProfile.Reader = { descriptor, limit in
            var info = stat()
            if fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, limit == EstateProfile.maximumFileBytes + 1 { _ = seen.next() }
            return Data(count: limit)
        }
        let bounded = EstateProfile(url: file, enabled: { true }, recheck: 3600, reader: oversized)
        bounded.warm(); bounded.waitForRefresh()
        try require(seen.count == 1 && bounded.current() == nil, "the read uses the checked descriptor, asks for 256 KB + 1 at most, and refuses more than 256 KB")
    }

    private static func multiLineSecretCheck() throws {
        func refused(_ lines: [String], _ rule: EstateProfile.Refusal.Rule, line: Int, _ label: String) throws {
            let text = lines.joined(separator: "\n")
            let refusal = EstateProfile.refusal(text)
            try require(EstateProfile.slice(text) == nil && refusal?.rule == rule && refusal?.line == line,
                        "\(label) → no profile (\(rule.rawValue), line \(line))")
        }
        try refused(["## 1. 사실", "password: hunter2hunter2 그리고 token:", "NEXTVALUE-secret123!", "## 2. 하루", "BODY-2"],
                    .credentialLine, line: 2, "a credential label line with a next-line value")
        try refused(["## 1. 사실", "api_key =", "```", "FENCEDVALUE-secret123!", "```", "## 2. 하루"],
                    .valueOnNextLine, line: 2, "a key name, then a fence, then the value")
        try refused(["## 5. 명리", "<!-- -----BEGIN FAKE", "## 1. 가짜", "LEAK-in-comment", "-----END FAKE----- -->", "## 7. 가치", "BODY-7"],
                    .htmlComment, line: 2, "a BEGIN marker on a comment line (the comment is refused first)")
        try refused(["## 1. 사실", "BEFORE-PEM ok", "-----BEGIN \("")OPENSSH PRIVATE KEY-----", "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ",
                     "-----END \("")OPENSSH PRIVATE KEY-----", "AFTER-PEM ok"], .privateKeyMarker, line: 3, "a whole key block")
        try refused(["## 5. 명리", "```", "-----BEGIN \("")RSA PRIVATE KEY-----", "```", "## 1. 사실", "BODY-1"],
                    .privateKeyMarker, line: 3, "a key marker inside a fence in a dropped section")
        try refused(["## 1. 사실", "비밀번호 =", "", "abcd1234!@#", "KEEP-1 ok"], .valueOnNextLine, line: 2, "a key name with the value after a blank line")
        let split = ["## 1. 사실", "인증 헤더는 Bearer", "abcdefghijklmnopqrstu12345", "KEEP-1 ok", "## 4. 판단", "BODY-4"]
        try require(!ConversationPrompting.containsCredentials(split[1]) && !ConversationPrompting.containsCredentials(split[2]),
                    "each half of the split secret passes the line filter alone")
        try refused(split, .redactionPattern, line: 2, "a secret split over two lines")
        guard let slice = EstateProfile.slice(profileFixture()) else { throw CheckError.failed("the clean fixture has a slice") }
        try require(EstateProfile.refusal(profileFixture()) == nil, "the clean fixture is not refused")
        let range = { (text: String) in NSRange(location: 0, length: (text as NSString).length) }
        let clean = ConversationPrompting.credentialExpressions.allSatisfy {
            $0.firstMatch(in: slice.text, range: range(slice.text)) == nil && $0.firstMatch(in: slice.compact, range: range(slice.compact)) == nil
        }
        try require(clean && SecretText.redact(slice.text).removed == 0 && SecretText.redact(slice.compact).removed == 0,
                    "SecretText.redact would cut nothing from the slice or the compact form")
    }

    private static func refusalLogCheck(root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("about-me.md")
        let secret = "SECRETVALUE-abc123!x"
        try (profileFixture() + "\npassword: " + secret + "\n").write(to: file, atomically: true, encoding: .utf8)
        let profile = EstateProfile(url: file, enabled: { true }, recheck: 3600, log: ProcessLog(directory: root, name: "estate-profile"))
        profile.reload()
        let logged = (try? String(contentsOf: root.appendingPathComponent("logs/estate-profile.log"), encoding: .utf8)) ?? ""
        let lines = logged.split(separator: "\n")
        try require(profile.current() == nil && lines.count == 1 && logged.contains("about-me.md에 비밀값 같은 줄이 있어 프로필을 보내지 않았어요")
                    && !logged.contains(secret) && !logged.contains("password") && !logged.contains("BODY-"),
                    "a refused file sends nothing and logs one line without any of its content")
    }

    private static func boundaryFormsCheck() throws {
        func leaks(_ boundary: [String]) -> EstateProfile.Slice? {
            EstateProfile.slice((["## 1. 사실", "BODY-1"] + boundary + ["LEAK after boundary", "## 7. 가치", "BODY-7"]).joined(separator: "\n"))
        }
        let forms: [(String, [String])] = [("  ## 5. (two leading spaces)", ["  ## 5. 명리"]), ("   # 5 (three spaces, H1)", ["   # 5 명리"]),
                                           ("#\t5. (tab)", ["#\t5. 명리"]), ("##5. (no space)", ["##5. 명리"]), ("# H1", ["# 부록"]),
                                           ("## 1.1 (sub-number)", ["## 1.1 세부"]), ("## 10. (two digits)", ["## 10. 정렬"]),
                                           ("setext ===", ["명리 모델", "==="]), ("setext ---", ["결함과 보정", "---"])]
        for (name, boundary) in forms {
            let slice = leaks(boundary)
            try require(slice?.headings == ["## 1. 사실", "## 7. 가치"] && slice?.text.contains("LEAK") == false && slice?.text.contains("BODY-1") == true
                        && slice?.text.contains(boundary[0]) == false,
                        "\(name) ends section 1 and starts nothing")
        }
        let starts = EstateProfile.slice(["## 5. 명리", "FIVE", "## 1.1 세부", "SUB", "## 2.\t하루", "TAB-START", "## 3.", "BARE-3"].joined(separator: "\n"))
        try require(starts?.headings == ["## 2.\t하루", "## 3."] && starts?.text.contains("SUB") == false && starts?.text.contains("FIVE") == false,
                    "only ## N. at column 0 followed by whitespace or the end starts a kept section; ## 1.1 does not")
        let blankRule = EstateProfile.slice(["## 1. 사실", "문단", "", "---", "AFTER-RULE ok"].joined(separator: "\n"))
        try require(blankRule?.text.contains("AFTER-RULE ok") == true && blankRule?.text.contains("문단") == true,
                    "a --- rule after a blank line is not a setext heading")
        let h3 = EstateProfile.slice(["## 3. 목표", "### 3.1 하위", "SUB-3 ok"].joined(separator: "\n"))
        try require(h3?.text.contains("SUB-3 ok") == true, "an H3 stays inside its section")
    }

    private static func commentCheck() throws {
        func refused(_ lines: [String], line: Int, _ label: String) throws {
            let text = lines.joined(separator: "\n")
            try require(EstateProfile.slice(text) == nil && EstateProfile.refusal(text) == .init(rule: .htmlComment, line: line),
                        "\(label) → no profile (htmlComment, line \(line))")
        }
        try refused(["## 1. 사실", "BODY-1", "<!--x-->```", "## 5. 가짜", "LEAK", "```", "## 7. 가치"], line: 3, "a comment glued to a fence opener")
        try refused(["## 1. 사실", "pass<!--x-->word:", "Hunter2Value!x9"], line: 2, "a comment inside a credential label")
        try refused(["## 1. 사실", "api<!-- -->_key = sk-\("")FAKEFAKEFAKEFAKE123456"], line: 2, "a comment inside a key name")
        try refused(["## 5. 명리", "<!--", "## 1. 주석 속 가짜 제목", "LEAK-in-comment", "-->", "## 7. 가치", "BODY-7"], line: 2, "a fake heading inside a comment")
        try refused(["## 1. 사실", "보이는 글 <!-- 숨김 --> 계속"], line: 2, "an inline comment")
        try refused(["## 1. 사실", "BODY-1", "<!-- 닫히지 않음", "## 7. 가치"], line: 3, "an unclosed comment")
        try refused(["## 1. 사실", "닫는 표시만 --> 있음"], line: 2, "a stray comment closer")
        try refused(["## 1. 사실", "```", "<!-- 코드 속 -->", "```"], line: 3, "a comment marker inside a code fence")
        let fenced = EstateProfile.slice(["## 1. 사실", "```", "## 5. 코드 속", "```", "AFTER-1 ok"].joined(separator: "\n"))
        try require(fenced?.text.contains("AFTER-1 ok") == true && fenced?.headings == ["## 1. 사실"], "fence tracking still works without comments")
    }

}
