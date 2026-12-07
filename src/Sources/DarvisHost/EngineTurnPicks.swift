import Foundation
import DarvisCore

public struct EngineTurnPicks: Sendable, Equatable {
    public struct Pick: Sendable, Equatable {
        public let effort: String
        public let model: String?
        public let effortPicked: Bool

        public init(effort: String, model: String?, effortPicked: Bool) {
            self.effort = effort; self.model = model; self.effortPicked = effortPicked
        }

        public func effort(or suggested: String) -> String { effortPicked ? effort : suggested }
    }

    public let gpt: Pick
    public let claude: Pick
    public let antigravity: Pick

    public init(gpt: Pick, claude: Pick, antigravity: Pick) {
        self.gpt = gpt; self.claude = claude; self.antigravity = antigravity
    }

    public static func resolve(prompt: String, deep: Bool,
                               chosenEffort: (ConversationEngine) -> String?,
                               chosenModel: (ConversationEngine) -> String?) -> EngineTurnPicks {
        func pick(_ engine: ConversationEngine) -> Pick {
            let chosen = chosenEffort(engine)
            return Pick(effort: ConversationPrompting.effort(for: prompt, chosen: chosen, deep: deep),
                        model: chosenModel(engine), effortPicked: chosen != nil)
        }
        return EngineTurnPicks(gpt: pick(.gpt), claude: pick(.claude), antigravity: pick(.antigravity))
    }

    public static func current(prompt: String, deep: Bool = ModelPreferences.deepReasoning.value(),
                               turn: ConversationTurnPick? = ConversationTurn.pick,
                               defaults: UserDefaults = .standard) -> EngineTurnPicks {
        resolve(prompt: prompt, deep: deep,
                chosenEffort: { ConversationModelPick.effort(for: $0, turn: turn, defaults: defaults) },
                chosenModel: { ConversationModelPick.model(for: $0, turn: turn, defaults: defaults) })
    }
}
