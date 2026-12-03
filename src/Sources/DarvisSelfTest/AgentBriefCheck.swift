import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func agentBriefChecks() async throws {
        let picture = PointingAttachment(number: 1, kind: .stroke, path: "/x/pointing/a/ref-1.png", seconds: 2.25,
                                         screenRect: .init(CGRect(x: 1, y: 2, width: 3, height: 4)))
        try require(!AgentBrief.needsBrief(words: "테스트도 돌려 줘", isFollowUp: true, attachments: [])
                    && AgentBrief.needsBrief(words: "테스트도 돌려 줘", isFollowUp: true, attachments: [picture])
                    && AgentBrief.needsBrief(words: "테스트", isFollowUp: false, attachments: [])
                    && AgentBrief.needsBrief(words: Array(repeating: "단어", count: 16).joined(separator: " "), isFollowUp: true, attachments: []),
                    "a short follow-up without pictures skips the brief; new, long or pointed requests get one")
        let context = AgentBrief.Context(turns: [.init(role: .user, text: "카드 그리드 만들어 줘"), .init(role: .assistant, text: "6칸으로 만들었어요")],
                                         frontmost: "Google Chrome · Darvis demo", chromeURL: "http://localhost:3000/")
        let input = AgentBrief.input(words: "이거 3칸으로 바꿔 [이미지 1]", agent: "Claude Code", context: context, attachments: [picture])
        try require(input.contains("받을 에이전트: Claude Code") && input.contains("사용자의 말: 이거 3칸으로 바꿔 [이미지 1]")
                    && input.contains("6칸으로 만들었어요") && input.contains("Google Chrome · Darvis demo") && input.contains("http://localhost:3000/")
                    && input.contains("그림 1: 말한 지 2.2초에") && !input.contains("/x/pointing"),
                    "the writer hears the words, the chain, the screen, the Chrome tab and the pictures (not their paths)")
        try require(AgentBrief.system.contains("지어내지 마세요") && AgentBrief.system.contains("도구는 쓰지"), "the writer is told not to invent requirements or use tools")

        let words = "클로드한테 이거 3칸으로 바꿔 달라고 해 [이미지 1]"
        let model = "목표: 카드 그리드를 3칸으로 바꾼다\n요구 사항:\n1. 그리드를 3칸으로\n참조: 그림 1의 6칸 카드 그리드\n원문: 지어낸 원문"
        let accepted = AgentBrief.accept(model, words: words, attachments: [picture]) ?? ""
        try require(accepted.hasPrefix("목표: 카드 그리드를 3칸으로 바꾼다") && !accepted.contains("지어낸 원문")
                    && accepted.contains("1. /x/pointing/a/ref-1.png (pointed at 2.2 s)") && accepted.hasSuffix("원문: \(words)"),
                    "the brief keeps the model's goal and requirements; paths and the exact words are added by code, words last")
        try require(AgentBrief.accept("  ", words: words, attachments: []) == nil, "an empty brief falls back")
        try require(AgentBrief.accept(String(repeating: "가", count: 4 * (300 + 3 * words.count) + 1), words: words, attachments: []) == nil,
                    "a brief over four times a sensible length falls back")
        try require(AgentBrief.accept("목표: 배포\n1. password: hunter22secret 로 로그인", words: words, attachments: []) == nil,
                    "a brief carrying a credential falls back")
        try require(!AgentBrief.pictureLines([picture]).contains("Read") && AgentBrief.pictureLines([picture], canRead: true).contains("Read로 열어")
                    && !accepted.contains("Read"),
                    "only sessions with a Read tool are told to open the picture with Read")
        let started = Date()
        let noTab = await ChromeTabReader.currentURL(portName: "app.darvis.chrome.absent-\(UUID())")
        try require(noTab == nil && Date().timeIntervalSince(started) < 0.5, "no connected Chrome tab answers nil at once")
        try require(AgentBrief.fallback("이거 3칸으로 바꿔", attachments: [picture]) == "이거 3칸으로 바꿔\n\n" + AgentBrief.pictureLines([picture])
                    && AgentBrief.fallback("그대로", attachments: []) == "그대로", "the fallback is the request as before plus picture paths")

        let seen = WriterLog()
        let good: AgentBrief.Writer = { system, input, images in
            await seen.add(system: system, input: input, images: images)
            return "목표: 바꾼다\n요구 사항:\n1. 3칸"
        }
        let written = await AgentBrief.write(words: words, request: "이거 3칸으로 바꿔", agent: "Claude Code", context: .init(), attachments: [picture], writer: good)
        let seenImages = await seen.images
        try require(written.byModel && written.text.hasPrefix("목표: 바꾼다") && written.text.hasSuffix("원문: \(words)")
                    && seenImages == [picture], "a working writer gets the pictures once and its brief is used")
        let broken: AgentBrief.Writer = { _, _, _ in throw DarvisError.transport("down") }
        let failed = await AgentBrief.write(words: words, request: "이거 3칸으로 바꿔", agent: "Codex", context: .init(), attachments: [picture], writer: broken)
        try require(!failed.byModel && failed.text == AgentBrief.fallback("이거 3칸으로 바꿔", attachments: [picture]), "a failing writer falls back to words and paths")
        let cancelled = WriterLog()
        let slow: AgentBrief.Writer = { _, _, _ in
            do { try await Task.sleep(for: .seconds(5)) } catch { await cancelled.markCancelled(); throw error }
            return "목표: 늦음"
        }
        let lateStarted = Date()
        let late = await AgentBrief.write(words: words, request: "이거", agent: "Codex", context: .init(), attachments: [], writer: slow, timeout: .milliseconds(200))
        try await Task.sleep(for: .milliseconds(50))
        let wasCancelled = await cancelled.cancelled
        try require(!late.byModel && late.text == "이거" && Date().timeIntervalSince(lateStarted) < 1 && wasCancelled,
                    "a writer slower than the limit is cancelled and the words go as they were")
        let secret = await AgentBrief.write(words: "토큰은 sk-abcdefghijklmnopqrstuv 야", request: "토큰은 sk-abcdefghijklmnopqrstuv 야", agent: "Codex",
                                            context: .init(), attachments: [], writer: good)
        try require(!secret.byModel, "words with a credential never reach the writer")
        let body = (0..<3).map { _ in String(repeating: "QUJD", count: 12) }.joined(separator: "\n")
        let pasted = AgentBrief.Context(turns: [ConversationMessage(role: .user, text: "이거 저장해 줘\n" + body)])
        let leakLog = WriterLog()
        let watching: AgentBrief.Writer = { system, input, images in
            await leakLog.add(system: system, input: input, images: images)
            return "목표: 바꾼다"
        }
        let keyed = await AgentBrief.write(words: "이 화면 고쳐 줘", request: "이 화면 고쳐 줘", agent: "Codex", context: pasted, attachments: [], writer: watching)
        let keyedInputs = await leakLog.inputCount
        try require(!keyed.byModel && keyedInputs == 0, "a key body in a recent turn never reaches the brief writer")
        let tokenTab = AgentBrief.Context(chromeURL: "https://example.com/cb?token=" + String(repeating: "Zq9x", count: 6))
        let tabbed = await AgentBrief.write(words: "이 페이지 고쳐 줘", request: "이 페이지 고쳐 줘", agent: "Codex", context: tokenTab, attachments: [], writer: watching)
        let tabInputs = await leakLog.inputCount
        try require(!tabbed.byModel && tabInputs == 0, "a token in the Chrome tab address never reaches the brief writer")

        try await hostBriefCheck()
    }

    static func hostBriefCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-brief-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("claude-fixture")
        try Data(briefFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root)
        let picture = try syntheticPointing(digit: 5, base: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], claudeExecutable: script, approvalDirectory: root,
                              briefWriter: { _, _, images in "목표: 숫자를 확인한다\n요구 사항:\n1. 그림 \(images.count)장을 본다" },
                              screenContext: { ("Preview · fixture", nil) })
        func request(_ text: String, parent: UUID? = nil, pictures: [PointingAttachment] = []) -> TaskRequest {
            var request = TaskRequest(kind: .claude, prompt: text, target: "Claude Code", parentTaskID: parent)
            request.agentConversation = true; request.codexPrompt = .init(original: "클로드한테 " + text, text: text)
            if !pictures.isEmpty { request.attachments = pictures }
            return request
        }
        func wait(_ id: UUID) async throws -> TaskRecord {
            for _ in 0..<400 {
                if let task = await store.get(id), task.status.isTerminal { return task }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CheckError.failed("brief fixture timeout")
        }
        let first = try await wait(try await host.submit(request("이거 숫자 뭐야 [이미지 1]", pictures: [picture])).id)
        try require(first.status == .completed && first.brief?.writer != nil && first.brief?.original == "클로드한테 이거 숫자 뭐야 [이미지 1]"
                    && first.brief?.text.hasPrefix("목표: 숫자를 확인한다") == true && first.brief?.text.hasSuffix("원문: 클로드한테 이거 숫자 뭐야 [이미지 1]") == true,
                    "the brief and the words are stored on the record (\(first.error ?? first.result ?? ""))")
        try require(first.result?.hasPrefix("BRIEF+1IMAGE") == true, "Claude Code got the brief as text and the picture as an image block (\(first.result ?? ""))")
        let short = try await wait(try await host.submit(request("고마워", parent: first.id)).id)
        try require(short.brief == nil && short.result == "PLAIN", "a short follow-up without pictures goes as it is")
    }

    private static var briefFixture: String { #"""
#!/usr/bin/env python3
import json,sys,os
args=sys.argv[1:]
def emit(v): print(json.dumps(v),flush=True)
session=args[args.index('--resume' if '--resume' in args else '--session-id')+1]
init=json.loads(sys.stdin.readline())
if '--resume' in args: emit({'type':'system','subtype':'session_title_changed','session_id':session})
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id']}})
content=json.loads(sys.stdin.readline())['message']['content']
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['WebSearch','WebFetch'],'mcp_servers':[],'permissionMode':'default'})
if isinstance(content,list):
 text=content[0]['text']; images=[c for c in content[1:] if c['type']=='image' and c['source']['media_type']=='image/png' and len(c['source']['data'])>100]
 result=('BRIEF' if text.startswith('목표:') and '참고 이미지' in text and '원문:' in text.splitlines()[-1] else 'RAW')+'+%dIMAGE'%len(images)
else:
 result='PLAIN' if content=='고마워' else 'OTHER:'+content
emit({'type':'result','subtype':'success','session_id':session,'is_error':False,'result':result})
"""# }
}

private actor WriterLog {
    var images: [PointingAttachment] = []
    var cancelled = false
    var inputCount = 0
    func add(system: String, input: String, images: [PointingAttachment]) { self.images += images; inputCount += 1 }
    func markCancelled() { cancelled = true }
}
