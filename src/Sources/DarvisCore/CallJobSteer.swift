import Foundation

public enum CallJobSource: String, Equatable, Sendable, Codable {
    case userVoice
    case typed
    case stop
    case job
    case inbox
}

public struct CallJobInput: Equatable, Sendable {
    public var text: String
    public var source: CallJobSource

    public var preempt: Bool {
        source == .userVoice || source == .typed || source == .stop
    }

    public init(text: String, source: CallJobSource) {
        self.text = text
        self.source = source
    }
}

public struct CallJobQueue: Equatable, Sendable {
    public private(set) var items: [CallJobInput] = []

    public init() {}

    public mutating func insert(_ input: CallJobInput) {
        if input.preempt {
            items.insert(input, at: 0)
        } else {
            items.append(input)
        }
    }
}

public enum CallJobBurst {
    public static func coalesce(_ pieces: [String]) -> [String] {
        let trimmed = pieces
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard trimmed.count > 1 else { return trimmed }
        let enders: Set<Character> = [".", "!", "?", "。"]
        let short = trimmed.allSatisfy { piece in
            piece.count <= 12 && piece.allSatisfy { !enders.contains($0) }
        }
        guard short else { return trimmed }
        return [trimmed.joined(separator: " ")]
    }
}

public enum CallSteerPlan: Equatable, Sendable {
    case turnSteer
    case followUp(UUID)
    case coding
    case held
}

public enum CallSteerMessage {
    public static let method = "turn/steer"
}
