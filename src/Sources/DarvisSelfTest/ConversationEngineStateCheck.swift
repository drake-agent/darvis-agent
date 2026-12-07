import Foundation
import DarvisCore
import DarvisHost

func conversationEngineStateCheck() async throws {
    try engineChoiceTransitions()
    try engineTurnPickRows()
    try await conversationResponderRows()
    print("PASS: conversation-engine-state")
}

private func engineChoiceTransitions() throws {
    let suite = "app.darvis.selftest.engine-state.\(UUID().uuidString)"
    guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
    defer { ScratchDefaults.discard(suite) }
    let choices = ConversationModelChoice(defaults: defaults)
    let first = UUID(), older = UUID(), picked = UUID()

    var resolved = choices.resolution(chain: older, firstTurn: false, settings: .claude, requested: nil)
    try require(resolved.engine == .claude && !resolved.perConversation && choices.stored(older) == nil,
                "engine-state: an older conversation follows Settings without storing")
    resolved = choices.resolution(chain: older, firstTurn: false, settings: .gpt, requested: nil)
    try require(resolved.engine == .gpt, "engine-state: an older conversation follows a Settings change")

    resolved = choices.resolution(chain: first, firstTurn: true, settings: .gpt, requested: nil)
    try require(resolved.engine == .gpt && resolved.perConversation && choices.stored(first) == .gpt && !choices.picked(first),
                "engine-state: a first turn binds Settings without a pick mark")
    resolved = choices.resolution(chain: first, firstTurn: false, settings: .claude, requested: nil)
    try require(resolved.engine == .gpt && resolved.perConversation, "engine-state: a bound conversation keeps its engine")

    choices.choosePending(.claude)
    try require(choices.pending == .claude && choices.pendingPickedAt != nil && choices.isManuallyPicked(chain: nil),
                "engine-state: a pending pick is stored with its time")
    resolved = choices.resolution(chain: picked, firstTurn: true, settings: .gpt, requested: choices.pendingForRequest)
    try require(resolved.engine == .claude && resolved.perConversation && choices.picked(picked), "engine-state: a first request's pick binds as picked")
    choices.adoptPending(sent: .claude, root: picked)
    try require(choices.pending == nil && choices.pendingPickedAt == nil && choices.stored(picked) == .claude,
                "engine-state: adopt clears the sent pending pick")

    let raced = UUID()
    choices.choosePending(.gpt)
    _ = choices.bind(chain: raced, firstTurn: true, requested: .gpt, settings: .claude)
    choices.choosePending(.antigravity)
    choices.adoptPending(sent: .gpt, root: raced)
    try require(choices.stored(raced) == .antigravity && choices.picked(raced) && choices.pending == nil,
                "engine-state: a pick changed in flight is stored for the new root")

    let hostAt = Date(timeIntervalSince1970: 2_000)
    choices.choose(.claude, for: first, at: Date(timeIntervalSince1970: 1_000))
    try require(choices.stored(first) == .claude && choices.picked(first) && choices.pickedAt(first) == Date(timeIntervalSince1970: 1_000),
                "engine-state: a menu pick stores engine, mark and time")
    choices.followSettingsChange(.gpt, activeChain: first, at: hostAt)
    try require(choices.stored(first) == .gpt && choices.isSupersededPhonePick(.claude, for: first),
                "engine-state: a Settings change supersedes the old pick on the open conversation")
    try require(choices.isSupersededPhonePick(.claude, pickedAt: Date(timeIntervalSince1970: 1_500), for: first),
                "engine-state: an older phone pick stays superseded")
    try require(!choices.isSupersededPhonePick(.claude, pickedAt: Date(timeIntervalSince1970: 2_500), for: first),
                "engine-state: a newer phone re-pick is honored")
    choices.choose(.claude, for: first, at: Date(timeIntervalSince1970: 3_000))
    try require(!choices.isSupersededPhonePick(.claude, for: first), "engine-state: a fresh pick clears the superseded list")

    choices.choosePending(.local)
    choices.followSettingsChange(.claude, activeChain: nil)
    try require(choices.pending == nil && choices.stored(first) == .claude, "engine-state: no open conversation clears pending only")

    choices.clearPick(for: first)
    try require(!choices.picked(first) && choices.stored(first) == .claude && !choices.isManuallyPicked(chain: first),
                "engine-state: clearing a pick keeps the stored engine")
    try require(choices.shown(chain: nil, settings: .gpt) == .gpt && choices.shown(chain: older, settings: .local) == .local,
                "engine-state: shown follows Settings without binding")
    try require(choices.stored(older) == nil, "engine-state: shown never binds")

    let own = ConversationModelChoice.sessionOrder(choice: .claude, perConversation: true, settingsOrder: [.gpt, .claude], settingsStored: false)
    let legacy = ConversationModelChoice.sessionOrder(choice: .claude, perConversation: false, settingsOrder: [.gpt, .claude], settingsStored: false)
    try require(own.order == [.claude, .gpt] && own.explicit && legacy.order == [.gpt, .claude] && !legacy.explicit,
                "engine-state: guest session order")
    print("PASS: engine-state transitions")
}

