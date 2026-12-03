import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func codingSecretCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-coding-secret-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let codexLog = root.appendingPathComponent("codex-calls.jsonl"), claudeLog = root.appendingPathComponent("claude-lines.jsonl")
        let codex = root.appendingPathComponent("codex-fixture"), claude = root.appendingPathComponent("claude-fixture")
        try Data(codingSecretCodexFixture(log: codexLog.path).utf8).write(to: codex)
        try Data(codingSecretClaudeFixture(log: claudeLog.path).utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude,
                              approvalDirectory: root, keepGoing: false)
        let refusal = SecretText.codingRefusal
        try require(refusal == "인증키·비밀번호로 보이는 내용 있음 · 지운 뒤 다시 보내기", "the refusal line")

        let token = "sk-" + String(repeating: "a1B2", count: 6)
        let bodyLine = String(repeating: "MIIEvQIBADANBgkqhkiG9w0BAQEFAASC", count: 2)
        let keyBody = Array(repeating: bodyLine, count: 4)
        func codexCalls(_ method: String) throws -> [[String: Any]] {
            guard let text = try? String(contentsOf: codexLog, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .filter { $0["method"] as? String == method }
        }
        func claudeUserLines() -> [String] {
            ((try? String(contentsOf: claudeLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { $0.contains("\"user\"") }
        }
        func ended(_ id: UUID) async throws -> TaskRecord { try await inputRecord(store, id: id) { $0.status.isTerminal } }
        func claudeRequest(_ text: String) -> TaskRequest {
            var request = TaskRequest(kind: .claude, prompt: text, target: "Claude Code", projectPath: project.path)
            request.codexPrompt = .init(original: "클로드 코드에서 " + text, text: text)
            return request
        }
        func expectRefusal(_ label: String, _ action: () async throws -> Void) async throws {
            do { try await action(); throw CheckError.failed("\(label): accepted") }
            catch let error as DarvisError { try require(error.localizedDescription == refusal, "\(label): throws the refusal line (\(error.localizedDescription))") }
        }

        try require(SecretText.refusesCodingSend("이 키로 배포해 줘 " + token), "a credential match is refused")
        try require(!SecretText.containsCredentials(keyBody.joined(separator: "\n")) && SecretText.refusesCodingSend(keyBody.joined(separator: "\n")),
                    "a bare key body only scrub sees is refused")
        try require(SecretText.refusesCodingSend(keyBody.joined(separator: "\r") + "\r이 키로 접속해 줘"), "lone CR line endings are judged as lines")
        try require(SecretText.refusesCodingSend("로그인 password:", paths: ["/tmp/hunter2secret.png"])
                    && !SecretText.refusesCodingSend("로그인 password:") && !SecretText.refusesCodingSend("/tmp/hunter2secret.png"),
                    "a pattern spanning the text and a path is refused")
        try require(SecretText.refusesCodingSend("이 그림 봐 줘", paths: ["/tmp/\(token).png"]), "an attachment path holding a key is refused")
        try require(!SecretText.refusesCodingSend("README의 오타를 고쳐 줘\r\n테스트도 돌려 줘", paths: ["/tmp/ref-1.png"]), "clean text and paths pass")

        let slackHook = ["https://hooks.slack", ".com/services/", "T0FAKE0000", "/", "B0FAKE0000", "/", "FAKEfakeFAKEfakeFAKEfake"].joined()
        let discordHook = ["https://discord", ".com/api/webhooks/", "100000000000000000", "/",
                           String(repeating: "FAKEfake-_", count: 7)].joined()
        let diffLine = { (url: String) in "+    let webhook = \"\(url)\"\n" }
        try require(SecretText.refusesCodingSend("diff --git a/notify.swift b/notify.swift\n" + diffLine(slackHook)), "a Slack webhook URL in a diff is refused")
        try require(SecretText.refusesCodingSend("알림 보내 줘 " + slackHook.replacingOccurrences(of: "https://", with: "")),
                    "a Slack webhook URL without its scheme is refused")
        try require(SecretText.refusesCodingSend(diffLine(discordHook)), "a Discord webhook URL in a diff is refused")
        try require(SecretText.refusesCodingSend(diffLine(discordHook.replacingOccurrences(of: "discord.com", with: "discordapp.com"))),
                    "an old discordapp.com webhook URL is refused")
        try require(SecretText.refusesCodingSend(diffLine("https://deploy:FAKEpass99@git.example.com/repo.git")),
                    "a URL with user:password@ is refused")
        for hook in [slackHook, discordHook] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: ["webhook": hook]), as: UTF8.self)
            try require(json.contains("\\/") && SecretText.refusesCodingSend("+" + json + "\n"), "a webhook URL written as JSON is refused")
        }
        try require(SecretText.refusesCodingSend(diffLine(slackHook.replacingOccurrences(of: "hooks.slack.com", with: "hooks.slack-gov.com"))),
                    "a GovSlack webhook URL is refused")
        try require(!SecretText.scrub(diffLine(slackHook)).contains("FAKEfakeFAKE") && !SecretText.scrub(diffLine(discordHook)).contains("FAKEfake-_"),
                    "scrub cuts the webhook secret")
        try require(!SecretText.refusesCodingSend("""
            +// Slack 문서: https://api.slack.com/messaging/webhooks, 주소는 https://hooks.slack.com/services/ 로 시작한다
            +let url = "https://hooks.slack.com/services/\\(team)/\\(channel)/\\(secret)"
            +// Discord: https://discord.com/api/webhooks/{webhook.id}/{webhook.token}
            +let base = URL(string: "https://discord.com/api/webhooks/")!
            """), "a diff that only mentions the webhook hosts passes")

        let storeFiles = root.appendingPathComponent("store")
        func storedText() -> String {
            let files = FileManager.default.enumerator(at: storeFiles, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        }
        func expectRefusedAtSubmit(_ label: String, _ request: TaskRequest, on client: HostClient? = nil) async throws {
            let before = await store.all().map(\.id)
            try await expectRefusal(label) { _ = try await (client ?? host).submit(request) }
            try await Task.sleep(for: .milliseconds(100))
            let after = await store.all()
            try require(after.map(\.id) == before && !after.contains { $0.requestID == request.requestID },
                        "\(label): the task list is unchanged")
            try require(!storedText().contains(token) && !storedText().contains(bodyLine), "\(label): no key on disk")
            try require(try codexCalls("turn/start").isEmpty && claudeUserLines().isEmpty, "\(label): no turn/start, no Claude Code prompt line")
        }

        try await expectRefusedAtSubmit("row 1", .init(kind: .codex, prompt: "이 토큰으로 배포해 줘 " + token, projectPath: project.path))

        try await expectRefusedAtSubmit("row 2", .init(kind: .codex, prompt: keyBody.joined(separator: "\r\n") + "\r\n이 키로 서버에 접속해 줘",
                                                       projectPath: project.path))

        let picture = try syntheticPointing(digit: 3, base: root)
        var keyedPicture = picture
        keyedPicture.path = URL(fileURLWithPath: picture.path).deletingLastPathComponent().appendingPathComponent("\(token).png").path
        try FileManager.default.copyItem(atPath: picture.path, toPath: keyedPicture.path)
        var pictureRequest = TaskRequest(kind: .codex, prompt: "이 그림 봐 줘 [이미지 1]", target: CodingAgent.codex.title)
        pictureRequest.agentConversation = true
        pictureRequest.codexPrompt = .init(original: pictureRequest.prompt, text: pictureRequest.prompt)
        pictureRequest.attachments = [keyedPicture]
        try await expectRefusedAtSubmit("row 3", pictureRequest)

        var spanning = TaskRequest(kind: .codex, prompt: "로그인 고쳐 줘 password:", target: CodingAgent.codex.title)
        spanning.agentConversation = true
        spanning.codexPrompt = .init(original: spanning.prompt, text: spanning.prompt)
        var spanPicture = picture
        spanPicture.path = URL(fileURLWithPath: picture.path).deletingLastPathComponent().appendingPathComponent("hunter2secret.png").path
        try FileManager.default.copyItem(atPath: picture.path, toPath: spanPicture.path)
        spanning.attachments = [spanPicture]
        try await expectRefusedAtSubmit("row 3 spanning", spanning)
        try require(!storedText().contains("hunter2secret"), "row 3 spanning: the path is not on disk")

        let writerCalls = CodingSecretWriterLog()
        let briefHost = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude,
                                   approvalDirectory: root, briefWriter: { _, input, images in
                                       await writerCalls.add(input, images.map(\.path)); return "목표: 그림을 본다" }, keepGoing: false)
        var briefRequest = pictureRequest
        briefRequest.requestID = UUID()
        try await expectRefusedAtSubmit("row 3 with a writer", briefRequest, on: briefHost)
        try require(await writerCalls.count == 0, "row 3 with a writer: the brief writer got nothing")

        try await expectRefusedAtSubmit("row 4", claudeRequest("이 토큰으로 배포해 줘 " + token))

        var edited = claudeRequest("README 오타를 고쳐 줘")
        edited.codexPrompt?.original = "클로드 코드에서 README 오타를 고쳐 줘 " + token
        let editedRun = try await ended(try await host.submit(edited).id)
        try require(editedRun.status == .completed && claudeUserLines().count == 1,
                    "a key edited out in the confirm sheet does not refuse the send (\(editedRun.status) \(editedRun.error ?? ""))")
        try require(!storedText().contains(token) && !(editedRun.codexPrompt?.original ?? "").contains(token),
                    "a key edited out in the confirm sheet is not kept in the stored words either")

        let cleanCodex = try await ended(try await host.submit(.init(kind: .codex, prompt: "README 오타를 고쳐 줘", projectPath: project.path)).id)
        try require(cleanCodex.status == .completed && cleanCodex.error == nil, "row 5: a clean Codex request runs (\(cleanCodex.status) \(cleanCodex.error ?? ""))")
        try require(try codexCalls("turn/start").count == 1, "row 5: Codex got its turn/start")
        let cleanClaude = try await ended(try await host.submit(claudeRequest("README 오타를 고쳐 줘")).id)
        try require(cleanClaude.status == .completed, "row 5: a clean Claude Code request runs (\(cleanClaude.status) \(cleanClaude.error ?? ""))")
        try require(claudeUserLines().count == 2, "row 5: Claude Code got its prompt line")

        let running = try await host.submit(.init(kind: .codex, prompt: "HOLD 작업", projectPath: project.path))
        _ = try await inputRecord(store, id: running.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
        let steerID = UUID()
        for attempt in ["first", "same request id"] {
            try await expectRefusal("row 6 \(attempt)") { _ = try await host.steer(running.id, text: "이 토큰 써 " + token, requestID: steerID) }
            let now = await store.get(running.id)
            try require(now?.status == .running && (now?.steerNotes ?? []).isEmpty, "row 6 \(attempt): no note stored, the task keeps running")
            try require(try codexCalls("turn/steer").isEmpty, "row 6 \(attempt): no turn/steer")
        }

        try await expectRefusal("row 7") {
            _ = try await host.steerAfterDone(running.id, text: keyBody.joined(separator: "\n") + "\n끝나면 이 키로 배포해 줘", requestID: UUID())
        }
        try require((await store.get(running.id)?.steerNotes ?? []).isEmpty, "row 7: no note stored")
        _ = try await host.steer(running.id, text: "DONE", requestID: UUID())
        let finished = try await ended(running.id)
        await host.deliverSteerAfter()
        try await Task.sleep(for: .milliseconds(300))
        try require(finished.status == .completed, "row 7: the task completes (\(finished.status))")
        try require(await store.all().filter { $0.parentTaskID == running.id }.isEmpty && (try codexCalls("turn/start")).count == 2,
                    "row 7: nothing is handed over when the task completes")
        try require(!storedText().contains(bodyLine), "row 7: no key on disk")

        let beforeFollowUp = await store.all().map(\.id)
        try await expectRefusal("row 8") { _ = try await host.followUp(running.id, text: "이 토큰으로 배포해 줘 " + token, requestID: UUID()) }
        try await Task.sleep(for: .milliseconds(100))
        try require(await store.all().map(\.id) == beforeFollowUp, "row 8: the task list is unchanged")
        try require(try codexCalls("turn/start").count == 2, "row 8: no turn/start")
        try require(!storedText().contains(token), "row 8: no key on disk")

        let keyBriefHost = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude,
                                      approvalDirectory: root, briefWriter: { _, _, _ in "목표: 그림을 본다\n" + keyBody.joined(separator: "\n") },
                                      keepGoing: false)
        var cleanPictureRequest = TaskRequest(kind: .codex, prompt: "이 그림 봐 줘 [이미지 1]", target: CodingAgent.codex.title)
        cleanPictureRequest.agentConversation = true
        cleanPictureRequest.codexPrompt = .init(original: cleanPictureRequest.prompt, text: cleanPictureRequest.prompt)
        cleanPictureRequest.attachments = [picture]
        let briefKeyed = try await ended(try await keyBriefHost.submit(cleanPictureRequest).id)
        try require(briefKeyed.status == .failed && briefKeyed.error == refusal && briefKeyed.brief == nil,
                    "row 9: refused with the refusal line and no brief saved (\(briefKeyed.status) \(briefKeyed.error ?? ""))")
        for _ in 0..<50 where storedText().contains(bodyLine) { try await Task.sleep(for: .milliseconds(20)) }
        try require(!storedText().contains(bodyLine) && (try codexCalls("turn/start")).count == 2, "row 9: no key on disk, no turn/start")

        let fragment = String(bodyLine.prefix(40))
        let missionText = "임무: 이 키로 로그인해 줘\n" + fragment + "\n-----END " + "PRIVATE KEY-----"
        let missionGoal = MissionCommand.parse(missionText) ?? ""
        try require(SecretText.refusesCodingSend(missionText), "row 10: the request trips the rule")
        if SecretText.refusesCodingSend(missionGoal) { print("NOTE: row 10: the parsed goal trips too") }
        let beforeMission = await store.all().map(\.id)
        do {
            _ = try await host.submit(.init(kind: .mission, prompt: missionText, target: "Chrome"))
            throw CheckError.failed("row 10: accepted")
        } catch let error as DarvisError {
            try require(error.localizedDescription.hasPrefix("인증키나 비밀번호로 보이는 내용이 있어 임무를"), "row 10: the mission refusal (\(error.localizedDescription))")
        }
        try require(await store.all().map(\.id) == beforeMission && !storedText().contains(fragment), "row 10: nothing saved")

        let longOriginal = String(repeating: "a ", count: 11_992) + "pass" + "word: " + String(repeating: "z", count: 6)
        try require(SecretText.refusesCodingSend(longOriginal), "row 11: the long original trips the rule")
        var longRequest = TaskRequest(kind: .codex, prompt: "Fix the README typo.", target: CodingAgent.codex.title, projectPath: project.path)
        longRequest.codexPrompt = .init(original: longOriginal, text: longRequest.prompt)
        let longRun = try await ended(try await host.submitCodex(longRequest).id)
        try require(longRun.status == .completed && longRun.codexPrompt?.original == longRequest.prompt && (try codexCalls("turn/start")).count == 3,
                    "row 11: the confirmed prompt is stored as the original and sent (\(longRun.status) \(longRun.error ?? ""))")

        let longPrompt = String(repeating: "fix ", count: 5_749) + "typo"
        func sizedRequest(_ pairs: Int) -> TaskRequest {
            var request = TaskRequest(kind: .codex, prompt: longPrompt, target: CodingAgent.codex.title, projectPath: project.path)
            request.codexPrompt = .init(original: String(repeating: "x ", count: pairs) + "pass" + "word: " + String(repeating: "z", count: 6), text: longPrompt)
            return request
        }
        func encodedSize(_ request: TaskRequest) throws -> Int { try JSONEncoder().encode(request).count }
        var pairs = 1
        while try encodedSize(sizedRequest(pairs + 1)) <= 60_000 { pairs += 1 }
        let edge = sizedRequest(pairs)
        var redactedEdge = edge
        redactedEdge.codexPrompt?.original = SecretText.scrub(edge.codexPrompt?.original ?? "")
        try require(try encodedSize(edge) <= 60_000 && (try encodedSize(redactedEdge)) > 60_000,
                    "row 12: the request fits and its redacted original would not (\(try encodedSize(edge)) / \(try encodedSize(redactedEdge)))")
        let edgeRun = try await ended(try await host.submitCodex(edge).id)
        try require(edgeRun.status == .completed && !(edgeRun.codexPrompt?.original ?? "").contains("z" + String(repeating: "z", count: 5))
                    && (try codexCalls("turn/start")).count == 4,
                    "row 12: accepted, sent, the password not stored (\(edgeRun.status) \(edgeRun.error ?? ""))")

        let chatKey = Array(repeating: String(repeating: "QUJD", count: 12), count: 3)
        let chat = try await store.submit(.init(kind: .conversation, prompt: (["이거 저장해 줘"] + chatKey + ["이 내용 확인해 줘"]).joined(separator: "\r\n"),
                                                target: "Darvis"))
        _ = try await store.update(chat.id, generation: 0, status: .completed, result: "저장했어요")
        let chatWriterCalls = CodingSecretWriterLog()
        let chatHost = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude,
                                  approvalDirectory: root, briefWriter: { _, input, images in
                                      await chatWriterCalls.add(input, images.map(\.path)); return "목표: 화면을 고친다" }, keepGoing: false)
        var screenRequest = TaskRequest(kind: .codex, prompt: "이 화면 고쳐 줘", target: CodingAgent.codex.title)
        screenRequest.agentConversation = true
        screenRequest.codexPrompt = .init(original: screenRequest.prompt, text: screenRequest.prompt)
        _ = try await ended(try await chatHost.submit(screenRequest).id)
        try require(await chatWriterCalls.count == 0, "row 13: the brief writer was not called")
        print("DARVIS_CODING_SECRET_OK")
    }

    private static func codingSecretCodexFixture(log: String) -> String { #"""
#!/usr/bin/python3
import json,sys
LOG=\#(String(reflecting: log))
def emit(v): print(json.dumps(v),flush=True)
def complete(): emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'completed'}}})
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    with open(LOG,'a') as f: f.write(json.dumps(v)+'\n')
    if method=='initialized': continue
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method in ('thread/start','thread/resume'): emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method=='turn/start':
        emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
        if 'HOLD' not in v['params']['input'][0]['text']:
            emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':'turn','delta':'고쳤어요.'}})
            complete()
    elif method=='turn/steer':
        emit({'id':v['id'],'result':{'turnId':'turn'}})
        if v['params']['input'][0]['text']=='DONE':
            emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':'turn','delta':'끝냈어요.'}})
            complete()
    elif method=='turn/interrupt':
        emit({'id':v['id'],'result':{}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'interrupted'}}})
        break
"""# }

    private static func codingSecretClaudeFixture(log: String) -> String { #"""
#!/usr/bin/env python3
import json,os,sys
LOG=\#(String(reflecting: log))
args=sys.argv[1:]
def emit(v): print(json.dumps(v),flush=True)
def read():
    line=sys.stdin.readline()
    with open(LOG,'a') as f: f.write(line if line.endswith('\n') else line+'\n')
    return json.loads(line)
session=args[args.index('--resume' if '--resume' in args else '--session-id')+1]
init=read()
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
prompt=read()['message']['content']
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['Read','Glob','Grep','Edit','Write','Bash','TodoWrite'],'mcp_servers':[],'permissionMode':'default'})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL','permission_denials':[]})
"""# }
}

private actor CodingSecretWriterLog {
    private var calls: [(String, [String])] = []
    var count: Int { calls.count }
    func add(_ input: String, _ paths: [String]) { calls.append((input, paths)) }
}
