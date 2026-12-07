import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static let irreversibleTools: Set<String> = ["forget", "delete_routine", "delete_trigger", "change_setting", "undo_setting",
                                                 "create_event", "textedit_write", "dasks_create_card", "dasks_steer",
                                                 "dasks_stop_card", "dasks_reprioritize", "dasks_handoff", "dasks_triage_batch", "dispatch_coding",
                                                 "coding_followup", "coding_stop", "coding_handoff", "t3_dispatch", "grokbot_send",
                                                 "compare_agents", "compare_pick"]
    static let irreversibleWhenGated: Set<String> = ["live_page", "instant_run_finish", "click", "press_element", "set_element_value", "press_key", "type_text"]

    static func irreversibleGateCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-irreversible-gate-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try irreversibleCatalogWalk()
        try await irreversibleCards()
        try await irreversibleScreenGate()
        try await irreversibleReviewFixes()
        try await irreversibleHostFlow(root)
        print("DARVIS_IRREVERSIBLE_GATE_OK")
    }

    private static func irreversibleCatalogWalk() throws {
        for spec in ConversationToolCatalog.all {
            let expected: ConversationToolSpec.Undo = irreversibleTools.contains(spec.name) ? .irreversible
                : irreversibleWhenGated.contains(spec.name) ? .whenGated : .reversible
            try require(spec.undo == expected, "catalog: \(spec.name) is \(spec.undo), expected \(expected)")
        }
        let marked = Set(ConversationToolCatalog.all.filter { $0.undo != .reversible }.map(\.name))
        try require(marked == irreversibleTools.union(irreversibleWhenGated), "catalog: exactly the listed tools carry the mark (\(marked.sorted()))")
        print("PASS: the catalog marks exactly the irreversible tools")
    }

    private static func irreversibleCards() async throws {
        let (settings, _) = irreversibleSettings()
        let tools = ConversationTools(settings: settings) { call in "ran \(call)" }
        let cases: [(ConversationToolCall, String)] = [
            (.forget("부산"), "forget"), (.write("안녕"), "textedit_write"),
            (.settings(.change(setting: "agent_work_mode", value: "켜")), "change_setting"),
            (.settings(.change(setting: "conversation_model", value: "claude")), "change_setting"),
            (.livePage(.reopen("live-page-x", replace: true)), "live_page")
        ]
        for (call, tool) in cases {
            let approval = try await gateUnwrap(tools.approval(for: call), "\(tool) asks a card")
            try require(approval.irreversible == tool && approval.standing == nil, "\(tool): the card carries the irreversible mark and no standing option")
        }
        _ = try await tools.performConfirmed(.settings(.change(setting: "agent_work_mode", value: "켜")), confirm: { _ in .accepted })
        let undo = try await gateUnwrap(tools.approval(for: .settings(.undo)), "undo_setting asks a card")
        try require(undo.irreversible == "undo_setting" && undo.command?.contains("에이전트 작업 모드") == true, "undo names the change it reverts (\(undo.command ?? ""))")
        let reversible: [ConversationToolCall] = [.weather(""), .recall("부산"), .openApp(.notes), .startMission("가격 찾아 줘"), .dasksTurns,
                                                  .settings(.options(setting: "")), .routine(.list), .trigger(.list),
                                                  .routine(.pause("아침")), .routine(.resume("아침")), .trigger(.pause("x")), .trigger(.resume("x")),
                                                  .livePage(.reopen("live-page-x", replace: false)), .livePage(.list)]
        for call in reversible { try await require(tools.approval(for: call) == nil, "no new gate on \(call)") }
        for call in [ConversationToolCall.remember("서울로 이사함"), .readChromeTab, .newDocument] {
            try await require(tools.approval(for: call).map { $0.irreversible == nil } == true, "\(call) keeps its old card, unmarked")
        }
        let routines = GateRoutines()
        let triggers = GateTriggers()
        let deleting = ConversationTools(routines: routines, triggers: triggers)
        let asked = ConfirmLog()
        let declined = try await deleting.performConfirmed(.routine(.delete("아침 요약")), confirm: { await asked.add($0); return .declined })
        let triggerID = try gateUnwrap(await triggers.triggers().first?.id.uuidString, "a trigger")
        let declinedTrigger = try await deleting.performConfirmed(.trigger(.delete(triggerID)), confirm: { await asked.add($0); return .declined })
        let cards = await asked.requests
        try require(cards.count == 2 && cards[0].irreversible == "delete_routine" && cards[0].command?.hasPrefix("루틴 지우기: ") == true
                    && cards[0].command?.contains("아침 요약") == true
                    && cards[1].irreversible == "delete_trigger" && cards[1].command?.hasPrefix("트리거 지우기") == true,
                    "delete_routine / delete_trigger ask a marked card naming the target (\(cards.compactMap(\.command)))")
        try require(declined == ConversationTools.declined && declinedTrigger == ConversationTools.declined
                    && routines.deleted.isEmpty && triggers.deleted.isEmpty, "declined deletes change nothing")
        let stopped = try await deleting.performConfirmed(.routine(.delete("아침 요약")), confirm: { _ in .stopped })
        try require(stopped == ConversationTools.stopped && stopped == "멈춰서 실행하지 않았어요." && routines.deleted.isEmpty,
                    "a stopped card returns the stop text and deletes nothing")
        print("PASS: every irreversible conversation tool asks a marked card; reversible tools gained none")
    }

    private static func irreversibleScreenGate() async throws {
        let driver = FakeComputerDriver()
        await driver.set(chain: [ComputerElement(role: "AXButton", texts: ["Merge"])])
        let presence = FakePresence()
        let control = ComputerControl(driver: driver, presence: presence)
        _ = try await control.perform(.look, prompt: "", confirm: nil)
        let asked = ConfirmLog()
        let decline: ComputerControl.Confirm = { await asked.add($0); return .declined }
        _ = try await control.perform(.click(x: 10, y: 10), prompt: "", confirm: decline)
        let returnKey = try await control.perform(.key(.return), prompt: "", confirm: decline)
        try require(!returnKey.success && returnKey.text == ComputerControl.outboundRefused, "a commit key is refused, no card")
        _ = try await control.perform(.pressElement(app: nil, role: nil, title: "Delete conversation"), prompt: "", confirm: decline)
        _ = try await control.perform(.createEvent(title: "회의", start: Date().addingTimeInterval(3600), end: Date().addingTimeInterval(7200), notes: nil),
                                      prompt: "", confirm: decline)
        let cards = await asked.requests
        let tools = cards.map { $0.irreversible ?? "-" }
        try require(Array(tools.prefix(3)) == ["click", "press_element", "create_event"]
                    && cards.prefix(3).allSatisfy { $0.standing == nil && !CallApproval.offersStanding($0) },
                    "merge/delete screen actions and create_event carry the mark and no standing option (\(tools))")
        let events = await driver.events.filter { $0.hasPrefix("click") || $0.hasPrefix("key") }
        let pressed = await presence.events.filter { $0.hasPrefix("press") || $0.hasPrefix("create") }
        try require(events.isEmpty && pressed.isEmpty, "declined screen actions post nothing (\(events) \(pressed))")
        let plain = try await control.perform(.pressElement(app: nil, role: nil, title: "새 채팅 보관함"), prompt: "", confirm: decline)
        let askedNow = await asked.requests.count
        try require(plain.success && askedNow == 3, "a plain press gained no card")
        let stopped = try await control.perform(.click(x: 10, y: 10), prompt: "", confirm: { _ in .stopped })
        try require(!stopped.success && stopped.text == ConversationTools.stopped, "a stopped screen card returns the stop text")
        print("PASS: the screen gate marks merge/delete and calendar cards and drops their standing option")
    }

    private static func irreversibleHostFlow(_ root: URL) async throws {
        let support = root.appendingPathComponent("support")
        let ran = GateLog()
        let memory = ConversationMemory(directory: root.appendingPathComponent("memory"))
        let tools = ConversationTools(confirmationWindow: 60, memory: memory) { call in ran.add("\(call)"); return "실행함" }
        let script = GateScript()
        let conversation = LocalConversation(responder: { prompt, _, _, _ in
            var answers: [String] = []
            for call in script.calls(for: prompt) {
                do { answers.append(try await tools.performConfirmed(call, confirm: ConversationTools.confirmation)) }
                catch { answers.append("error: \(error.localizedDescription)") }
            }
            return answers.joined(separator: " | ")
        }, weather: { _ in throw DarvisError.invalidRequest })
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: support)
        let logURL = support.appendingPathComponent(IrreversibleGate.fileName)
        func waitCard(_ id: UUID) async throws -> CodexApprovalRequest {
            let record = try await waitStore(store, id) { $0.status == .awaitingApproval || $0.status.isTerminal }
            return try gateUnwrap(record.pendingApproval, "a card is pending (\(record.status))")
        }
        func done(_ id: UUID) async throws -> String { try await waitStore(store, id) { $0.status.isTerminal }.result ?? "" }

        let prompt = "메모장에 부산 메모 써 줘"
        script.set(prompt, [.write("부산 메모"), .write("부산 메모")])
        let first = try await host.submit(.init(kind: .conversation, prompt: prompt, target: "Darvis"))
        let card = try await waitCard(first.id)
        try require(card.irreversible == "textedit_write" && card.standing == nil && (card.reason ?? "").contains(IrreversibleGate.cannotUndo)
                    && (card.reason ?? "").contains(prompt), "the card says it cannot be undone and quotes Alex's words (\(card.reason ?? ""))")
        _ = try await host.decideApproval(first.id, submission: .init(approval: card, decision: .decline))
        let answer = try await done(first.id)
        let history = await store.get(first.id)?.approvalHistory ?? []
        try require(answer == ConversationTools.declined + " | " + ConversationTools.declined && history.count == 1 && ran.all.isEmpty,
                    "a declined call is refused again without a card in the same turn (\(answer), \(history.count) cards)")

        script.set("응 다시 써 줘", [.write("부산 메모")])
        let second = try await host.submit(.init(kind: .conversation, prompt: "응 다시 써 줘", target: "Darvis"))
        let again = try await waitCard(second.id)
        try require(again.id != card.id, "a new message gets a fresh card")
        _ = try await host.decideApproval(second.id, submission: .init(approval: again, decision: .accept, spoken: true))
        let secondAnswer = try await done(second.id)
        try require(ran.all == ["\(ConversationToolCall.write("부산 메모"))"], "the accepted call ran exactly once (\(ran.all), \(secondAnswer))")

        script.set("[루틴 · 메모] 텍스트 편집기에 비밀 문장 써 줘", [.write("비밀 문장")])
        let routine = try await host.submit(.init(kind: .conversation, prompt: "[루틴 · 메모] 텍스트 편집기에 비밀 문장 써 줘", target: "Darvis"),
                                            standingRules: false)
        let routineCard = try await waitCard(routine.id)
        try require(!(routineCard.reason ?? "").contains("루틴") && !(routineCard.reason ?? "").contains("“"), "text Alex did not type is never quoted")
        _ = try await host.decideApproval(routine.id, submission: .init(approval: routineCard, decision: .decline))
        _ = try await done(routine.id)

        let quick = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: LocalConversation(responder: { _, _, _, _ in
            return try await ConversationTools(confirmationWindow: 1, memory: memory) { call in ran.add("\(call)"); return "실행함" }
                .performConfirmed(.forget("서울"), confirm: ConversationTools.confirmation)
        }, weather: { _ in throw DarvisError.invalidRequest }), approvalDirectory: support)
        let expiring = try await quick.submit(.init(kind: .conversation, prompt: "페이지 읽고 알아서 해 줘", target: "Darvis"))
        let expired = try await done(expiring.id)
        try require(expired == ConversationTools.expired && ran.all.count == 1, "an unanswered card expires and the call does not run (\(expired))")

        script.set("메모장에 이거 써 줘", [.write("중요한 메모")])
        let stopping = try await host.submit(.init(kind: .conversation, prompt: "메모장에 이거 써 줘", target: "Darvis"))
        _ = try await waitCard(stopping.id)
        _ = try await host.cancel(stopping.id)
        let stoppedRecord = try await waitStore(store, stopping.id) { $0.status.isTerminal }
        try require(stoppedRecord.status == .cancelled && ran.all.count == 1, "Stop leaves the action unrun (\(stoppedRecord.status))")

        do { _ = try await tools.performConfirmed(.forget("부산"), confirm: nil); throw CheckError.failed("no confirmer must refuse") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("화면에서 확인을 받을 수 없어"), "no confirmer refuses") }
        try require(ran.all.count == 1, "no confirmer runs nothing")

        try await waitUntil("log has the stop line") { ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").contains("\"stopped\"") }
        let attributes = try FileManager.default.attributesOfItem(atPath: logURL.path)
        try require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "the decision log is owner-only (0600)")
        let text = try String(contentsOf: logURL, encoding: .utf8)
        let lines = try text.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:] }
        let outcomes = lines.map { "\($0["tool"] ?? "-"):\($0["outcome"] ?? "-"):\($0["answer"] ?? "-")" }
        let expected = ["textedit_write:declined:card", "textedit_write:retry-refused:none", "textedit_write:allowed:voice", "textedit_write:declined:card",
                        "forget:expired:none", "textedit_write:stopped:none", "forget:no-confirmer:none"]
        try require(outcomes == expected, "every decision is logged in order (\(outcomes))")
        try require(lines.allSatisfy { $0["time"] is String && $0["action"] is String && $0.keys.contains("conversation") },
                    "each line has time, conversation, tool, action, outcome and answer")
        try require(!text.contains("비밀 문장") && !text.contains("중요한 메모") && !text.contains("부산 메모"), "the typed text of textedit_write is never logged")

        let blocked = root.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: blocked.appendingPathComponent(IrreversibleGate.fileName), withIntermediateDirectories: true)
        let gate = IrreversibleGate(directory: blocked)
        let prepared = gate.prepare(try await gateUnwrap(tools.approval(for: .forget("부산")), "card"), quote: nil)
        guard case .ask(let blockedCard) = prepared else { throw CheckError.failed("an unwritable log still asks the card") }
        gate.finish(blockedCard, conversation: nil, outcome: .declined, answer: .card)
        guard case .refuse = gate.prepare(blockedCard, quote: nil) else { throw CheckError.failed("the declined list works without the log") }
        print("PASS: decline, retry, fresh card, voice, expiry, Stop and no confirmer are gated and logged")
    }

    private static func irreversibleReviewFixes() async throws {
        for title in ["Empty Trash", "휴지통 비우기"] {
            let driver = FakeComputerDriver()
            await driver.set(chain: [ComputerElement(role: "AXButton", texts: [title])])
            let control = ComputerControl(driver: driver)
            _ = try await control.perform(.look, prompt: "", confirm: nil)
            let asked = ConfirmLog()
            _ = try await control.perform(.click(x: 10, y: 10), prompt: "", confirm: { await asked.add($0); return .declined })
            let cards = await asked.requests
            let clicks = await driver.events.filter { $0.hasPrefix("click") }
            try require(cards.count == 1 && cards[0].irreversible == "click" && clicks.isEmpty, "R1 \(title) asks a marked card and does not click")
        }
        let (settings, suite) = irreversibleSettings()
        suite.set(0.5, forKey: "gate.glass")
        let tools = ConversationTools(settings: settings)
        let shown = try await gateUnwrap(tools.approval(for: .settings(.change(setting: "glass_intensity", value: "진하게"))), "glass card")
        let answer = try await tools.performConfirmed(.settings(.change(setting: "glass_intensity", value: "진하게")), confirm: { _ in
            suite.set(0.8, forKey: "gate.glass"); return .accepted
        })
        try require(answer == ConversationTools.changedMeanwhile && suite.double(forKey: "gate.glass") == 0.8,
                    "R2 a relative change whose base moved after the card (\(shown.command ?? "")) does not run (\(answer), \(suite.double(forKey: "gate.glass")))")
        print("PASS: review R1/R2: Empty Trash asks a card; a settings card whose value moved does not run")
    }

    private static func irreversibleSettings() -> (SettingsRegistry, UserDefaults) {
        let suiteName = "darvis-irreversible-gate-\(UUID().uuidString)"
        let suite = ScratchDefaults.suite(suiteName)!
        let specs: [SettingSpec] = [
            SettingSpec(id: "agent_work_mode", label: "에이전트 작업 모드", risk: .direct, kind: .toggle(defaultValue: false), key: "gate.agent"),
            SettingSpec(id: "glass_intensity", label: "유리 레벨", risk: .direct,
                        kind: .fraction(defaultValue: 0.5, step: 0.05, more: ["투명"], less: ["진하게"]), key: "gate.glass"),
            SettingSpec(id: "conversation_model", label: "대화 모델", risk: .confirm, kind: .choice(defaultValue: "gpt"), key: "gate.model",
                        options: [SettingOption("gpt", "GPT"), SettingOption("claude", "Claude")])
        ]
        return (SettingsRegistry(specs: specs, store: .defaults(suite)), suite)
    }

    static func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CheckError.failed("timed out: \(what)")
    }
}