private func engineTurnPickRows() throws {
    typealias Row = (effort: String?, model: String?, deep: Bool, prompt: String, expected: String, picked: Bool)
    let rows: [Row] = [
        (nil, nil, false, "안녕", "low", false),
        (nil, nil, true, "안녕", "max", false),
        (nil, nil, false, "크롬 열어 줘", "high", false),
        (nil, nil, true, "크롬 열어 줘", "max", false),
        ("medium", "gpt-6.2-sol", false, "안녕", "medium", true),
        ("low", nil, true, "화면 봐 줘", "high", true),
        ("xhigh", nil, false, "화면 봐 줘", "xhigh", true),
    ]
    var failure: String?
    for (index, row) in rows.enumerated() {
        let picks = EngineTurnPicks.resolve(prompt: row.prompt, deep: row.deep,
                                            chosenEffort: { $0 == .claude ? row.effort : nil },
                                            chosenModel: { $0 == .claude ? row.model : nil })
        let ok = picks.claude.effort == row.expected && picks.claude.effortPicked == row.picked && picks.claude.model == row.model
            && !picks.gpt.effortPicked && picks.gpt.model == nil
        if !ok, failure == nil { failure = "row \(index): \(picks.claude)" }
    }
    try requireAll("engine-state: EngineTurnPicks table", rows.count, failure)
    let pick = EngineTurnPicks.Pick(effort: "medium", model: nil, effortPicked: true)
    let auto = EngineTurnPicks.Pick(effort: "low", model: nil, effortPicked: false)
    try require(pick.effort(or: "high") == "medium" && auto.effort(or: "high") == "high",
                "engine-state: a menu depth wins over a routed depth, else the routed one")

    let suite = "app.darvis.selftest.engine-picks.\(UUID().uuidString)"
    guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
    defer { ScratchDefaults.discard(suite) }
    ConversationModelPick.setEffort("high", for: .gpt, defaults: defaults)
    ConversationModelPick.setModel("gpt-6.2-astra", for: .gpt, defaults: defaults)
    let mac = EngineTurnPicks.current(prompt: "안녕", deep: false, turn: nil, defaults: defaults)
    let phone = EngineTurnPicks.current(prompt: "안녕", deep: false,
                                        turn: ConversationTurnPick(models: ["claude": "claude-opus-5-5"], efforts: ["claude": "medium"]),
                                        defaults: defaults)
    try require(mac.gpt == .init(effort: "high", model: "gpt-6.2-astra", effortPicked: true) && !mac.claude.effortPicked,
                "engine-state: this Mac's menu picks")
    try require(phone.gpt == .init(effort: "low", model: nil, effortPicked: false)
                && phone.claude == .init(effort: "medium", model: "claude-opus-5-5", effortPicked: true),
                "engine-state: a phone turn's picks replace this Mac's")
}
