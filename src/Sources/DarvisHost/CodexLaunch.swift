import Foundation
import DarvisCore

public struct CodexLaunch: Codable, Sendable, Equatable {
    public enum Instruction: String, Codable, Sendable {
        case mode, codeTrace = "code-trace", teamAttack = "team-attack", other

        public init(_ text: String?) {
            switch text {
            case nil: self = .mode
            case CodeTrace.instruction: self = .codeTrace
            case TeamRun.attackInstruction: self = .teamAttack
            default: self = .other
            }
        }

        public var text: String? {
            switch self {
            case .codeTrace: CodeTrace.instruction
            case .teamAttack: TeamRun.attackInstruction
            case .mode, .other: nil
            }
        }
    }

    public var cwd: String
    public var mode: AgentMode
    public var conversation: Bool
    public var thread: String?
    public var requireIdle: Bool
    public var images: [String]
    public var prompt: String = ""
    public var instruction: Instruction
    public var instructionDigest: String
    public var build: String

    public init(cwd: String, mode: AgentMode, conversation: Bool, thread: String?, requireIdle: Bool, images: [String],
                prompt: String, instruction: Instruction, instructionDigest: String,
                build: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev") {
        self.cwd = cwd; self.mode = mode; self.conversation = conversation; self.thread = thread
        self.requireIdle = requireIdle; self.images = images; self.prompt = prompt; self.instruction = instruction
        self.instructionDigest = instructionDigest; self.build = build
    }

    private enum CodingKeys: String, CodingKey {
        case cwd, mode, conversation, thread, requireIdle, images, instruction, instructionDigest, build
    }

    public var traceText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
    }

    public init?(traceText: String) {
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(traceText.utf8)) else { return nil }
        self = value
    }

    public var summary: String {
        "\(mode.rawValue) conversation=\(conversation) thread=\(thread ?? "-") idle=\(requireIdle) images=\(images.count) "
            + "instruction=\(instruction.rawValue) \(instructionDigest)"
    }
}
