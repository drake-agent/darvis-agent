import Foundation
import CryptoKit
import DarvisCore

public struct CompareRequest: Sendable, Equatable {
    public var entries: [CodingDispatch]
    public var question: String
    public var names: [String]
    public var bots: [String?]
    public var access: [BotAccess?] = []
    public let mode: AgentMode
    private let askedFolder: String
    public var folder: String { entries.first?.folder ?? askedFolder }
    public static let questionLimit = 3_800

    public init(agents: [String], mode: AgentMode, folder: String, question: String) {
        names = agents
        self.mode = mode
        askedFolder = folder
        bots = agents.map { _ in nil }
        self.question = question
        entries = agents.map { Self.dispatch($0, mode: mode, folder: folder, brief: CompareRun.brief(question)) }
    }

    static func dispatch(_ engine: String, mode: AgentMode, folder: String, brief: String) -> CodingDispatch {
        if let agent = CodingAgent(rawValue: engine) { return CodingDispatch(agent: agent, mode: mode, folder: folder, brief: brief) }
        return CodingDispatch(worker: engine, mode: mode, folder: folder, brief: brief)
    }

    public func resolved(workers: [ACPWorker], bots catalog: BotCatalog = BotCatalog()) -> CompareRequest {
        var copy = self
        let brief = CompareRun.brief(question)
        copy.bots = []
        copy.access = []
        let folder = askedFolder
        func entry(_ bot: BotProfile) -> CodingDispatch {
            copy.bots.append(bot.name)
            copy.access.append(bot.access)
            return Self.dispatch(bot.compareEngine, mode: mode, folder: folder, brief: bot.compareAssignment.promptContext + "\n\n" + brief)
                .resolved(workers: workers)
        }
        if names.isEmpty {
            let bundle = catalog.profiles.filter { $0.compareDefault == true && !$0.hidden }
            copy.entries = bundle.map(entry)
            return copy
        }
        copy.entries = copy.names.map { raw in
            let mentioned = raw.hasPrefix("@"), name = mentioned ? String(raw.dropFirst()) : raw
            guard mentioned || CodingAgent(rawValue: name) == nil,
                  let bot = catalog.profiles.first(where: { $0.name == name && !$0.hidden }) else {
                copy.bots.append(nil)
                copy.access.append(nil)
                return Self.dispatch(raw, mode: mode, folder: folder, brief: brief).resolved(workers: workers)
            }
            return entry(bot)
        }
        return copy
    }

    public var labels: [String] { zip(entries, bots).map { entry, bot in bot.map { "\($0)(\(entry.title))" } ?? entry.title } }

    public var shown: String {
        let agents = labels.enumerated().map { "\(CompareRun.letter($0.offset)) \($0.element)" }.joined(separator: " · ")
        return "비교 실행 · \(agents) · \(mode.title)\n\n\(question)" // copy:prompt
    }

    static func ids(approval: UUID, count: Int) -> (group: UUID, requests: [UUID]) {
        (derived("compare_agents:\(approval.uuidString)"), (0..<count).map { derived("compare_agents:\(approval.uuidString):\($0)") })
    }

    static func derived(_ text: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // design-ok:
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // design-ok:
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

public protocol CompareHost: Sendable {
    func compareRefusal(_ request: CompareRequest, openCards: Bool) async -> String?
    func submitCompare(_ request: CompareRequest, approval: UUID, turn: UUID) async throws -> (group: UUID, tasks: [TaskRecord])
    func comparePickLine(group: UUID, slot: Int) async -> Result<String, CompareRefusal>
    func pickCompare(group: UUID, slot: Int) async throws -> String
}

public struct CompareRefusal: Error, Sendable, Equatable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
}

extension ConversationTools {
    static let compareName = ConversationToolCatalog.compareAgents
    static let comparePickName = ConversationToolCatalog.comparePick

    var compareHost: (any CompareHost)? { dispatcher?.bound as? any CompareHost }

    static func compareBots(_ dispatcher: CodingDispatcher?) -> [String] {
        (dispatcher?.bots().profiles ?? []).filter { !$0.hidden && $0.id != BotCatalog.darvisID }.map { "@" + $0.name }
    }

