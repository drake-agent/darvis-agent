import Foundation
import DarvisCore
import DarvisHost

func modelPickCheck() async throws {
    let name = "darvis.selftest.model-pick.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: name) else { throw DarvisError.unsupported("no defaults suite") }
    defer { defaults.removePersistentDomain(forName: name) }

    try require(ConversationModelPick.model(for: .gpt, defaults: defaults) == nil, "no pick: GPT uses Darvis's default model")
    try require(ConversationModelPick.effort(for: .claude, defaults: defaults) == nil, "no pick: depth is automatic")
    try require(ConversationModelPick.chipTitle(.gpt, defaults: defaults) == "GPT · 자동", "chip without picks")
    try require(ConversationModelPick.models(for: .gpt).map(\.id) == ["gpt-6.2-sol", "gpt-6.2-astra"], "GPT offers 6.2 sol and 6.2 astra")
    try require(ConversationModelPick.models(for: .local).isEmpty && !ConversationModelPick.hasPicks(.chatGPTKey), "only GPT and Claude have picks")

    ConversationModelPick.setModel("gpt-6.2-astra", for: .gpt, defaults: defaults)
    ConversationModelPick.setEffort("xhigh", for: .gpt, defaults: defaults)
    try require(ConversationModelPick.model(for: .gpt, defaults: defaults) == "gpt-6.2-astra", "GPT model pick is kept")
    try require(ConversationModelPick.chipTitle(.gpt, defaults: defaults) == "GPT 6.2 astra · 아주 높게", "chip shows model and depth")
    try require(ConversationModelPick.effort(for: .claude, defaults: defaults) == nil, "a GPT depth never moves Claude")

    ConversationModelPick.setModel("claude-opus-5-5", for: .gpt, defaults: defaults)
    try require(ConversationModelPick.model(for: .gpt, defaults: defaults) == nil, "a model of another provider is refused")
    defaults.set("gpt-9-gone", forKey: ConversationModelPick.modelKey(.gpt))
    defaults.set("ultra", forKey: ConversationModelPick.effortKey(.gpt))
    try require(ConversationModelPick.model(for: .gpt, defaults: defaults) == nil, "a model no longer offered reads as the default")
    try require(ConversationModelPick.effort(for: .gpt, defaults: defaults) == nil, "an unknown depth reads as automatic")
    ConversationModelPick.setEffort("max", for: .local, defaults: defaults)
    try require(defaults.string(forKey: ConversationModelPick.effortKey(.local)) == nil, "the local model stores no depth")

    try require(ConversationPrompting.effort(for: "안녕", chosen: nil, deep: false) == "low", "automatic chat stays quick")
    try require(ConversationPrompting.effort(for: "안녕", chosen: nil, deep: true) == "max", "automatic + 깊게 답하기 thinks at max")
    try require(ConversationPrompting.effort(for: "크롬 열어줘", chosen: nil, deep: false) == "high", "automatic screen work thinks harder")
    try require(ConversationPrompting.effort(for: "안녕", chosen: "medium", deep: true) == "medium", "a picked depth wins over 깊게 답하기")
    try require(ConversationPrompting.effort(for: "크롬 열어줘", chosen: "low", deep: false) == "high", "screen work raises a light pick to high")
    try require(ConversationPrompting.effort(for: "크롬 열어줘", chosen: "xhigh", deep: false) == "xhigh", "screen work never lowers a deeper pick")

    let choices = ConversationModelChoice(defaults: defaults)
    let settingsChain = UUID(), pickedChain = UUID(), pendingChain = UUID()
    choices.bind(chain: settingsChain, firstTurn: true, requested: nil, settings: .gpt)
    try require(!choices.picked(settingsChain), "a Settings bind is not a pick")
    choices.choose(.claude, for: pickedChain)
    try require(choices.picked(pickedChain), "a menu pick is marked")
    choices.bind(chain: pendingChain, firstTurn: true, requested: .claude, settings: .gpt)
    try require(choices.picked(pendingChain), "the composer's pick carried by the first request is marked")

    final class Calls: @unchecked Sendable {
        private let lock = NSLock(); private var log: [DarvisSelfPreset] = []
        func add(_ preset: DarvisSelfPreset) { lock.withLock { log.append(preset) } }
        var all: [DarvisSelfPreset] { lock.withLock { log } }
    }
    let calls = Calls()
    let engine: DarvisSelfCore.Engine = { preset, _, _, _, _, _, _ in calls.add(preset); return "ok" }
    let core = DarvisSelfCore(store: DarvisSelfStore(file: nil, defaultPrimary: DarvisSelfPreset(engine: .gpt)),
                              usage: { .empty }, material: { DarvisSelfMaterial() })
    let opus = DarvisSelfPreset(engine: .claude, model: "claude-opus-5-5")
    _ = try await core.turn(prompt: "안녕", turnID: UUID(), preferred: opus, engines: [.gpt: engine, .claude: engine],
                            tokens: { _, _ in nil }, onDelta: { _ in })
    try require(calls.all.first == opus, "본체: the menu-picked Claude Opus answers, not the generation's GPT")
    _ = try await core.turn(prompt: "안녕", turnID: UUID(), engines: [.gpt: engine, .claude: engine],
                            tokens: { _, _ in nil }, onDelta: { _ in })
    try require(calls.all.last?.engine == .gpt, "본체: without a pick the generation's engine answers")

    let phone = ConversationTurnPick(engine: "claude", models: ["claude": "claude-sonnet-5-5"], efforts: ["gpt": "low"])
    try require(phone.isValid && phone.pickedEngine == .claude, "a phone pick of menu values is valid")
    ConversationModelPick.setModel("gpt-6.2-sol", for: .gpt, defaults: defaults)
    try require(ConversationModelPick.model(for: .gpt, turn: phone, defaults: defaults) == nil, "phone: GPT 기본 wins over the Mac's 6.2 sol")
    try require(ConversationModelPick.model(for: .claude, turn: phone, defaults: defaults) == "claude-sonnet-5-5", "phone: Claude Sonnet")
    try require(ConversationModelPick.effort(for: .gpt, turn: phone, defaults: defaults) == "low", "phone: GPT 낮게")
    try require(ConversationModelPick.model(for: .gpt, turn: nil, defaults: defaults) == "gpt-6.2-sol", "a Mac turn keeps the Mac's pick")
    for bad in [ConversationTurnPick(engine: "grok-key"), ConversationTurnPick(engine: "gemini"),
                ConversationTurnPick(models: ["gpt": "claude-opus-5-5"]), ConversationTurnPick(models: ["gpt": "x --y"]),
                ConversationTurnPick(efforts: ["local": "low"]), ConversationTurnPick(efforts: ["claude": "ultra"])] {
        try require(!bad.isValid, "a phone pick outside the menu is refused: \(bad)")
    }
    let sent = ConversationModelPick.turnPick(engine: .gpt, defaults: defaults)
    let decoded = try JSONDecoder().decode(ConversationTurnPick.self, from: JSONEncoder().encode(sent))
    try require(decoded == sent && sent.models["gpt"] == "gpt-6.2-sol" && sent.engine == "gpt" && decoded.isValid, "the phone's picks travel intact")
    var request = TaskRequest(kind: .conversation, prompt: "안녕", target: "Darvis")
    request.conversationPick = sent
    let roundTrip = try JSONDecoder().decode(TaskRequest.self, from: JSONEncoder().encode(request))
    try require(roundTrip.conversationPick == sent, "a request carries the phone's picks")
    let call = try JSONDecoder().decode(HostCall.self, from: JSONEncoder().encode(
        HostCall.followUpPick(taskID: UUID(), text: "안녕", requestID: UUID(), pick: sent)))
    guard case .followUpPick(_, "안녕", _, let carried) = call, carried == sent else { throw DarvisError.unsupported("follow-up pick lost on the wire") }
    try require(HostInfo(name: "Mac", projectPath: nil).supportsConversationPick == nil, "an older Mac's info says nothing, so the phone sends a plain follow-up")

    let phoneChoices = ConversationModelChoice(defaults: defaults)
    let phoneRoot = UUID(), macRoot = UUID()
    phoneChoices.choosePending(.claude)
    phoneChoices.adoptPending(sent: .claude, root: phoneRoot, keepsSent: true)
    try require(phoneChoices.stored(phoneRoot) == .claude && phoneChoices.picked(phoneRoot) && phoneChoices.pending == nil,
                "phone: the sent Claude pick stays on its new conversation")
    phoneChoices.choosePending(.claude)
    phoneChoices.adoptPending(sent: .claude, root: macRoot)
    try require(phoneChoices.stored(macRoot) == nil, "Mac: the host stores it, the composer only clears its pick")
    print("PASS: model pick")
}
