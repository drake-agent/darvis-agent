import Foundation
import CryptoKit
import DarvisCore

public struct CodingDispatch: Sendable, Equatable {
    public var agent: CodingAgent
    public var mode: AgentMode
    public var folder: String
    public var brief: String
    public var workerName: String?
    public var worker: ACPWorkerPin?
    public var variants: Int?
    public var angles: [String]?
    public var version: Int?
    public var group: UUID?
    public var box: CanvasBoxPin?
    public static let briefLimit = 4_000

    public init(agent: CodingAgent, mode: AgentMode, folder: String, brief: String) {
        self.agent = agent; self.mode = mode; self.folder = folder; self.brief = brief
    }

    public init(worker name: String, mode: AgentMode, folder: String, brief: String) {
        self.init(agent: .codex, mode: mode, folder: folder, brief: brief)
        workerName = name
    }

    public var kind: TaskKind { workerName != nil ? .acp : agent == .claude ? .claude : .codex }

    public var title: String { worker?.name ?? workerName ?? agent.title }

    public var resolved: CodingDispatch {
        var copy = self
        copy.folder = URL(fileURLWithPath: folder).resolvingSymlinksInPath().standardizedFileURL.path
        return copy
    }

    public func resolved(workers: [ACPWorker]) -> CodingDispatch {
        var copy = resolved
        if let name = workerName { copy.worker = ACPWorkers.named(name, in: workers)?.pin }
        return copy
    }

    public var shown: String {
        let mark = workerName != nil && mode.isReadOnly ? " · " + ACPWorker.readOnlyMark : ""
        guard let count = variants else { return "\(title) · \(mode.title)\(mark)\n\n\(brief)" }
        let lines = (0..<count).map { index in
            "버전 \(CodingVariant.letters[index])" + (angles.map { ": \($0[index])" } ?? "") // copy:prompt
        }
        return "\(title) · \(mode.title) · 버전 \(count)개\n\n\(brief)\n\n" + lines.joined(separator: "\n") // copy:prompt
    }

    public var places: Int { version != nil ? 1 : (variants ?? 1) }

    public static func placesHeld(byCard shown: String?) -> Int {
        guard let head = shown?.components(separatedBy: "\n").first, let range = head.range(of: " · 버전 ", options: .backwards),
              let count = Int(head[range.upperBound...].replacingOccurrences(of: "개", with: "")),
              CodingVariant.counts.contains(count) else { return 1 }
        return count
    }

    public func version(_ index: Int, group: UUID) -> CodingDispatch {
        var copy = self
        copy.version = index; copy.group = group
        return copy
    }

    func request(id: UUID, turn: UUID) -> TaskRequest {
        var brief = brief
        if let index = version, let count = variants, let group {
            let letter = CodingVariant.letters[index]
            brief += "\n\n" + CodingVariant.briefLine(letter: letter, count: count, angle: angles?[index])
        }
        var request = TaskRequest(requestID: id, kind: kind, prompt: brief, target: title, projectPath: folder)
        if let index = version, let count = variants, let group {
            request.codingVariant = CodingVariant(group: group, letter: CodingVariant.letters[index], count: count)
        }
        request.codexPrompt = CodexPromptDraft(original: brief, text: brief)
        request.agentMode = mode.rawValue
        request.dispatchedBy = turn
        request.acpWorker = worker
        request.canvasBox = box?.id
        return request
    }

