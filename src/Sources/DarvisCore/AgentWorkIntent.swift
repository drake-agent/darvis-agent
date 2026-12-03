import Foundation

public enum AgentWorkIntent {
    public static func isCodingWork(_ text: String, isQuestion: Bool) -> Bool {
        CodingIntent.isCoding(text, isQuestion: isQuestion)
    }
}
