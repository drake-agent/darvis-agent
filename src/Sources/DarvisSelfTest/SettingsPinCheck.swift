import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func settingsPinCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-settings-pin-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = try pinFakeLuna(root: root)
        for path in [PinPath.confirmed, .luna] {
            try await pinRaceRow(path, script: script, root: root)
            try await pinUnmovedRow(path, script: script, root: root)
            try await pinUndoRow(path, script: script, root: root)
            try await pinNoCardRow(path, script: script, root: root)
            try await pinSnapshotRow(path, script: script, root: root)
        }
        print("DARVIS_SETTINGS_PIN_OK")
    }

    enum PinPath: String { case confirmed = "performConfirmed", luna = "ChatGPT" }

    private static func pinRaceRow(_ path: PinPath, script: URL, root: URL) async throws {
        let rig = PinRig()
        _ = try await rig.run(path, .change(setting: "agent_work_mode", value: "켜"), script: script, root: root)
        let undoBefore = await rig.tools.approval(for: .settings(.undo))?.command
        rig.suite.set(0.5, forKey: "pin.glass")
        let answer = try await rig.run(path, .change(setting: "glass_intensity", value: "진하게"), script: script, root: root) {
            rig.suite.set(0.8, forKey: "pin.glass")
        }
        let glass = rig.suite.double(forKey: "pin.glass")
        try require(rig.cards.last == "설정 바꾸기: 유리 레벨 → 35%", "\(path.rawValue) race: the card says 35% (\(rig.cards.last ?? "none"))")
        try require(rig.moved, "\(path.rawValue) race: the slider moved after 허용 and before the write")
        try require(answer == ConversationTools.changedMeanwhile && glass == 0.8,
                    "\(path.rawValue) race: a value moved after 허용 stays at the moved 80% and returns changedMeanwhile (\(answer), \(glass))")
        try await require(rig.tools.approval(for: .settings(.undo))?.command == undoBefore && undoBefore != nil,
                    "\(path.rawValue) race: the undo stack is unchanged (\(rig.tools.approval(for: .settings(.undo))?.command ?? "none"))")
    }

    private static func pinUnmovedRow(_ path: PinPath, script: URL, root: URL) async throws {
        let rig = PinRig()
        rig.suite.set(0.5, forKey: "pin.glass")
        let answer = try await rig.run(path, .change(setting: "glass_intensity", value: "진하게"), script: script, root: root)
        let glass = rig.suite.double(forKey: "pin.glass")
        try require(rig.cards.last == "설정 바꾸기: 유리 레벨 → 35%" && ConversationTools.ran(answer) && glass == 0.35,
                    "\(path.rawValue) unmoved: the stored value is exactly the card's 35% (\(answer), \(glass))")
        try await require(rig.tools.approval(for: .settings(.undo))?.command == "설정 되돌리기: 유리 레벨 35% → 50%",
                    "\(path.rawValue) unmoved: the change is on the undo stack")
    }

    private static func pinUndoRow(_ path: PinPath, script: URL, root: URL) async throws {
        let rig = PinRig()
        rig.suite.set(0.5, forKey: "pin.glass")
        _ = try await rig.run(path, .change(setting: "agent_work_mode", value: "켜"), script: script, root: root)
        try require(rig.suite.bool(forKey: "pin.agent"), "\(path.rawValue) undo: agent mode is on before the undo")
        let answer = try await rig.run(path, .undo, script: script, root: root) {
            _ = rig.registry.performOnMain(.change(setting: "glass_intensity", value: "20"))
        }
        try require(rig.cards.last == "설정 되돌리기: 에이전트 작업 모드 켬 → 끔", "\(path.rawValue) undo: the card names the agent change (\(rig.cards.last ?? "none"))")
        try require(rig.moved, "\(path.rawValue) undo: another change landed after 허용 and before the write")
        try require(answer == ConversationTools.changedMeanwhile && rig.suite.bool(forKey: "pin.agent") && rig.suite.double(forKey: "pin.glass") == 0.2,
                    "\(path.rawValue) undo: an undo whose top entry changed after its card writes nothing (\(answer))")
        try await require(rig.tools.approval(for: .settings(.undo))?.command == "설정 되돌리기: 유리 레벨 20% → 50%",
                    "\(path.rawValue) undo: the stack still has the newer change on top")
        let again = try await rig.run(path, .undo, script: script, root: root)
        try require(rig.cards.last == "설정 되돌리기: 유리 레벨 20% → 50%" && ConversationTools.ran(again) && rig.suite.double(forKey: "pin.glass") == 0.5,
                    "\(path.rawValue) undo: an unmoved undo reverts the entry its card names (\(again))")
    }

    private static func pinNoCardRow(_ path: PinPath, script: URL, root: URL) async throws {
        let rig = PinRig()
        rig.suite.set(true, forKey: "pin.agent")
        rig.arm(afterReads: 1) { rig.suite.set(false, forKey: "pin.agent") }
        let answer = try await rig.run(path, .change(setting: "agent_work_mode", value: "켜"), script: script, root: root)
        try require(rig.cards.isEmpty && rig.moved, "\(path.rawValue) no card: a no-op change asks nothing and the value moved before the write")
        try require(answer == ConversationTools.changedMeanwhile && !rig.suite.bool(forKey: "pin.agent"),
                    "\(path.rawValue) no card: a value moved before an unasked write stays moved (\(answer), \(rig.suite.bool(forKey: "pin.agent")))")
        let early = PinRig()
        early.suite.set(true, forKey: "pin.agent")
        let pin = try await MainActor.run { () throws -> SettingsPin in
            early.arm(afterReads: 1) { early.suite.set(false, forKey: "pin.agent") }
            guard let pin = early.registry.pin(.change(setting: "agent_work_mode", value: "켜")) else { throw CheckError.failed("agent pin") }
            return pin
        }
        let late = await early.registry.perform(pin)
        try require(!pin.asks && early.moved && late == ConversationTools.changedMeanwhile && !early.suite.bool(forKey: "pin.agent"),
                    "\(path.rawValue) no card: a value moved while the pin was made is never written unasked (\(late))")
    }

    private static func pinSnapshotRow(_ path: PinPath, script: URL, root: URL) async throws {
        let cardBuild = path == .luna ? 2 : 1
        let glass = PinRig()
        glass.suite.set(0.5, forKey: "pin.glass")
        glass.moveWhileBuilt("pin.glass", to: 0.8, build: cardBuild)
        let glassAnswer = try await glass.run(path, .change(setting: "glass_intensity", value: "진하게"), script: script, root: root)
        try require(glass.cards.last == "설정 바꾸기: 유리 레벨 → 35%" && glass.builtMoved && glass.mostReadsInBuild <= 1,
                    "\(path.rawValue) snapshot: the glass card says 35%, the slider moved while the pin was built, one read per key (\(glass.cards.last ?? "none"), reads \(glass.mostReadsInBuild))")
        try require(glassAnswer == ConversationTools.changedMeanwhile && glass.suite.double(forKey: "pin.glass") == 0.8 && glass.writes == 0,
                    "\(path.rawValue) snapshot: a card value moved while its pin was built writes nothing (\(glassAnswer), \(glass.suite.double(forKey: "pin.glass")), writes \(glass.writes))")
        try require(await glass.tools.approval(for: .settings(.undo)) == nil, "\(path.rawValue) snapshot: the undo stack is still empty")
        let listen = PinRig()
        listen.suite.set("cloud", forKey: "pin.listen")
        listen.suite.set("ko,en", forKey: "pin.langs")
        listen.moveWhileBuilt("pin.langs", to: "ja,en", build: cardBuild)
        let listenAnswer = try await listen.run(path, .change(setting: "listen_mode", value: "이 Mac"), script: script, root: root)
        try require(listen.cards.last == "설정 바꾸기: 듣기 방식 → 이 Mac" && listen.builtMoved && listen.mostReadsInBuild <= 1,
                    "\(path.rawValue) snapshot: the listen card is shown and its follow-up key moved while the pin was built (\(listen.cards.last ?? "none"), reads \(listen.mostReadsInBuild))")
        try require(listenAnswer == ConversationTools.changedMeanwhile && listen.suite.string(forKey: "pin.langs") == "ja,en"
                    && listen.suite.string(forKey: "pin.listen") == "cloud" && listen.writes == 0,
                    "\(path.rawValue) snapshot: a follow-up key moved while the pin was built writes nothing (\(listenAnswer), \(listen.suite.string(forKey: "pin.langs") ?? "nil"), writes \(listen.writes))")
        let agent = PinRig()
        agent.suite.set(true, forKey: "pin.agent")
        agent.moveWhileBuilt("pin.agent", to: false, build: 1)
        let agentAnswer = try await agent.run(path, .change(setting: "agent_work_mode", value: "켜"), script: script, root: root)
        try require(agent.cards.isEmpty && agent.builtMoved && agent.mostReadsInBuild <= 1,
                    "\(path.rawValue) snapshot: no card, the value moved while the pin was built (reads \(agent.mostReadsInBuild))")
        try require((agentAnswer == ConversationTools.changedMeanwhile || agentAnswer.contains("이미")) && !agent.suite.bool(forKey: "pin.agent") && agent.writes == 0,
                    "\(path.rawValue) snapshot: a no-card value moved while the pin was built is never written unasked (\(agentAnswer), writes \(agent.writes))")
        let undo = PinRig()
        _ = try await undo.run(path, .change(setting: "agent_work_mode", value: "켜"), script: script, root: root)
        undo.moveWhileBuilt("pin.agent", to: false, build: cardBuild)
        let undoAnswer = try await undo.run(path, .undo, script: script, root: root)
        try require(undo.cards.last == "설정 되돌리기: 에이전트 작업 모드 켬 → 끔" && undo.builtMoved && undo.mostReadsInBuild <= 1,
                    "\(path.rawValue) snapshot: the undo card is shown and the value moved while its pin was built (\(undo.cards.last ?? "none"))")
        try require(undoAnswer == ConversationTools.changedMeanwhile && !undo.suite.bool(forKey: "pin.agent") && undo.writes == 0,
                    "\(path.rawValue) snapshot: an undo whose key moved while its pin was built writes nothing (\(undoAnswer), writes \(undo.writes))")
    }

    private static func pinFakeLuna(root: URL) throws -> URL {
        let script = root.appendingPathComponent("fake-luna-settings-pin")
        try Data(#"""
        #!/usr/bin/python3
        import json, sys
        def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
        def read():
            line = sys.stdin.readline()
            if not line: sys.exit(0)
            return json.loads(line)
        thread = "pin-thread"
        turns = 0
        while True:
            value = read()
            method = value.get("method")
            if method == "initialized": continue
            if "id" in value and "method" not in value: continue
            if method == "initialize": result = {}
            elif method == "config/read": result = {"config": {"mcp_servers": {}}}
            elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}]}]}
            elif method == "thread/start": result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": thread}}
            elif method == "mcpServerStatus/list": result = {"data": []}
            elif method == "turn/start":
                turns += 1
                payload = json.loads(value["params"]["input"][0]["text"])
                result = {"turn": {"id": "pin-turn"}}
            else: result = {}
            out({"id": value["id"], "result": result})
            if method == "turn/start":
                call = json.loads(payload["prompt"])
                out({"id": 700 + turns, "method": "item/tool/call", "params": {"threadId": thread, "turnId": "pin-turn", "callId": "c%d" % turns,
                     "namespace": None, "tool": call["tool"], "arguments": call["arguments"]}})
                while True:
                    reply = read()
                    if reply.get("id") == 700 + turns and "method" not in reply: break
                text = reply.get("result", {}).get("contentItems", [{}])[0].get("text", "실패")
                out({"method": "item/completed", "params": {"threadId": thread, "turnId": "pin-turn", "item": {"type": "agentMessage", "id": "m%d" % turns, "text": text}}})
                out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": "pin-turn", "status": "completed"}}})
        """#.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }
}

private final class PinRig: @unchecked Sendable {
    let suite: UserDefaults
    let registry: SettingsRegistry
    let tools: ConversationTools
    private let lock = NSLock()
    private var armed: (@MainActor () -> Void)?
    private var didMove = false
    private var shown: [String] = []

    var moved: Bool { lock.withLock { didMove } }
    var cards: [String] { lock.withLock { shown } }

    init() {
        let suite = UserDefaults(suiteName: "darvis-settings-pin-\(UUID().uuidString)")!
        self.suite = suite
        let specs: [SettingSpec] = [
            SettingSpec(id: "agent_work_mode", label: "에이전트 작업 모드", risk: .direct, kind: .toggle(defaultValue: false), key: "pin.agent"),
            SettingSpec(id: "glass_intensity", label: "유리 레벨", risk: .direct,
                        kind: .fraction(defaultValue: 0.5, step: 0.05, more: ["투명"], less: ["진하게"]), key: "pin.glass"),
            SettingSpec(id: "listen_mode", label: "듣기 방식", risk: .direct, kind: .choice(defaultValue: "cloud"), key: "pin.listen",
                        options: [SettingOption("mac", "이 Mac"), SettingOption("cloud", "클라우드")],
                        followUp: { value, store in
                            value == "mac" ? [(key: "pin.langs", value: (store.read("pin.langs") as? String).map { String($0.split(separator: ",").first ?? "") })] : []
                        })
        ]
        nonisolated(unsafe) let defaults = suite
        weak var weakSelf: PinRig?
        let store = SettingsStore(read: { key in
            weakSelf?.fireIfArmed()
            weakSelf?.readWhileBuilt(key)
            return defaults.object(forKey: key)
        }, write: { key, value in
            weakSelf?.counted()
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        })
        registry = SettingsRegistry(specs: specs, store: store)
        tools = ConversationTools(settings: PinBuildWatch(registry: registry, rig: { weakSelf }))
        weakSelf = self
    }

    private var buildMove: (key: String, value: Any, build: Int)?
    private var builds = 0
    private var building = false
    private var buildReads: [String: Int] = [:]
    private var mostReads = 0
    private var didBuildMove = false
    private var registryWrites = 0

    var builtMoved: Bool { lock.withLock { didBuildMove } }
    var mostReadsInBuild: Int { lock.withLock { mostReads } }
    var writes: Int { lock.withLock { registryWrites } }

    func moveWhileBuilt(_ key: String, to value: Any, build: Int) {
        lock.withLock { buildMove = (key, value, build); builds = 0; mostReads = 0; didBuildMove = false; registryWrites = 0 }
    }

    fileprivate func beginBuild() { lock.withLock { builds += 1; building = true; buildReads = [:] } }

    fileprivate func endBuild() {
        lock.withLock {
            building = false
            moveNow()
        }
    }

    private func readWhileBuilt(_ key: String) {
        lock.withLock {
            guard building else { return }
            buildReads[key, default: 0] += 1
            mostReads = max(mostReads, buildReads[key] ?? 0)
            if buildReads[key] ?? 0 >= 2, buildMove?.key == key { moveNow() }
        }
    }

    private func moveNow() {
        guard let move = buildMove, builds == move.build, !didBuildMove else { return }
        didBuildMove = true
        suite.set(move.value, forKey: move.key)
    }

    private func counted() { lock.withLock { registryWrites += 1 } }

    func arm(afterReads: Int = 0, _ move: @escaping @MainActor () -> Void) {
        lock.withLock { armed = move; didMove = false; skip = afterReads }
    }
    private var skip = 0

    private func fireIfArmed() {
        guard Thread.isMainThread else { return }
        let action: (@MainActor () -> Void)? = lock.withLock {
            if armed != nil, skip > 0 { skip -= 1; return nil }
            defer { armed = nil }
            if armed != nil { didMove = true }
            return armed
        }
        guard let action else { return }
        MainActor.assumeIsolated { action() }
    }

    func run(_ path: SelfTest.PinPath, _ call: SettingsCall, script: URL, root: URL,
             move: (@MainActor () -> Void)? = nil) async throws -> String {
        let confirm: ConversationTools.Confirm = { [self] approval in
            lock.withLock { shown.append(approval.command ?? ""); armed = move; didMove = false }
            return .accepted
        }
        switch path {
        case .confirmed:
            return try await tools.performConfirmed(.settings(call), confirm: confirm)
        case .luna:
            let tool: [String: Any]
            switch call {
            case .change(let setting, let value): tool = ["tool": "change_setting", "arguments": ["setting": setting, "value": value]]
            case .undo: tool = ["tool": "undo_setting", "arguments": [String: String]()]
            case .options(let setting): tool = ["tool": "setting_options", "arguments": ["setting": setting]]
            }
            let prompt = String(decoding: try JSONSerialization.data(withJSONObject: tool), as: UTF8.self)
            let server = CodexConversationServer(executable: script, tools: tools, logDirectory: root)
            do {
                let answer = try await ConversationTools.$confirmation.withValue(confirm) {
                    try await server.turn(chain: UUID(), prompt: prompt, history: [], effort: "low", onDelta: { _ in })
                }
                await server.stop()
                return answer
            } catch { await server.stop(); throw error }
        }
    }
}

private final class PinBuildWatch: SettingsChanging, @unchecked Sendable {
    let registry: SettingsRegistry
    let rig: @Sendable () -> PinRig?
    init(registry: SettingsRegistry, rig: @escaping @Sendable () -> PinRig?) { self.registry = registry; self.rig = rig }

    @MainActor func pin(_ call: SettingsCall) -> SettingsPin? {
        rig()?.beginBuild()
        defer { rig()?.endBuild() }
        return registry.pin(call)
    }
    func perform(_ call: SettingsCall) async -> String { await registry.perform(call) }
    func perform(_ pin: SettingsPin) async -> String { await registry.perform(pin) }
}