    static func requestID(approval: UUID) -> UUID {
        let digest = Array(SHA256.hash(data: Data("dispatch_coding:\(approval.uuidString)".utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // design-ok:
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // design-ok:
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

public protocol CodingDispatchHost: Sendable {
    func dispatchRefusal(_ dispatch: CodingDispatch, openCards: Bool) async -> String?
    func submitDispatch(_ dispatch: CodingDispatch, requestID: UUID, turn: UUID) async throws -> TaskRecord
    func submitVersions(_ dispatch: CodingDispatch, approval: UUID, turn: UUID) async -> CodingVersions
    func pickVariant(_ pick: VariantPick, turn: UUID?) async -> String
}

public struct CodingVersions: Sendable {
    public var started: [(letter: String, task: TaskRecord)]
    public var missing: [String]
    public var reason: String?
    public init(started: [(letter: String, task: TaskRecord)], missing: [String], reason: String?) {
        self.started = started; self.missing = missing; self.reason = reason
    }
}

extension CodingDispatchHost {
    public func submitVersions(_ dispatch: CodingDispatch, approval: UUID, turn: UUID) async -> CodingVersions {
        let group = CodingVariant.group(approval: approval)
        var result = CodingVersions(started: [], missing: [], reason: nil)
        for index in 0..<(dispatch.variants ?? 1) {
            let letter = CodingVariant.letters[index]
            guard result.reason == nil else { result.missing.append(letter); continue }
            do {
                let task = try await submitDispatch(dispatch.version(index, group: group),
                                                    requestID: CodingVariant.requestID(approval: approval, letter: letter), turn: turn)
                result.started.append((letter, task))
            } catch {
                result.reason = error.localizedDescription
                result.missing.append(letter)
            }
        }
        return result
    }

    public func pickVariant(_ pick: VariantPick, turn: UUID?) async -> String { "여러 버전을 고를 수 없어요." } // copy:prompt
}

public final class CodingDispatcher: @unchecked Sendable {
    public static let cap = 4
    public var available: Bool { agentsFound || !workers().isEmpty }
    private let agentsFound: Bool
    public let workers: @Sendable () -> [ACPWorker]
    private let lock = NSLock()
    private var host: (any CodingDispatchHost)?

    public init(available: Bool, workers: @escaping @Sendable () -> [ACPWorker] = { ACPWorkers.all() }) {
        self.agentsFound = available; self.workers = workers
    }

    public func bind(_ host: any CodingDispatchHost) { lock.withLock { self.host = host } }

    private var catalog = BotCatalog()
    public func setBots(_ catalog: BotCatalog) { lock.withLock { self.catalog = catalog } }
    public func bots() -> BotCatalog { lock.withLock { catalog } }

    var bound: (any CodingDispatchHost)? { lock.withLock { host } }
}

extension ConversationTools {
    static let dispatchName = ConversationToolCatalog.dispatchCoding
    public static let notStarted = "시작하지 않았어요" // copy:prompt

    static func notStarted(_ reason: String) -> String { "\(notStarted): \(reason)" }

    static func dispatchDefinition(workers: [String]) -> [String: Any] {
        let workerLine = workers.isEmpty ? "" : " agent에는 Settings의 ACP 일꾼 이름(\(workers.joined(separator: ", ")))도 쓸 수 있고, ACP 일꾼의 plan·review는 폴더 복사본에서 읽기 전용으로 돈다."
        return ["type": "function", "name": dispatchName,
         "description": "Alex의 허용된 프로젝트 폴더에서 Codex나 Claude Code 코딩 작업 하나를 시작한다. 호출마다 Mac 화면에 확인 카드가 뜨고 Alex가 허용해야 시작된다. 시작하면 작업 id를 바로 돌려주고 끝날 때까지 기다리지 않으니, 여러 작업은 한 턴에 차례로 부른다(동시에 최대 \(CodingDispatcher.cap)개). brief에는 작업 지시를 빠짐없이 쓰고 비밀번호나 키는 넣지 않는다. 결과로 받은 문장을 짧게 전한다. Alex가 'N가지로 보여줘'처럼 여러 버전을 원하면 build로 variants(개수를 안 말했으면 2, 최대 3)와 버전마다 방향 한 줄인 angles를 넣는다: 한 카드로 버전마다 따로 작업 공간에서 만든다. 고르는 말('B로', '두 번째 거')에는 pick_variant." + workerLine, // copy:prompt
         "inputSchema": ["type": "object", "properties": [
            "agent": ["type": "string", "enum": CodingAgent.allCases.map(\.rawValue) + workers],
            "mode": ["type": "string", "enum": AgentMode.allCases.map(\.rawValue), "description": "plan: 계획만, review: 읽고 리뷰만, build: 파일을 고침"],
            "folder": ["type": "string", "description": "허용된 프로젝트 폴더의 절대 경로"],
            "brief": ["type": "string", "description": "코딩 에이전트에게 줄 작업 지시, \(CodingDispatch.briefLimit)바이트 이하"],
            "box": ["type": "string", "description": "통화 중 canvas_diagram으로 그린 구조도에서 이 작업이 맡을 상자 id. 구조도가 없거나 상자와 상관없으면 빈 문자열"],
            "variants": ["type": "integer", "enum": Array(CodingVariant.counts), "description": "여러 버전으로 만들 때만: 버전 수"],
            "angles": ["type": "array", "items": ["type": "string"], "description": "variants와 함께만: 버전마다 방향 한 줄, 버전 수만큼"]
         ], "required": ["agent", "box", "brief", "folder", "mode"], "additionalProperties": false]]
    }

    static func parseDispatch(_ object: [String: Any]) throws -> ConversationToolCall {
        let invalid = DarvisError.unsupported("\(dispatchName) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") // copy:prompt
        let lineBreaks = CharacterSet(charactersIn: "\n\t")
        let box = object["box"].map { $0 as? String }
        guard Set(object.keys).subtracting(["box", "variants", "angles"]) == ["agent", "mode", "folder", "brief"], box.map({ $0.map { $0.utf8.count <= 100 && $0.rangeOfCharacter(from: .controlCharacters) == nil } ?? false }) ?? true,
              let agentName = object["agent"] as? String, CodingAgent(rawValue: agentName) != nil || ACPWorker.validName(agentName),
              let mode = (object["mode"] as? String).flatMap(AgentMode.init(rawValue:)),
              let folder = object["folder"] as? String, folder.hasPrefix("/"), folder.utf8.count <= 4_096,
              folder.rangeOfCharacter(from: .controlCharacters) == nil,
              let brief = object["brief"] as? String else { throw invalid }
        guard !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DarvisError.unsupported(notStarted("brief가 비어 있어요.")) // copy:prompt
        }
        guard brief.utf8.count <= CodingDispatch.briefLimit else {
            throw DarvisError.unsupported(notStarted("brief가 \(CodingDispatch.briefLimit)바이트를 넘어요. 줄여서 다시 부르세요.")) // copy:prompt
        }
        guard brief.rangeOfCharacter(from: CharacterSet.controlCharacters.subtracting(lineBreaks)) == nil else { throw invalid }
        var dispatch = CodingAgent(rawValue: agentName).map { CodingDispatch(agent: $0, mode: mode, folder: folder, brief: brief) }
            ?? CodingDispatch(worker: agentName, mode: mode, folder: folder, brief: brief)
        if let id = box ?? nil, !id.trimmingCharacters(in: .whitespaces).isEmpty { dispatch.box = CanvasBoxPin(id: id) }
        (dispatch.variants, dispatch.angles) = try parseVariants(object, mode: mode)
        return .dispatchCoding(dispatch)
    }

    static func parseVariants(_ object: [String: Any], mode: AgentMode) throws -> (Int?, [String]?) {
        guard object["variants"] != nil || object["angles"] != nil else { return (nil, nil) }
        guard let number = object["variants"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == Double(number.intValue), CodingVariant.counts.contains(number.intValue) else {
            throw DarvisError.unsupported(notStarted("variants는 2나 3이어야 해요. angles만 쓸 때도 variants가 필요해요.")) // copy:prompt
        }
        guard mode == .build else { throw DarvisError.unsupported(notStarted("여러 버전은 build 모드에서만 만들어요.")) } // copy:prompt
        guard let raw = object["angles"] else { return (number.intValue, nil) }
        guard let angles = raw as? [String], angles.count == number.intValue,
              angles.allSatisfy({ angle in
                  let text = angle.trimmingCharacters(in: .whitespaces)
                  return !text.isEmpty && text.count <= CodingVariant.angleLimit && text.rangeOfCharacter(from: .controlCharacters) == nil
              }) else {
            throw DarvisError.unsupported(notStarted("angles는 버전 수만큼, 버전마다 \(CodingVariant.angleLimit)자 이하의 한 줄이어야 해요.")) // copy:prompt
        }
        return (number.intValue, angles.map { $0.trimmingCharacters(in: .whitespaces) })
    }

    func prepareDispatch(_ dispatch: CodingDispatch, now: Date) async -> CodexApprovalRequest? {
        guard ConversationTurn.id != nil, let host = dispatcher?.bound, boxRefusal(dispatch) == nil,
              await host.dispatchRefusal(dispatch, openCards: true) == nil else { return nil }
        var request = CodexApprovalRequest(kind: .browser, command: dispatch.shown, cwd: dispatch.folder,
                                           reason: "Darvis 대화에서 요청한 코딩 작업이에요.", expiresAt: now.addingTimeInterval(confirmationWindow))
        request.irreversible = Self.irreversibleTool(.dispatchCoding(dispatch))
        request.canvasBox = dispatch.box
        return request
    }

    func pinBox(_ dispatch: CodingDispatch) -> CodingDispatch {
        guard let box = dispatch.box, let diagrams, let pin = try? diagrams.pin(box.id) else { return dispatch }
        var copy = dispatch
        copy.box = pin
        return copy
    }

    func boxRefusal(_ dispatch: CodingDispatch) -> String? {
        guard let box = dispatch.box else { return nil }
        guard let diagrams else { return "이 대화에서는 구조도 상자를 쓸 수 없어요." } // copy:prompt
        guard box.call != nil else {
            do { _ = try diagrams.pin(box.id); return "상자를 다시 골라 주세요." } catch { return error.localizedDescription } // copy:prompt
        }
        return diagrams.refusal(box)
    }

    func performDispatch(_ dispatch: CodingDispatch, approved: CodexApprovalRequest?) async throws -> String {
        guard let host = dispatcher?.bound, let turn = ConversationTurn.id else { return Self.notStarted("이 대화에서는 코딩 작업을 맡길 수 없어요.") } // copy:prompt
        guard let approved else {
            if let reason = boxRefusal(dispatch) { return Self.notStarted(reason) }
            return Self.notStarted(await host.dispatchRefusal(dispatch, openCards: true) ?? Self.unconfirmed)
        }
        guard approved.acceptsOnlyWholeDraft, approved.irreversible == Self.dispatchName, approved.command == dispatch.shown,
              approved.cwd == dispatch.folder, approved.canvasBox == dispatch.box,
              dispatch.workerName == nil || dispatch.worker != nil else { return Self.notStarted(Self.unconfirmed) }
        if let reason = boxRefusal(dispatch) { return Self.notStarted(reason) }
        if dispatch.variants != nil { return await performVersions(dispatch, approval: approved.id, host: host, turn: turn) }
        let record: TaskRecord
        do {
            record = try await host.submitDispatch(dispatch, requestID: CodingDispatch.requestID(approval: approved.id), turn: turn)
        } catch {
            return Self.notStarted(error.localizedDescription)
        }
        return "\(dispatch.title) 작업을 시작했어요 (\(dispatch.mode.title)). 작업 id \(record.id.uuidString), 제목 \"\(record.title)\". 끝날 때까지 기다리지 않아요." // copy:prompt
    }
}

extension ConversationTools {
    func performVersions(_ dispatch: CodingDispatch, approval: UUID, host: any CodingDispatchHost, turn: UUID) async -> String {
        let done = await host.submitVersions(dispatch, approval: approval, turn: turn)
        guard !done.started.isEmpty else { return Self.notStarted(done.reason ?? Self.unconfirmed) }
        let group = CodingVariant.group(approval: approval)
        let ids = done.started.map { "\($0.letter) 작업 id \($0.task.id.uuidString)" }.joined(separator: ", ")
        var text = "\(dispatch.title) 버전 \(done.started.count)개를 시작했어요 (\(dispatch.mode.title)). 묶음 \(group.uuidString): \(ids). 끝날 때까지 기다리지 않아요." // copy:prompt
        if !done.missing.isEmpty {
            text += " 시작하지 못한 버전: \(done.missing.joined(separator: ", "))" + (done.reason.map { " (\($0))" } ?? "") + "." // copy:prompt
        }
        return text
    }
}

extension HostClient: CodingDispatchHost {
    public func dispatchRefusal(_ dispatch: CodingDispatch, openCards: Bool) async -> String? {
        if let reason = dispatchCheck(dispatch) { return reason }
        let records = await store.all()
        let active = records.filter { $0.dispatchedBy != nil && [.queued, .running, .awaitingInput, .awaitingApproval].contains($0.status) }.count
        let waiting = openCards ? records.filter { $0.pendingApproval?.irreversible == ConversationToolCatalog.dispatchCoding }
            .map { CodingDispatch.placesHeld(byCard: $0.pendingApproval?.command) }.reduce(0, +) : 0
        guard active + waiting + dispatchReserved.count + dispatch.places <= CodingDispatcher.cap else {
            if dispatch.places > 1 { return "버전 \(dispatch.places)개를 시작할 자리가 없어요. 맡긴 코딩 작업은 동시에 \(CodingDispatcher.cap)개까지예요." } // copy:prompt
            return "맡긴 코딩 작업이 이미 \(CodingDispatcher.cap)개 진행 중이에요. 하나가 끝난 뒤 다시 부르세요." // copy:prompt
        }
        return nil
    }

    public func submitDispatch(_ dispatch: CodingDispatch, requestID: UUID, turn: UUID) async throws -> TaskRecord {
        if let existing = await store.all().first(where: { $0.requestID == requestID }) { return existing }
        if let reason = await dispatchRefusal(dispatch, openCards: false) { throw DarvisError.unsupported(reason) }
        if let box = dispatch.box, let reason = CanvasDiagramBoard.shared.refusal(box) { throw DarvisError.unsupported(reason) }
        dispatchReserved.insert(requestID)
        defer { dispatchReserved.remove(requestID) }
        return acknowledged(try await accept(dispatch.request(id: requestID, turn: turn)))
    }

    public func submitVersions(_ dispatch: CodingDispatch, approval: UUID, turn: UUID) async -> CodingVersions {
        let count = dispatch.variants ?? 1, group = CodingVariant.group(approval: approval)
        let ids = (0..<count).map { CodingVariant.requestID(approval: approval, letter: CodingVariant.letters[$0]) }
        let records = await store.all()
        var made = Dictionary(records.map { ($0.requestID, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = (0..<count).filter { made[ids[$0]] == nil }
        var reason: String?
        if !missing.isEmpty {
            let active = records.filter { $0.dispatchedBy != nil && [.queued, .running, .awaitingInput, .awaitingApproval].contains($0.status) }.count
            if let refusal = dispatchCheck(dispatch) { reason = refusal }
            else if active + dispatchReserved.count + missing.count > CodingDispatcher.cap {
                reason = "버전 \(missing.count)개를 시작할 자리가 없어요. 맡긴 코딩 작업은 동시에 \(CodingDispatcher.cap)개까지예요." // copy:prompt
            } else {
                let held = Set(missing.map { ids[$0] })
                dispatchReserved.formUnion(held)
                defer { dispatchReserved.subtract(held) }
                for index in missing {
                    do { made[ids[index]] = acknowledged(try await accept(dispatch.version(index, group: group).request(id: ids[index], turn: turn))) }
                    catch { reason = error.localizedDescription; break }
                    dispatchReserved.remove(ids[index])
                }
            }
        }
        let started = (0..<count).compactMap { index in made[ids[index]].map { (letter: CodingVariant.letters[index], task: $0) } }
        let left = (0..<count).filter { made[ids[$0]] == nil }.map { CodingVariant.letters[$0] }
        return CodingVersions(started: started, missing: left, reason: left.isEmpty ? nil : reason)
    }

    private func dispatchCheck(_ dispatch: CodingDispatch) -> String? {
        guard dispatch.resolved.folder == dispatch.folder else { return "폴더 경로가 바뀌었어요. 폴더를 다시 확인하세요." } // copy:prompt
        do { try validateProject(dispatch.folder, kind: dispatch.kind) } catch { return error.localizedDescription }
        if dispatch.workerName != nil {
            guard let pin = dispatch.worker else { return "\(dispatch.title) 일꾼이 설정에 없어요. 일꾼 이름을 확인하고 다시 부르세요." } // copy:prompt
            if let reason = acpRefusal(pin) { return reason }
        }
        guard !ProtectedPaths.contains(dispatch.folder) else { return "보호된 폴더에서는 코딩 작업을 시작하지 않아요." } // copy:prompt
        guard !SecretText.refusesCodingSend(dispatch.brief) else { return SecretText.codingRefusal }
        return nil
    }
}
