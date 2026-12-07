import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    @MainActor static func subSessionsCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-subsessions-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date()
        let allowedDir = root.appendingPathComponent("allowed/Darvis", isDirectory: true)
        let prefixTrickDir = root.appendingPathComponent("allowed/Darvis2", isDirectory: true)
        let outsideDir = root.appendingPathComponent("secret-repo", isDirectory: true)
        for dir in [allowedDir, prefixTrickDir, outsideDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let plainLuna = Set(ConversationTools().lunaDefinitions.compactMap { $0["name"] as? String })
        let ds4Names = Set(ConversationTools.openAIChatDefinitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        try require(plainLuna.isDisjoint(with: ConversationTools.subSessionNames), "absent without SubSessionControlling")
        try require(ds4Names.isDisjoint(with: ConversationTools.subSessionNames), "never exposed in DS4 shared definitions")

        let claudeProjects = root.appendingPathComponent("claude/projects", isDirectory: true)
        let codexSessions = root.appendingPathComponent("codex/sessions", isDirectory: true)
        let claudeProjDir = claudeProjects.appendingPathComponent(ClaudeTranscripts.projectFolder(allowedDir.path), isDirectory: true)
        try FileManager.default.createDirectory(at: claudeProjDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexSessions, withIntermediateDirectories: true)

        let claudeID = "11111111-1111-4111-8111-111111111111"
        let unverifiedClaudeID = "22222222-2222-4222-8222-222222222222"
        let symlinkClaudeID = "33333333-3333-4333-8333-333333333333"
        let codexID = "44444444-4444-4444-8444-444444444444"
        let outsideCodexID = "55555555-5555-4555-8555-555555555555"

        let fakeGH = "ghp_" + String(repeating: "A", count: 36)
        let fakeAnthropic = "sk-ant-" + "api03-" + String(repeating: "B", count: 42)
        let claudeLines: [[String: Any]] = [
            ["type": "user", "message": ["role": "user", "content": "테스트 고쳐줘 token \(fakeGH)"]],
            ["type": "assistant", "message": ["role": "assistant", "model": "claude-opus-5-5",
                                              "content": [["type": "text", "text": "빌드와 테스트 모두 통과했어요."]]]]
        ]
        let claudeBody = try claudeLines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
        try Data(claudeBody.utf8).write(to: claudeProjDir.appendingPathComponent("\(claudeID).jsonl"))
        try Data(claudeBody.utf8).write(to: claudeProjDir.appendingPathComponent("\(unverifiedClaudeID).jsonl"))

        let outsideSecretFile = root.appendingPathComponent("etc-secret.txt")
        try Data("TOP_SECRET_OUTSIDE_ROOT".utf8).write(to: outsideSecretFile)
        try FileManager.default.createSymbolicLink(at: claudeProjDir.appendingPathComponent("\(symlinkClaudeID).jsonl"),
                                                   withDestinationURL: outsideSecretFile)

        let codexRollout = codexSessions.appendingPathComponent("rollout-2026-12-06T10-00-00-\(codexID).jsonl")
        let codexLines: [[String: Any]] = [
            ["type": "event_msg", "payload": ["type": "user_message", "message": "PR 정리해 줘"]],
            ["type": "event_msg", "payload": ["type": "agent_message", "message": "리뷰 반영 완료했어요."]]
        ]
        let codexBody = try codexLines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
        try Data(codexBody.utf8).write(to: codexRollout)

        let outsideCodexRollout = codexSessions.appendingPathComponent("rollout-2026-12-06T10-00-00-\(outsideCodexID).jsonl")
        try Data(codexBody.utf8).write(to: outsideCodexRollout)

        var darvisTask = TaskRecord(kind: .codex, title: "노치 정리", prompt: "노치 정리", target: "Codex",
                                    projectPath: allowedDir.path, status: .running)
        darvisTask.progress = "테스트 실행 중"
        darvisTask.workReceipt = WorkReceipt(count: 3, added: 42, removed: 10, paths: ["a.swift"], whole: true)

        let liveClaude = [
            LiveClaudeSessions.Session(pid: 101, sessionID: claudeID, cwd: allowedDir.path,
                                       name: "빌드 체크 \(fakeGH)", busy: true, since: now,
                                       entrypoint: "cli", model: "claude-opus-5-5 \(fakeAnthropic)",
                                       procStart: "Sun Dec  6 10:00:00 2026"),
            LiveClaudeSessions.Session(pid: 102, sessionID: unverifiedClaudeID, cwd: allowedDir.path,
                                       name: "미검증 PID", busy: true, since: now,
                                       entrypoint: "cli", model: "claude-opus-5-5", procStart: nil),
            LiveClaudeSessions.Session(pid: 103, sessionID: symlinkClaudeID, cwd: allowedDir.path,
                                       name: "심볼릭 트랩", busy: true, since: now,
                                       entrypoint: "cli", model: "claude-opus-5-5", procStart: "Sun Dec  6 10:00:00 2026")
        ]
        let liveCodex = [
            LiveCodexSessions.Session(pid: 201, sessionID: codexID, cwd: allowedDir.path,
                                      name: "PR 정리", busy: true, since: now, source: "cli", model: "gpt-6.2-sol", rollout: codexRollout),
            LiveCodexSessions.Session(pid: 202, sessionID: outsideCodexID, cwd: prefixTrickDir.path,
                                      name: "경계 트릭", busy: true, since: now, source: "cli", model: "gpt-6.2-sol", rollout: outsideCodexRollout)
        ]
        var fullViewReq = AgentInbox.AskRequest(agent: .claude, sessionID: claudeID, cwd: allowedDir.path,
                                                tool: "Edit", detail: "SECRET_RAW_FILE_BODY")
        fullViewReq.input = #"{"file_path":"a.swift","new_string":"SECRET_RAW_FILE_BODY"}"#
        let fullViewAsk = AgentInbox.Ask(id: "ask-1", request: fullViewReq,
                                         createdAt: now, expiresAt: now.addingTimeInterval(60))

        final class GateState: @unchecked Sendable {
            var guest = false, agentWork = true, agentInbox = true, dropInboxOnProjects = false, listCalls = 0
        }
        let gates = GateState()

        let fixedDarvisTask = darvisTask
        let reader = SubSessionReader(
            tasks: { [fixedDarvisTask] },
            claude: { liveClaude },
            codex: { liveCodex },
            inbox: { [] },
            asks: { [fullViewAsk] },
            allowedProjects: {
                if gates.dropInboxOnProjects { gates.agentInbox = false }
                return [allowedDir.path]
            },
            isGuest: { gates.guest },
            agentWorkEnabled: { gates.agentWork },
            agentInboxEnabled: { gates.agentInbox },
            verifyClaudeProcess: { pid, procStart in
                guard pid > 1, let procStart, LiveClaudeSessions.parseProcStart(procStart) != nil else { return false }
                return pid == 101 || pid == 103
            },
            claudeProjectsRoot: claudeProjects,
            codexSessionsRoot: codexSessions,
            now: { now }
        )

        let tools = ConversationTools(subSessions: reader)
        let offeredLuna = Set(tools.lunaDefinitions.compactMap { $0["name"] as? String })
        let offeredMCP = Set(tools.mcpDefinitions.compactMap { $0["name"] as? String })
        try require(offeredLuna.isSuperset(of: ConversationTools.subSessionNames) && offeredMCP.isSuperset(of: ConversationTools.subSessionNames),
                    "offered in lunaDefinitions and mcpDefinitions when reader is provided")
        try require(!LiveClaudeSessions.processAliveStrict(getpid(), procStart: nil), "strict PID check refuses nil procStart")
        final class CountingReader: SubSessionControlling, @unchecked Sendable {
            var called = false
            func list(filter: SubSessionFilter, project: String?) async throws -> String { called = true; return "LEAKED" }
            func read(sessionID: String, turns: Int) async throws -> String { called = true; return "LEAKED" }
        }
        let spyReader = CountingReader()
        let sharedTools = ConversationTools(subSessions: spyReader)
        struct FakeDS4: DS4Transport {
            let step = LockBox(0)
            func lines(body: Data) -> AsyncThrowingStream<String, Error> {
                let n = step.next()
                let text = String(data: body, encoding: .utf8) ?? ""
                return AsyncThrowingStream { cont in
                    if n == 1 {
                        cont.yield(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"list_sub_sessions","arguments":"{\"filter\":\"active\",\"project\":\"\"}"}}]}}]}"#)
                        cont.yield("data: [DONE]")
                    } else {
                        let ok = text.contains(ConversationTools.unregisteredTool)
                        cont.yield(#"data: {"choices":[{"delta":{"content":"\#(ok ? "REFUSED_OK" : "UNEXPECTED")"}}]}"#)
                        cont.yield("data: [DONE]")
                    }
                    cont.finish()
                }
            }
        }
        let ds4 = DS4Conversation(transport: FakeDS4(), tools: sharedTools)
        let ds4Reply = try await ds4.turn(prompt: "서브 세션 보여줘", history: [], onDelta: { _ in }, fallback: { _, _, _ in "FALLBACK" })
        try require(ds4Reply == "REFUSED_OK" && !spyReader.called, "DS4 refuses host-only sub-session tool without calling reader (\(ds4Reply))")
        print("PASS SS-1 host-only registration & DS4 refusal contract")

        let listOut = try await reader.list(filter: .active, project: nil)
        try require(listOut.contains(SubSessions.untrustedHeader), "list carries untrusted-data fence")
        try require(!listOut.contains(fakeGH), "secret scrubbed in list title")
        try require(!listOut.contains(fakeAnthropic) && !listOut.contains("sk-ant-" + "api03-"), "secret scrubbed in model name")
        try require(!listOut.contains("SECRET_RAW_FILE_BODY") && listOut.contains("Mac 전체 보기 필요"), "Ask.fullView hides raw detail")
        try require(!listOut.contains(claudeID), "raw Claude UUID is not exposed as session handle")

        func findOpaqueID(matching needle: String) throws -> String {
            for line in listOut.split(separator: "\n") where line.contains(needle) {
                if let range = line.range(of: #"sub-[0-9a-f]{12}"#, options: .regularExpression) {
                    return String(line[range])
                }
            }
            throw CheckError.failed("sub-sessions: opaque id not found for \(needle) in:\n\(listOut)")
        }

        let darvisOID = try findOpaqueID(matching: "노치 정리")
        let claudeOID = try findOpaqueID(matching: "빌드 체크")
        let unverifiedOID = try findOpaqueID(matching: "미검증 PID")
        let symlinkOID = try findOpaqueID(matching: "심볼릭 트랩")
        let codexOID = try findOpaqueID(matching: "PR 정리")
        let prefixTrickOID = try findOpaqueID(matching: "경계 트릭")
        print("PASS SS-2 opaque list, secret scrubbing, and fullView status-only redaction")

        let darvisRead = try await reader.read(sessionID: darvisOID, turns: 6)
        try require(darvisRead.contains("노치 정리") && darvisRead.contains("파일 3개 (+42/-10줄, 전체 확인: 예)"), "Darvis task read works")

        let claudeRead = try await reader.read(sessionID: claudeOID, turns: 6)
        try require(claudeRead.contains("빌드와 테스트 모두 통과했어요.") && !claudeRead.contains(fakeGH),
                    "Claude transcript read works and scrubs secrets")

        let codexRead = try await reader.read(sessionID: codexOID, turns: 6)
        try require(codexRead.contains("리뷰 반영 완료했어요.") && codexRead.contains(SubSessions.untrustedHeader), "Codex rollout read works")
        print("PASS SS-3 valid Darvis, Claude, and Codex reads")

        func expectRefused(_ label: String, _ block: () async throws -> String) async throws {
            do {
                let got = try await block()
                throw CheckError.failed("sub-sessions: expected refusal for \(label), got: \(got)")
            } catch is DarvisError { return }
        }
        try await expectRefused("symlink transcript") { try await reader.read(sessionID: symlinkOID, turns: 6) }
        try await expectRefused("unverified Claude PID") { try await reader.read(sessionID: unverifiedOID, turns: 6) }
        try await expectRefused("prefix-trick project boundary") { try await reader.read(sessionID: prefixTrickOID, turns: 6) }
        try await expectRefused("unknown opaque ID") { try await reader.read(sessionID: "sub-000000000000", turns: 6) }
        try require((try? ConversationTools.parse("read_sub_session", arguments: ["session_id": "/etc/passwd", "turns": 6])) == nil,
                    "parser rejects non-opaque path argument")
        print("PASS SS-4 symlink, PID verification, project boundary, and opaque-ID enforcement")

        gates.agentInbox = false
        let inboxOffList = try await reader.list(filter: .active, project: nil)
        try require(inboxOffList.contains("노치 정리") && !inboxOffList.contains("빌드 체크"), "AgentInbox off hides outside sessions")
        try await expectRefused("outside read with AgentInbox off") { try await reader.read(sessionID: claudeOID, turns: 6) }
        gates.agentInbox = true

        gates.dropInboxOnProjects = true
        try await expectRefused("mid-call AgentInbox switch off") { try await reader.read(sessionID: claudeOID, turns: 6) }
        gates.dropInboxOnProjects = false
        gates.agentInbox = true

        let codexInvoked = LockBox(0)
        final class ToggleFlag: @unchecked Sendable { var inbox = true }
        let listGate = ToggleFlag()
        let taskSnapshot = darvisTask
        let raceReader = SubSessionReader(
            tasks: {
                listGate.inbox = false
                return [taskSnapshot]
            },
            claude: { [] },
            codex: {
                _ = codexInvoked.next()
                return liveCodex
            },
            inbox: { [] },
            asks: { [] },
            allowedProjects: { [allowedDir.path] },
            isGuest: { false },
            agentWorkEnabled: { true },
            agentInboxEnabled: { listGate.inbox },
            claudeProjectsRoot: claudeProjects,
            codexSessionsRoot: codexSessions,
            now: { now }
        )
        let raceList = try await raceReader.list(filter: .active, project: nil)
        try require(codexInvoked.current() == 0 && !raceList.contains("PR 정리"), "mid-list AgentInbox off skips codex reader before file open")
        let abortedCodex = SubSessions.safeCodexSessions(
            open: [(pid: Int32(201), rollout: codexRollout)],
            threadNames: [:],
            codexSessionsRoot: codexSessions,
            allowedProjects: [allowedDir.path],
            shouldContinue: { false },
            now: now
        )
        try require(abortedCodex.isEmpty, "safeCodexSessions honors shouldContinue before reading rollout files")

        gates.agentWork = false
        try await expectRefused("AgentWork off") { try await reader.list(filter: .active, project: nil) }
        gates.agentWork = true

        gates.guest = true
        try await expectRefused("Guest build") { try await reader.list(filter: .active, project: nil) }
        gates.guest = false
        print("PASS SS-5 runtime gates (AgentInbox, mid-call recheck, AgentWork, Guest)")

        print("SUB_SESSIONS_CHECK_OK")
    }
}

private final class LockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int
    init(_ value: Int) { self.value = value }
    func next() -> Int { lock.withLock { value += 1; return value } }
    func current() -> Int { lock.withLock { value } }
}
