import Foundation
import Network
import Security
import DarvisCore

public actor ConversationMCPServer {
    public struct Grant: Sendable {
        public let url: URL
        public let token: String
    }

    public struct ExtraTool: Sendable {
        public let name: String
        public let definitionBuilder: @Sendable () -> [String: Any]
        public let handler: @Sendable (Data?) async -> (text: String, success: Bool)

        public init(name: String, definitionBuilder: @escaping @Sendable () -> [String: Any],
                    handler: @escaping @Sendable (Data?) async -> (text: String, success: Bool)) {
            self.name = name
            self.definitionBuilder = definitionBuilder
            self.handler = handler
        }
    }

    public static let readOnlyRefusal = "이 모드에서는 읽기 전용 도구만 사용할 수 있어요." // copy:prompt
    public static let maximumBodyBytes = 256 * 1024
    static let maximumHeaderBytes = 16 * 1024

    private let tools: ConversationTools
    private let allowedToolNames: Set<String>?
    private let extraTools: [String: ExtraTool]
    private let queue = DispatchQueue(label: "app.darvis.mcp")
    private var listener: NWListener?
    private var port: UInt16?
    private var waitingForPort: [CheckedContinuation<UInt16, Error>] = []
    private var turns: [String: MCPTurn] = [:]
    private var closingTurns: [String: MCPTurn] = [:]

    public init(tools: ConversationTools, allowedToolNames: Set<String>? = nil, extraTools: [ExtraTool] = []) {
        self.tools = tools
        self.allowedToolNames = allowedToolNames
        self.extraTools = Dictionary(uniqueKeysWithValues: extraTools.map { ($0.name, $0) })
    }

    public func open(prompt: String, confirm: ConversationTools.Confirm?, turn: UUID? = nil, chain: UUID? = nil) async throws -> Grant {
        let port = try await ensureListening()
        let token = try Self.randomToken()
        turns[token] = MCPTurn(prompt: prompt, confirm: confirm, tools: tools, allowedToolNames: allowedToolNames,
                               extraTools: extraTools, turn: turn, chain: chain, work: ConversationTools.work)
        return Grant(url: URL(string: "http://127.0.0.1:\(port)/mcp")!, token: token)
    }

    @discardableResult
    public func close(_ grant: Grant) async -> [String] {
        guard let turn = turns.removeValue(forKey: grant.token) ?? closingTurns[grant.token] else { return [] }
        closingTurns[grant.token] = turn
        let names = await turn.close()
        closingTurns.removeValue(forKey: grant.token)
        return names
    }

    public func stop() async {
        listener?.cancel()
        listener = nil
        port = nil
        let closing = turns.merging(closingTurns) { first, _ in first }
        turns.removeAll()
        closingTurns = closing
        await withTaskGroup(of: Void.self) { group in
            for turn in closing.values { group.addTask { _ = await turn.close() } }
        }
        for token in closing.keys { closingTurns.removeValue(forKey: token) }
    }

    private func ensureListening() async throws -> UInt16 {
        if let port { return port }
        if listener == nil {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            parameters.acceptLocalOnly = true
            let listener = try NWListener(using: parameters)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in Task { await self?.listenerChanged(state) } }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
        return try await withCheckedThrowingContinuation { waitingForPort.append($0) }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let value = listener?.port?.rawValue, value != 0 else { return }
            port = value
            let waiting = waitingForPort; waitingForPort.removeAll()
            for continuation in waiting { continuation.resume(returning: value) }
        case .failed, .cancelled:
            listener?.cancel(); listener = nil; port = nil
            let waiting = waitingForPort; waitingForPort.removeAll()
            for continuation in waiting { continuation.resume(throwing: DarvisError.unsupported("Claude에 Darvis 도구 연결 실패")) }
        default: break
        }
    }

    private static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw DarvisError.invalidRequest }
        return Data(bytes).hex
    }

    private nonisolated func serve(_ connection: NWConnection) {
        guard case .hostPort(let host, _) = connection.endpoint, Self.isLoopback(host) else { connection.cancel(); return }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    nonisolated static func isLoopback(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let address): return address == .loopback
        case .ipv6(let address):
            if address == .loopback { return true }
            let raw = [UInt8](address.rawValue)
            return raw.count == 16 && raw[0..<10].allSatisfy { $0 == 0 } && raw[10] == 0xff && raw[11] == 0xff && raw[12] == 127
        default: return false
        }
    }

    private nonisolated func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch MCPHTTPRequest.parse(buffer, maximumBody: Self.maximumBodyBytes, maximumHeader: Self.maximumHeaderBytes) {
            case .incomplete:
                if isComplete || error != nil { connection.cancel() } else { self.receive(connection, buffer: buffer) }
            case .rejected(let status):
                Self.respond(connection, status: status, body: nil)
            case .complete(let request):
                Task {
                    let (status, body) = await self.handle(request)
                    Self.respond(connection, status: status, body: body)
                }
            }
        }
    }

    private nonisolated static func respond(_ connection: NWConnection, status: Int, body: Data?) {
        let reasons = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                       405: "Method Not Allowed", 411: "Length Required", 413: "Payload Too Large", 415: "Unsupported Media Type",
                       431: "Request Header Fields Too Large", 500: "Internal Server Error"]
        var head = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n"
        if status == 405 { head += "Allow: POST\r\n" }
        if status == 401 { head += "WWW-Authenticate: Bearer\r\n" }
        if body != nil { head += "Content-Type: application/json\r\n" }
        var data = Data((head + "\r\n").utf8)
        if let body { data.append(body) }
        connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func handle(_ request: MCPHTTPRequest) async -> (Int, Data?) {
        guard request.path == "/mcp" else { return (404, nil) }
        if let origin = request.headers["origin"], !Self.isLoopbackOrigin(origin) { return (403, nil) }
        guard let authorization = request.headers["authorization"], authorization.hasPrefix("Bearer "),
              let turn = turns[String(authorization.dropFirst(7))] else { return (401, nil) }
        guard request.method == "POST" else { return (405, nil) }
        guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              object["jsonrpc"] as? String == "2.0", let method = object["method"] as? String else {
            return (400, Self.json(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid Request"]]))
        }
        guard let id = object["id"], !(id is NSNull) else { return (202, nil) }
        let params = object["params"] as? [String: Any] ?? [:]
        func reply(_ result: [String: Any]) -> (Int, Data?) { (200, Self.json(["jsonrpc": "2.0", "id": id, "result": result])) }
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            return reply(["protocolVersion": version, "capabilities": ["tools": ["listChanged": false]],
                          "serverInfo": ["name": "darvis", "version": "1"]])
        case "ping":
            return reply([:])
        case "tools/list":
            let base = tools.mcpDefinitions.filter { def in
                guard let allowedToolNames else { return true }
                guard let name = def["name"] as? String else { return false }
                return allowedToolNames.contains(name)
            }
            let extras = extraTools.values.sorted { $0.name < $1.name }.map { $0.definitionBuilder() }
            return reply(["tools": base + extras])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return (200, Self.json(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Invalid params"]]))
            }
            let arguments: Any? = params["arguments"]
            let encoded = arguments.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            let outcome = await turn.call(name, arguments: encoded)
            var content: [[String: Any]] = [["type": "text", "text": ConversationTools.limited(outcome.text)]]
            if let image = outcome.image { content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": "image/jpeg"]) }
            return reply(["content": content, "isError": !outcome.success])
        default:
            return (200, Self.json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]))
        }
    }

    private static func isLoopbackOrigin(_ origin: String) -> Bool {
        guard let url = URL(string: origin), let host = url.host else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#.utf8)
    }
}