    static func compareDefinition(workers: [String], bots: [String] = []) -> [String: Any] {
        ["type": "function", "name": compareName,
         "description": "Alex의 질문 하나를 코딩 에이전트 2~3개에게 똑같이 보내 따로 답하게 하고 비교한다(목업 두세 개 비교, 구조 A/B 중 뭐가 나은지 등). 에이전트끼리는 서로의 답을 보지 못한다. plan/review는 읽기만 하고, build는 에이전트마다 따로 git 작업 공간을 만든다. Mac 화면의 확인 카드 하나로 모두 시작하고 끝까지 기다리지 않는다. 모두 끝나면 Darvis가 비교와 추천을 대화에 남긴다. 결과로 받은 문장을 짧게 전한다.", // copy:prompt
         "inputSchema": ["type": "object", "properties": [
            "agents": ["type": "array", "maxItems": CompareRun.maxAgents,
                       "items": ["type": "string"],
                       "description": "비교할 것 2~3개(Alex가 대상을 말하지 않으면 빈 배열: Darvis의 비교 기본 묶음 봇을 쓴다), 서로 달라야 한다. 순서대로 A, B, C가 된다. Alex가 만든 Darvis 봇 이름(@이름, 각 봇은 자기 엔진과 프로필로 답한다)\(bots.isEmpty ? "" : ": " + bots.joined(separator: ", ")), 또는 엔진(\((CodingAgent.allCases.map(\.rawValue) + workers).joined(separator: ", ")))."], // copy:prompt
            "mode": ["type": "string", "enum": AgentMode.allCases.map(\.rawValue), "description": "plan/review: 읽기만(구조·계획 질문), build: 각자 작업 공간에서 만들기(목업 등)"], // copy:prompt
            "folder": ["type": "string", "description": "허용된 프로젝트 폴더의 절대 경로"], // copy:prompt
            "question": ["type": "string", "description": "모든 에이전트에게 똑같이 줄 질문과 지시, \(CompareRequest.questionLimit)바이트 이하"] // copy:prompt
         ], "required": ["agents", "folder", "mode", "question"], "additionalProperties": false]]
    }

    static var comparePickDefinition: [String: Any] {
        ["type": "function", "name": comparePickName,
         "description": "끝난 비교 실행에서 나머지 에이전트의 작업 공간을 지우는 정리 단계다. 고르기만 할 때는('B로 가') pick_variant를 쓴다. pick_variant로 이미 고른 결과는 그 결과로만 정리하고, 아직 안 골랐으면 고르기와 정리를 한 번에 한다. Mac 화면에서 확인을 받는다. group은 비교 실행 기록의 그룹 id다.", // copy:prompt
         "inputSchema": ["type": "object", "properties": [
            "group": ["type": "string", "description": "비교 실행 그룹 id"], // copy:prompt
            "pick": ["type": "string", "enum": ["A", "B", "C"]]
         ], "required": ["group", "pick"], "additionalProperties": false]]
    }

    static func parseCompare(_ object: [String: Any]) throws -> ConversationToolCall {
        let invalid = DarvisError.unsupported("\(compareName) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") // copy:prompt
        let lineBreaks = CharacterSet(charactersIn: "\n\t")
        guard Set(object.keys) == ["agents", "mode", "folder", "question"],
              let agents = object["agents"] as? [String], agents.isEmpty || (CompareRun.minAgents...CompareRun.maxAgents).contains(agents.count),
              Set(agents).count == agents.count,
              agents.allSatisfy({ CodingAgent(rawValue: $0) != nil || ACPWorker.validName($0) || Self.botMention($0) }),
              let mode = (object["mode"] as? String).flatMap(AgentMode.init(rawValue:)),
              let folder = object["folder"] as? String, folder.hasPrefix("/"), folder.utf8.count <= 4_096,
              folder.rangeOfCharacter(from: .controlCharacters) == nil,
              let question = object["question"] as? String else { throw invalid }
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DarvisError.unsupported(notStarted("질문이 비어 있어요.")) } // copy:prompt
        guard question.utf8.count <= CompareRequest.questionLimit else {
            throw DarvisError.unsupported(notStarted("질문이 \(CompareRequest.questionLimit)바이트를 넘어요. 줄여서 다시 부르세요.")) // copy:prompt
        }
        guard question.rangeOfCharacter(from: CharacterSet.controlCharacters.subtracting(lineBreaks)) == nil else { throw invalid }
        return .compareAgents(CompareRequest(agents: agents, mode: mode, folder: folder, question: question))
    }

