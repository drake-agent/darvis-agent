import Foundation

extension LocalAsk {
    public static let help = """
    darvis-ask — Darvis를 스크립트에서 쓰기 (설정 → 연결 → 스크립트 맡기기가 켜져 있어야 해요)

    사용법
      darvis-ask "말" [--wait] [--timeout 초]     Darvis에 한 턴 맡기기 (ask 생략형)
      darvis-ask ask "말" [--wait] [--timeout 초]
      darvis-ask task <id>                        이 소켓으로 맡긴 작업 하나의 상태와 답
      darvis-ask status                           앱이 켜져 있는지, 버전
      darvis-ask tasks [--limit N]                최근 작업과 상태 (N 1–100, 기본 20, 답은 빼고)
      darvis-ask inbox                            답을 기다리는 Claude Code / Codex 세션
      darvis-ask usage                            Claude / Codex 플랜 한도 사용량
    옵션: --json (아래 봉투로 출력, --help --json은 result.help) · --socket 경로 · -- (뒤는 모두 말) · -h, --help
    영어 단어 하나뿐인 말은 오타로 보고 거절해요. 그런 말을 맡길 때는 ask를 붙여요.

    --json 출력 (한 줄, 키 정렬, 날짜 ISO 8601)
      성공: {"ok":true,"result":R,"_meta":{"version":2,"app":"1.0.0"}}
      실패: {"ok":false,"error":{"code":C,"message":"…","nextSteps":["…"],"taskId":"…"?},"_meta":{"version":2,"app":"…"?}}
      _meta.version은 이 JSON 약속의 버전, _meta.app은 답한 Darvis 앱 버전(닿지 못했으면 없음)
    R 모양
      ask (--wait 없이)  {"id","status","needsPerson"}
      ask --wait, task   {"id","status","needsPerson","result"?,"error"?}
      status             {"app","protocolVersion","inbox":bool,"usage":bool}
      tasks              {"tasks":[{"id","kind","status","title","target","createdAt","updatedAt","needsPerson"}]}
      inbox              {"enabled":bool,"total":n,"waiting":[{"agent":"claude|codex","sessionId","cwd","state":"waiting|blocked","message"?,"since","lastSeen"}]}
      usage              {"available":bool,"readings":[{"agent","readAt","stale":bool,"windows":[{"id","title","minutes"?,"usedPercent","resetsAt"?}]}]}
      status 값: queued running awaitingInput awaitingApproval cancelling cancelled completed failed unknown
    오류 코드 C (종료 코드)
      bad_input 2 · darvis_not_running 5 · timeout 4 · incompatible_version 6 · busy 7 · refused 1
    종료 코드: 0 끝남 · 1 거절, 또는 ask --wait 작업이 실패·중단(ok:true, result.status로 구분)
      · 3 사람 확인 대기(ok:true, needsPerson:true) · 4 기다림 끝(작업은 계속, error.taskId)
    """

    public struct Command: Sendable, Equatable {
        public var verb: Verb
        public var text: String?
        public var id: UUID?
        public var limit: Int?
        public var wait = false
        public var timeout: TimeInterval = 300
        public var socket: String?
        public init(verb: Verb, text: String? = nil, id: UUID? = nil, limit: Int? = nil, wait: Bool = false,
                    timeout: TimeInterval = 300, socket: String? = nil) {
            self.verb = verb; self.text = text; self.id = id; self.limit = limit; self.wait = wait
            self.timeout = timeout; self.socket = socket
        }
    }

    public enum Parsed: Sendable, Equatable {
        case help
        case run(Command)
    }

    public static let defaultTaskLimit = 20
    public static let maxTaskLimit = 100

    public static func wantsJSON(_ arguments: [String]) -> Bool {
        arguments.prefix { $0 != "--" }.contains("--json")
    }

