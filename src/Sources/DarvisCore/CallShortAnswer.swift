import Foundation

public enum CallShortAnswer {
    public static let minimumVoiced: Double = 0.3
    public static func expectsAnswer(lastSpoken: String?, spokenEndedAt: Date?, segmentStartedAt: Date, voiced: Double,
                                     window: TimeInterval = AddresseeRules.followUpWindow,
                                     minimumVoiced: Double = CallShortAnswer.minimumVoiced) -> Bool {
        guard let line = lastSpoken?.trimmingCharacters(in: .whitespacesAndNewlines), let last = line.last, "?？".contains(last),
              let ended = spokenEndedAt, voiced >= minimumVoiced else { return false }
        let gap = segmentStartedAt.timeIntervalSince(ended)
        return gap >= -1 && gap <= window
    }
}
