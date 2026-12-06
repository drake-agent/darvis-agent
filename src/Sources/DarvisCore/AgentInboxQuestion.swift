#if os(macOS)
import Foundation
import Darwin

extension AgentInbox {
    public static let askHelp = """
    darvis-agent-hook ask — 에이전트가 Alex에게 선택지 또는 자유 답변 질문하기

    사용법
      darvis-agent-hook ask --id <question-id> --question "질문"
                            [--options "A,B,C"] [--option "D"] [--allow-freeform] [--why "맥락"]
                            [--agent claude|codex|agy] [--session <id>] [--cwd <폴더>] [--wait 초] [--endpoint 파일] [--json]
      darvis-agent-hook ask --id <question-id> --withdraw    열려 있는 질문 카드 거두기
    --id              바뀌지 않는 질문 이름: 영문, 숫자, _ . : -
    --question        노치에 보일 질문 (80자까지)
    --options         선택지 목록(쉼표 구분, 2~6개) · --option 반복 가능 (없으면 자유 답변 허용)
    --allow-freeform  선택지와 함께 직접 입력도 허용
    --why             배경 설명 한 줄 (300자까지)
    --wait            기다릴 시간 (기본 600초, 최대 600초)

    출력과 종료 코드
      <답변 텍스트>  0  답변됨 (--json이면 {"decision":"allow","answer":"..."})
      dismissed     1  취소/거절됨
      (없음)        2  Darvis 꺼짐 · 잘못된 입력
      pending       3  아직 답 없음 — 카드는 Darvis에 남고 같은 --id로 다시 물으면 답이 와요.
    """

    public enum AskExit: Int32 { case answered = 0, dismissed = 1, noAnswer = 2, pending = 3 }

    public struct AskCommand: Equatable, Sendable {
        public var request: AskRequest
        public var wait: TimeInterval
        public var endpoint: URL
        public var json: Bool
    }

    public static func parseAsk(_ arguments: [String],
                                environment: [String: String] = ProcessInfo.processInfo.environment,
                                cwd: String = FileManager.default.currentDirectoryPath) -> AskCommand? {
        var id: String?, question: String?, why = "", agent = Agent.claude, session: String?, folder = cwd
        var options: [String] = [], allowFreeform = false, json = false
        var wait = decisionWait, endpoint = endpointURL(), withdraw = false
        var queue = arguments[...]
        while let argument = queue.popFirst() {
            switch argument {
            case "--withdraw": withdraw = true; continue
            case "--allow-freeform": allowFreeform = true; continue
            case "--json": json = true; continue
            default: break
            }
            guard let value = queue.popFirst() else { return nil }
            switch argument {
            case "--id": id = value
            case "--question": question = value
            case "--options":
                let split = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                options.append(contentsOf: split)
            case "--option":
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { options.append(trimmed) }
            case "--why": why = value
            case "--agent":
                guard let named = Agent(rawValue: value.trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
                agent = named
            case "--session": session = value
            case "--cwd": folder = value
            case "--wait": guard let seconds = TimeInterval(value), seconds > 0, seconds <= decisionWait else { return nil }; wait = seconds
            case "--endpoint": endpoint = URL(fileURLWithPath: value)
            default: return nil
            }
        }
        guard let id, let title = question ?? (withdraw ? id : nil) else { return nil }
        let effectiveFreeform: Bool? = (allowFreeform || options.isEmpty || withdraw) ? true : nil
        let effectiveOptions: [String]? = (withdraw || options.isEmpty) ? nil : options
        let sessionID = session ?? environment["DARVIS_SESSION_ID"] ?? "ask-\(getppid())"
        guard var request = AskRequest(agent: agent, sessionID: sessionID, cwd: folder, tool: id, detail: why,
                                       title: title, options: effectiveOptions, allowFreeform: effectiveFreeform).validated()
        else { return nil }
        if withdraw { request.withdraw = true }
        return AskCommand(request: request, wait: wait, endpoint: endpoint, json: json)
    }

    public static func runAsk(_ arguments: [String]) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        if arguments == ["-h"] || arguments == ["--help"] {
            FileHandle.standardOutput.write(Data((askHelp + "\n").utf8))
            return AskExit.noAnswer.rawValue
        }
        guard let command = parseAsk(arguments) else {
            FileHandle.standardError.write(Data((askHelp + "\n").utf8))
            return AskExit.noAnswer.rawValue
        }
        var request = command.request
        request.wait = command.wait
        guard let endpoint = readEndpoint(command.endpoint) else { return AskExit.noAnswer.rawValue }
        if request.withdraw == true {
            guard let body = try? JSONEncoder().encode(request),
                  post(body: body, to: endpoint, token: endpoint.token, path: askPath, timeout: 2) == .accepted
            else { return AskExit.noAnswer.rawValue }
            FileHandle.standardOutput.write(Data("withdrawn\n".utf8))
            return 0
        }
        switch askQuestion(request, to: endpoint, wait: command.wait + 2) {
        case .answer(let decision, let answer, let delivery):
            let payload: Data
            if command.json {
                let row: [String: String] = decision == .allow
                    ? ["decision": "allow", "answer": answer ?? ""]
                    : ["decision": "deny"]
                payload = ((try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()) + Data("\n".utf8)
            } else if decision == .allow {
                payload = Data(((answer ?? "allow") + "\n").utf8)
            } else {
                payload = Data("dismissed\n".utf8)
            }
            do {
                try FileHandle.standardOutput.write(contentsOf: payload)
                if let delivery { acknowledgeDecision(delivery, to: endpoint) }
            } catch {}
            return decision == .allow ? AskExit.answered.rawValue : AskExit.dismissed.rawValue
        case .kept:
            FileHandle.standardOutput.write(Data("pending\n".utf8))
            return AskExit.pending.rawValue
        case .none:
            return AskExit.noAnswer.rawValue
        }
    }
}
#endif