final class GateScript: @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: [ConversationToolCall]] = [:]
    func set(_ prompt: String, _ calls: [ConversationToolCall]) { lock.withLock { table[prompt] = calls } }
    func calls(for prompt: String) -> [ConversationToolCall] { lock.withLock { table[prompt] ?? [] } }
}

final class GateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

final class GateRoutines: RoutineControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var list = [Routine(title: "아침 요약", schedule: .daily(hour: 8, minute: 0), action: .remind(text: "요약"), createdAt: Date())]
    private(set) var deleted: [UUID] = []
    func create(title: String, schedule: RoutineSchedule, action: RoutineAction, delivery: RoutineDelivery) async throws -> Routine { throw DarvisError.invalidRequest }
    func routines() async -> [Routine] { lock.withLock { list } }
    func currentRoutines() -> [Routine] { lock.withLock { list } }
    func pause(_ id: UUID) async throws -> Routine { throw DarvisError.invalidRequest }
    func resume(_ id: UUID) async throws -> Routine { throw DarvisError.invalidRequest }
    func delete(_ id: UUID) async throws { lock.withLock { deleted.append(id); list.removeAll { $0.id == id } } }
    func test(_ id: UUID) async throws {}
    func allowedProjects() async -> [String] { [] }
}

final class GateTriggers: TriggerControlling, @unchecked Sendable {
    private let lock = NSLock()
    private let list = [MacTrigger(source: .folder(path: "/tmp/x", glob: nil), routineID: UUID(), routineTitle: "x", createdAt: Date())]
    private(set) var deleted: [UUID] = []
    func create(_ source: MacTriggerSource, routine: String) async throws -> MacTrigger { throw DarvisError.invalidRequest }
    func triggers() async -> [MacTrigger] { list }
    func pause(_ id: UUID) async throws -> MacTrigger { throw DarvisError.invalidRequest }
    func resume(_ id: UUID) async throws -> MacTrigger { throw DarvisError.invalidRequest }
    func delete(_ id: UUID) async throws { lock.withLock { deleted.append(id) } }
}

private func gateUnwrap<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    return value
}