actor MCPTurn {
    struct Outcome: Sendable {
        let text: String
        let image: Data?
        let success: Bool
    }

    private let prompt: String
    private let confirm: ConversationTools.Confirm?
    private let tools: ConversationTools
    private let allowedToolNames: Set<String>?
    private let extraTools: [String: ConversationMCPServer.ExtraTool]
    private let turn: UUID?
    private let chain: UUID?
    private let work: ConversationWorkReporter?
    private var count = 0
    private var usedComputer = false
    private var busy = false
    private var closed = false
    private var active: Task<Outcome, Never>?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var calledNames: [String] = []
    private let ownerID = "mcp-turn:\(UUID().uuidString)"

    init(prompt: String, confirm: ConversationTools.Confirm?, tools: ConversationTools,
         allowedToolNames: Set<String>? = nil, extraTools: [String: ConversationMCPServer.ExtraTool] = [:],
         turn: UUID? = nil, chain: UUID? = nil, work: ConversationWorkReporter? = nil) {
        self.prompt = prompt; self.confirm = confirm; self.tools = tools
        self.allowedToolNames = allowedToolNames; self.extraTools = extraTools
        self.turn = turn; self.chain = chain; self.work = work
    }

    func call(_ name: String, arguments: Data?) async -> Outcome {
        if let delay = TimingFaults.shared.delay("mcp.call") { try? await Task.sleep(for: delay) }
        guard !closed else { return Self.cancelled }
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
        guard !closed else { return Self.cancelled }
        defer { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
        if let turn {
            TraceRecorder.shared.record(.init(trace: turn, kind: .toolCall, source: "mcp", name: name,
                                              text: arguments.map { String(decoding: $0, as: UTF8.self) }))
        }
        let task = Task { await execute(name, arguments: arguments) }
        active = task
        let outcome = await task.value
        active = nil
        if let turn {
            TraceRecorder.shared.record(.init(trace: turn, kind: .toolResult, source: "mcp", name: name, text: outcome.text,
                                              ok: outcome.success))
        }
        return outcome
    }

    func close() async -> [String] {
        closed = true
        tools.computer?.endWork(ownerID)
        let queued = waiting
        waiting.removeAll()
        queued.forEach { $0.resume() }
        let task = active
        task?.cancel()
        _ = await task?.value
        return calledNames
    }

    private static let cancelled = Outcome(text: "도구 실행이 중단됐어요.", image: nil, success: false)

    private func execute(_ name: String, arguments: Data?) async -> Outcome {
        count += 1
        calledNames.append(name)
        let budget = usedComputer ? ConversationTools.computerMaximumCalls : ConversationTools.maximumCalls
        guard count <= budget else {
            return Outcome(text: "tool budget exceeded: 이번 답변에서는 도구를 \(budget)번까지만 쓸 수 있어요. 지금까지 찾은 내용으로 답하세요.",
                           image: nil, success: false)
        }
        if let extra = extraTools[name] {
            let result = await extra.handler(arguments)
            return Outcome(text: result.text, image: nil, success: result.success)
        }
        if let allowedToolNames, !allowedToolNames.contains(name) {
            return Outcome(text: ConversationMCPServer.readOnlyRefusal, image: nil, success: false)
        }
        do {
            try Task.checkCancellation()
            let object: Any? = try arguments.map { try JSONSerialization.jsonObject(with: $0) }
            let call = try ConversationTools.parse(name, arguments: object, allowComputer: tools.computer != nil)
            if case .setPlan(let title, let steps) = call {
                usedComputer = true
                await work?.plan(title, steps)
                return Outcome(text: ConversationTools.planReply, image: nil, success: true)
            }
            let step = ConversationWork.step(for: call, tool: name)
            await work?.started(step)
            let outcome = await run(call)
            await work?.finished(step.id, ConversationWork.resultLine(for: call, text: outcome.text, success: outcome.success), outcome.success, outcome.image)
            return outcome
        } catch {
            return Outcome(text: error is CancellationError ? "도구 실행이 중단됐어요." : error.localizedDescription, image: nil, success: false)
        }
    }

    private func run(_ call: ConversationToolCall) async -> Outcome {
        do {
            if case .computer(let action) = call, let computer = tools.computer {
                usedComputer = true
                let done = try await computer.perform(action, prompt: prompt, confirm: confirm, approvalWindow: tools.confirmationWindow,
                                                      owner: ScreenWorkOwner(id: ownerID, parentID: nil, label: "대화"))
                try Task.checkCancellation()
                return Outcome(text: done.text, image: done.image, success: done.success)
            }
            let text = try await ConversationTurn.$id.withValue(turn) {
                try await ConversationTurn.$chain.withValue(chain) { try await tools.performConfirmed(call, confirm: confirm) }
            }
            try Task.checkCancellation()
            return Outcome(text: text, image: nil, success: ConversationTools.ran(text))
        } catch {
            return Outcome(text: error is CancellationError ? "도구 실행이 중단됐어요." : error.localizedDescription, image: nil, success: false)
        }
    }
}

struct MCPHTTPRequest: Sendable {
    enum Parse { case incomplete, rejected(Int), complete(MCPHTTPRequest) }

    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    static func parse(_ data: Data, maximumBody: Int, maximumHeader: Int) -> Parse {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maximumHeader ? .rejected(431) : .incomplete
        }
        guard end.lowerBound <= maximumHeader else { return .rejected(431) }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .rejected(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .rejected(400) }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let method = String(requestLine[0])
        let target = String(requestLine[1])
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        if headers["transfer-encoding"] != nil { return .rejected(411) }
        let length: Int
        if let value = headers["content-length"] {
            guard let parsed = Int(value), parsed >= 0 else { return .rejected(400) }
            length = parsed
        } else {
            guard method != "POST" else { return .rejected(411) }
            length = 0
        }
        guard length <= maximumBody else { return .rejected(413) }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = Data(data[bodyStart..<(bodyStart + length)])
        return .complete(MCPHTTPRequest(method: method, path: path, headers: headers, body: body))
    }
}