    static func botMention(_ text: String) -> Bool {
        guard text.hasPrefix("@") else { return false }
        let name = text.dropFirst()
        return !name.trimmingCharacters(in: .whitespaces).isEmpty && name.count <= 120 && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func parseComparePick(_ object: [String: Any]) throws -> ConversationToolCall {
        guard Set(object.keys) == ["group", "pick"], let group = (object["group"] as? String).flatMap(UUID.init(uuidString:)),
              let slot = (object["pick"] as? String).flatMap(CompareRun.slot) else {
            throw DarvisError.unsupported("\(comparePickName) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") // copy:prompt
        }
        return .comparePick(group: group, slot: slot)
    }

    func prepareCompare(_ request: CompareRequest, now: Date) async -> CodexApprovalRequest? {
        guard ConversationTurn.id != nil, let host = compareHost, await host.compareRefusal(request, openCards: true) == nil else { return nil }
        var card = CodexApprovalRequest(kind: .browser, command: request.shown, cwd: request.folder,
                                        reason: "Darvis 대화에서 요청한 비교 실행이에요.", expiresAt: now.addingTimeInterval(confirmationWindow))
        card.irreversible = Self.irreversibleTool(.compareAgents(request))
        return card
    }

    func performCompare(_ request: CompareRequest, approved: CodexApprovalRequest?) async throws -> String {
        guard let host = compareHost, let turn = ConversationTurn.id else { return Self.notStarted("이 대화에서는 비교 실행을 할 수 없어요.") } // copy:prompt
        guard let approved else { return Self.notStarted(await host.compareRefusal(request, openCards: true) ?? Self.unconfirmed) }
        guard approved.acceptsOnlyWholeDraft, approved.irreversible == Self.compareName, approved.command == request.shown,
              approved.cwd == request.folder, request.entries.allSatisfy({ $0.workerName == nil || $0.worker != nil }) else {
            return Self.notStarted(Self.unconfirmed)
        }
        let made: (group: UUID, tasks: [TaskRecord])
        do { made = try await host.submitCompare(request, approval: approved.id, turn: turn) } catch { return Self.notStarted(error.localizedDescription) }
        let names = made.tasks.compactMap { task in task.compare.map { "\(CompareRun.letter($0.slot)) \($0.bot ?? task.acpWorker?.name ?? task.target)" } }
        return "비교 실행을 시작했어요 (\(request.mode.title)): \(names.joined(separator: ", ")). 그룹 id \(made.group.uuidString). 끝날 때까지 기다리지 않아요. 모두 끝나면 비교와 추천이 대화에 남아요." // copy:prompt
    }

    func prepareComparePick(group: UUID, slot: Int, now: Date) async -> CodexApprovalRequest? {
        guard let host = compareHost, case .success(let line) = await host.comparePickLine(group: group, slot: slot) else { return nil }
        var card = CodexApprovalRequest(kind: .browser, command: line, cwd: "Darvis 비교 실행",
                                        reason: "Darvis 대화에서 고른 비교 결과예요.", expiresAt: now.addingTimeInterval(confirmationWindow))
        card.irreversible = Self.irreversibleTool(.comparePick(group: group, slot: slot))
        return card
    }

    func performComparePick(group: UUID, slot: Int, approved: CodexApprovalRequest?) async throws -> String {
        guard let host = compareHost else { return Self.notStarted("이 대화에서는 비교 결과를 고를 수 없어요.") } // copy:prompt
        let line = await host.comparePickLine(group: group, slot: slot)
        guard case .success(let shown) = line else {
            if case .failure(let refusal) = line { return Self.notStarted(refusal.reason) }
            return Self.notStarted(Self.unconfirmed)
        }
        guard let approved, approved.acceptsOnlyWholeDraft, approved.irreversible == Self.comparePickName, approved.command == shown else {
            return Self.notStarted(Self.unconfirmed)
        }
        do { return try await host.pickCompare(group: group, slot: slot) } catch { return Self.notStarted(error.localizedDescription) }
    }
}
