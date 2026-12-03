import Foundation

public enum AgentChatPhrase {
    public static let phrases: [String] = ["open chat", "show me the chat", "채팅 열어줘", "대화 보여줘", "대화창 보여줘"]

    public static func normalized(_ text: String) -> String {
        let joined = String(text.lowercased().filter { !$0.isWhitespace })
        return joined.trimmingCharacters(in: CharacterSet(charactersIn: ".!?~,。"))
    }

    public static func isShowChat(_ text: String) -> Bool {
        forms.contains(normalized(text))
    }

    private static let forms: Set<String> = {
        var all: Set<String> = ["openchat", "openthechat", "showchat", "showthechat", "showmethechat"]
        for noun in ["채팅", "채팅창", "대화", "대화창"] {
            for please in ["", "좀"] {
                for verb in ["열어", "보여"] {
                    for ending in ["줘", "줘요", "주세요"] { all.insert(noun + please + verb + ending) }
                }
            }
        }
        return all
    }()
}