    public static func parse(_ arguments: [String]) -> Result<Parsed, Failure> {
        var positional: [String] = []
        var wait = false, timeout: TimeInterval?, socket: String?, limit: Int?
        var iterator = arguments.makeIterator()
        var flagsDone = false
        var named: Int?
        func bad(_ message: String) -> Result<Parsed, Failure> { .failure(Failure(.badInput, message)) }
        while let argument = iterator.next() {
            if flagsDone || !argument.hasPrefix("-") || argument == "-" { positional.append(argument); continue }
            switch argument {
            case "--": flagsDone = true; named = positional.count
            case "-h", "--help": return .success(.help)
            case "--json": break
            case "--wait": wait = true
            case "--timeout":
                guard let value = iterator.next().flatMap(TimeInterval.init), value.isFinite, value > 0, value <= 86_400 else {
                    return bad("--timeout 뒤에 1–86400 사이 초를 써요")
                }
                timeout = value
            case "--socket":
                guard let value = iterator.next(), !value.isEmpty else { return bad("--socket 뒤에 소켓 경로를 써요") }
                guard address(value) != nil else { return bad("--socket 경로가 너무 길어요") }
                socket = value
            case "--limit":
                guard let value = iterator.next().flatMap({ Int($0) }), (1...maxTaskLimit).contains(value) else {
                    return bad("--limit 뒤에 1–\(maxTaskLimit) 사이 수를 써요")
                }
                limit = value
            default: return bad("모르는 옵션: \(argument)")
            }
        }
        let verb: Verb
        var rest = positional
        let free = named ?? positional.count
        if free > 0, let first = rest.first, let known = Verb(rawValue: first) {
            verb = known
            rest.removeFirst()
        } else {
            guard !rest.isEmpty else { return bad("맡길 말이나 명령을 써요") }
            if rest.count == 1, free == 1, rest[0].range(of: "^[A-Za-z][A-Za-z_-]*$", options: .regularExpression) != nil {
                return bad("모르는 명령: \(rest[0]) · 명령은 \(Verb.allCases.map(\.rawValue).joined(separator: " ")) · 그 말을 맡기려면 ask \"\(rest[0])\"")
            }
            verb = .ask
        }
        var command = Command(verb: verb, socket: socket)
        if verb != .ask, wait || timeout != nil { return bad("--wait와 --timeout은 ask에만 써요") }
        if verb != .tasks, limit != nil { return bad("--limit은 tasks에만 써요") }
        if verb == .ask, timeout != nil, !wait { return bad("--timeout은 --wait와 함께 써요") }
        switch verb {
        case .ask:
            let words = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return bad("맡길 말이 비었어요") }
            guard words.utf8.count <= maxAskBytes else { return bad("말이 너무 길어요 · \(maxAskBytes)바이트까지") }
            command.text = words
            command.wait = wait
            if let timeout { command.timeout = timeout }
        case .task:
            guard rest.count == 1 else { return bad("task 뒤에 작업 id 하나를 써요") }
            guard let id = UUID(uuidString: rest[0]) else { return bad("작업 id 모양이 아니에요: \(rest[0])") }
            command.id = id
        case .status, .tasks, .inbox, .usage:
            guard rest.isEmpty else { return bad("\(verb.rawValue)은 다른 말을 받지 않아요: \(rest.joined(separator: " "))") }
            if verb == .tasks { command.limit = limit ?? defaultTaskLimit }
        }
        return .success(.run(command))
    }

    public struct Output: Sendable, Equatable {
        public var outcome: Outcome
        public var json: String
        public var lines: [String]
    }

    public static func call(_ request: Request, _ transport: Transport) async -> (app: String?, result: Result<Payload, Failure>) {
        let raw: Data
        do {
            raw = try await transport(try wireEncoder.encode(request))
        } catch let error as TransportError {
            switch error {
            case .notRunning: return (nil, .failure(Failure(.darvisNotRunning, "Darvis에 닿지 않아요 · 앱이 꺼졌거나 스크립트 맡기기가 꺼져 있어요")))
            case .busy: return (nil, .failure(Failure(.busy, "Darvis가 바빠요 · 연결 대기열이 찼어요")))
            case .timeout: return (nil, .failure(Failure(.timeout, "Darvis가 제때 답하지 않았어요")))
            case .closed: return (nil, .failure(Failure(.darvisNotRunning, "Darvis가 답하기 전에 연결이 끊겼어요")))
            case .badPath: return (nil, .failure(Failure(.badInput, "--socket 경로가 너무 길어요")))
            }
        } catch {
            return (nil, .failure(Failure(.darvisNotRunning, "Darvis에 닿지 않아요")))
        }
        guard let response = try? wireDecoder.decode(Response.self, from: raw) else {
            return (nil, .failure(Failure(.incompatibleVersion, "Darvis 앱이 이전 버전이라 이 darvis-ask(프로토콜 \(protocolVersion))를 모르는 것 같아요")))
        }
        guard response.v == protocolVersion else {
            return (response.app, .failure(Failure(.incompatibleVersion, "프로토콜이 달라요 · 앱 \(response.v), darvis-ask \(protocolVersion)")))
        }
        if let error = response.error { return (response.app, .failure(error)) }
        guard let payload = response.result else {
            return (response.app, .failure(Failure(.incompatibleVersion, "앱 답에 결과가 없어요")))
        }
        return (response.app, .success(payload))
    }

    public static func execute(_ command: Command, transport: Transport, poll: Duration = .seconds(1)) async -> Output {
        var app: String?
        func stop(_ failure: Failure) -> Output {
            Output(outcome: failure.code.outcome, json: envelope(Optional<Payload>.none, failure, app: app),
                   lines: [failure.message] + failure.nextSteps.map { "→ " + $0 })
        }
        func ask(_ request: Request) async -> Result<Payload, Failure> {
            let reply = await call(request, transport)
            if let replied = reply.app { app = replied }
            return reply.result
        }
        switch await ask(Request(verb: command.verb, text: command.text, id: command.id, limit: command.limit)) {
        case .failure(let failure): return stop(failure)
        case .success(let payload):
            switch command.verb {
            case .ask, .task:
                guard var state = payload.task else { return stop(Failure(.incompatibleVersion, "앱 답에 작업이 없어요")) }
                if command.verb == .ask, !command.wait {
                    return Output(outcome: .done, json: envelope(state, nil, app: app), lines: [state.id.uuidString])
                }
                if command.verb == .task { return taskOutput(state, app: app) }
                let deadline = ContinuousClock.now + .seconds(command.timeout)
                while !isSettled(state) {
                    guard ContinuousClock.now < deadline else {
                        return stop(Failure(.timeout, "기다림 끝 · 작업은 계속돼요", taskId: state.id))
                    }
                    try? await Task.sleep(for: poll)
                    switch await ask(Request(verb: .task, id: state.id)) {
                    case .failure(var failure):
                        if failure.code == .darvisNotRunning || failure.code == .timeout {
                            failure = Failure(failure.code, failure.message + " · 작업은 Mac에서 계속될 수 있어요", taskId: state.id)
                        }
                        return stop(failure)
                    case .success(let next):
                        guard let next = next.task else { return stop(Failure(.incompatibleVersion, "앱 답에 작업이 없어요")) }
                        state = next
                    }
                }
                return taskOutput(state, app: app)
            case .status:
                guard let status = payload.status else { return stop(Failure(.incompatibleVersion, "앱 답에 상태가 없어요")) }
                return Output(outcome: .done, json: envelope(status, nil, app: app),
                              lines: ["Darvis \(status.app) 켜짐 · 프로토콜 \(status.protocolVersion) · inbox \(status.inbox ? "켜짐" : "꺼짐") · usage \(status.usage ? "있음" : "없음")"])
            case .tasks:
                guard let list = payload.tasks else { return stop(Failure(.incompatibleVersion, "앱 답에 작업 목록이 없어요")) }
                let lines = list.tasks.isEmpty ? ["작업 없음"] : list.tasks.map { "\($0.id.uuidString)  \($0.status.rawValue)  \($0.kind.rawValue)  \($0.title)" }
                return Output(outcome: .done, json: envelope(list, nil, app: app), lines: lines)
            case .inbox:
                guard let inbox = payload.inbox else { return stop(Failure(.incompatibleVersion, "앱 답에 inbox가 없어요")) }
                let lines: [String]
                if !inbox.enabled { lines = ["에이전트 받은편지함 꺼짐 · 설정에서 켜요"] }
                else if inbox.waiting.isEmpty { lines = ["세션 \(inbox.total)개 · 기다리는 세션 없음"] }
                else { lines = inbox.waiting.map { "\($0.agent.rawValue)  \($0.state.rawValue)  \($0.cwd)  \($0.message ?? "")" } }
                return Output(outcome: .done, json: envelope(inbox, nil, app: app), lines: lines)
            case .usage:
                guard let usage = payload.usage else { return stop(Failure(.incompatibleVersion, "앱 답에 usage가 없어요")) }
                var lines: [String] = []
                if !usage.available { lines = ["사용량 읽기 꺼짐 · Claude나 Codex CLI가 없어요"] }
                else if usage.readings.isEmpty { lines = ["아직 읽은 사용량 없음"] }
                for reading in usage.readings {
                    let windows = reading.windows.map { "\($0.title) \(UsageGauge.percentText($0.usedPercent))" }.joined(separator: " · ")
                    lines.append("\(reading.agent.title)  \(windows.isEmpty ? "-" : windows)\(reading.stale ? "  (오래됨)" : "")")
                }
                return Output(outcome: .done, json: envelope(usage, nil, app: app), lines: lines)
            }
        }
    }

    static func isSettled(_ state: TaskState) -> Bool {
        switch state.status {
        case .completed, .failed, .cancelled, .unknown, .awaitingInput, .awaitingApproval: true
        case .queued, .running, .cancelling: false
        }
    }

    static func taskOutput(_ state: TaskState, app: String?) -> Output {
        let outcome: Outcome
        let line: String
        switch state.status {
        case .completed: outcome = .done; line = state.result ?? ""
        case .failed, .cancelled, .unknown: outcome = .failed; line = state.error ?? state.status.title
        case .awaitingInput, .awaitingApproval: outcome = .waitingOnPerson; line = "사람 확인 대기 · Darvis 화면에서 답해요 · \(state.id.uuidString)"
        case .queued, .running, .cancelling: outcome = .done; line = "\(state.status.title) · \(state.id.uuidString)"
        }
        return Output(outcome: outcome, json: envelope(state, nil, app: app), lines: [line])
    }

    public static func envelope<T: Encodable>(_ result: T?, _ failure: Failure?, app: String?) -> String {
        let value = LocalAskEnvelope<T>(ok: failure == nil, result: failure == nil ? result : nil, error: failure,
                             _meta: LocalAskEnvelopeMeta(version: protocolVersion, app: app))
        guard let data = try? wireEncoder.encode(value), let text = String(data: data, encoding: .utf8) else {
            return #"{"ok":false,"error":{"code":"refused","message":"encode failed","nextSteps":[]},"_meta":{"version":2}}"#
        }
        return text
    }

    public static func main(_ arguments: [String], socket: String, poll: Duration = .seconds(1),
                            transport: ((String) -> Transport)? = nil) async -> Output {
        switch parse(arguments) {
        case .success(.help):
            struct Help: Encodable { var help: String }
            return Output(outcome: .done, json: envelope(Help(help: help), nil, app: nil), lines: [help])
        case .failure(let failure):
            return Output(outcome: failure.code.outcome, json: envelope(Optional<Payload>.none, failure, app: nil),
                          lines: [failure.message] + failure.nextSteps.map { "→ " + $0 })
        case .success(.run(let command)):
            let path = command.socket ?? socket
            let make = transport ?? { socketTransport(path: $0) }
            return await execute(command, transport: make(path), poll: poll)
        }
    }
}

private struct LocalAskEnvelopeMeta: Encodable {
    var version: Int
    var app: String?
}

private struct LocalAskEnvelope<T: Encodable>: Encodable {
    var ok: Bool
    var result: T?
    var error: LocalAsk.Failure?
    var _meta: LocalAskEnvelopeMeta
}
