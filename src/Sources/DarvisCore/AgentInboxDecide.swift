#if os(macOS)
import Foundation
import Darwin

extension AgentInbox {
    public static let decideHelp = """
    darvis-agent-hook decide — 에이전트가 Alex에게 일 단위 결정 하나를 묻기

    사용법
      darvis-agent-hook decide --id <action-id> --title "제목" [--why "이유 한 줄"]
                               [--agent claude|codex] [--session <id>] [--cwd <폴더>] [--wait 초] [--endpoint 파일]
      darvis-agent-hook decide --id <action-id> --withdraw    다른 곳에서 정해진 결정의 카드를 거두기 (Dasks 등)
    --id      바뀌지 않는 행동 이름: 영문, 숫자, _ . : - (예: launch-cut)
    --title   노치에 보일 제목 (80자까지)
    --why     이유 한 줄 (300자까지)
    --wait    기다릴 시간 (기본 600초, 최대 600초)

    출력과 종료 코드
      allow    0  허용
      deny     1  거절
      (없음)   2  Darvis 꺼짐 · 잘못된 입력 — 에이전트가 스스로 정해요
      pending  3  아직 답 없음 — 카드는 답할 때까지 Darvis에 남아요. 같은 --id로 다시 물으면 그 사이 받은 답이 와요.
    """

    public enum DecideExit: Int32 { case allow = 0, deny = 1, noAnswer = 2, pending = 3 }

    public struct DecideCommand: Equatable, Sendable {
        public var request: AskRequest
        public var wait: TimeInterval
        public var endpoint: URL
    }

    public static func parseDecide(_ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment,
                                   cwd: String = FileManager.default.currentDirectoryPath) -> DecideCommand? {
        var id: String?, title: String?, why = "", agent = Agent.claude, session: String?, folder = cwd
        var wait = decisionWait, endpoint = endpointURL(), withdraw = false
        var queue = arguments[...]
        while let argument = queue.popFirst() {
            if argument == "--withdraw" { withdraw = true; continue }
            guard let value = queue.popFirst() else { return nil }
            switch argument {
            case "--id": id = value
            case "--title": title = value
            case "--why": why = value
            case "--agent": guard let named = Agent(rawValue: value) else { return nil }; agent = named
            case "--session": session = value
            case "--cwd": folder = value
            case "--wait": guard let seconds = TimeInterval(value), seconds > 0, seconds <= decisionWait else { return nil }; wait = seconds
            case "--endpoint": endpoint = URL(fileURLWithPath: value)
            default: return nil
            }
        }
        guard let id, let title = title ?? (withdraw ? id : nil) else { return nil }
        let sessionID = session ?? environment["DARVIS_SESSION_ID"] ?? "decide-\(getppid())"
        guard var request = AskRequest(agent: agent, sessionID: sessionID, cwd: folder, tool: id, detail: why, title: title).validated()
        else { return nil }
        if withdraw { request.withdraw = true }
        return DecideCommand(request: request, wait: wait, endpoint: endpoint)
    }

    public static func runDecide(_ arguments: [String]) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        if arguments == ["-h"] || arguments == ["--help"] {
            FileHandle.standardOutput.write(Data((decideHelp + "\n").utf8))
            return DecideExit.noAnswer.rawValue
        }
        guard let command = parseDecide(arguments) else {
            FileHandle.standardError.write(Data((decideHelp + "\n").utf8))
            return DecideExit.noAnswer.rawValue
        }
        var request = command.request
        request.wait = command.wait
        guard let endpoint = readEndpoint(command.endpoint) else { return DecideExit.noAnswer.rawValue }
        if request.withdraw == true {
            guard let body = try? JSONEncoder().encode(request),
                  post(body: body, to: endpoint, token: endpoint.token, path: askPath, timeout: 2) == .accepted
            else { return DecideExit.noAnswer.rawValue }
            FileHandle.standardOutput.write(Data("withdrawn\n".utf8))
            return 0
        }
        switch askDecision(request, to: endpoint, wait: command.wait + 2) {
        case .answer(let decision, let delivery):
            do {
                try FileHandle.standardOutput.write(contentsOf: Data("\(decision.rawValue)\n".utf8))
                if let delivery { acknowledgeDecision(delivery, to: endpoint) }
            } catch {
            }
            return decision == .allow ? DecideExit.allow.rawValue : DecideExit.deny.rawValue
        case .kept:
            FileHandle.standardOutput.write(Data("pending\n".utf8))
            return DecideExit.pending.rawValue
        case .none:
            return DecideExit.noAnswer.rawValue
        }
    }
}
#endif
