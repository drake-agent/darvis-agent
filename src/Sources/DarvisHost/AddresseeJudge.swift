import Foundation
import DarvisCore

public enum AddresseeJudge {
    public static let limit: Duration = .milliseconds(3_500)

    public static func make(writer: OneShotWriter?, limit: Duration = limit) -> AddresseeGate.Judge {
        { line, context in await judge(line, context: context, writer: writer, limit: limit) }
    }

    public static func judge(_ line: String, context: AddresseeContext, writer: OneShotWriter?, limit: Duration = limit) async -> AddresseeVerdict {
        let failed = AddresseeVerdict.unsure(AddresseeReason.failed)
        let input = AddresseeFormat.input(line: line, context: context)
        guard let writer, !SecretText.containsCredentials(input) else { return failed }
        guard let output = await AgentBrief.race(limit, { try await writer(AddresseeFormat.system, input) }) else { return failed }
        return AddresseeFormat.parse(output) ?? failed
    }
}

public final class AddresseeLuna: @unchecked Sendable {
    public static let turnsPerThread = 40
    private let server: CodexConversationServer
    private let lock = NSLock()
    private var chain = UUID()
    private var turns = 0

    public init(executable: URL, logDirectory: URL, environment: [String: String]? = nil, extraConfig: [String] = []) {
        server = CodexConversationServer(executable: executable, logDirectory: logDirectory, textInstructions: AddresseeFormat.system,
                                         environment: environment, extraConfig: extraConfig, keepsThread: true)
    }

    package var retainsThreadOnCancel: Bool { server.keepsThread }

    public var writer: OneShotWriter {
        { [self] _, input in try await server.turn(chain: nextChain(), prompt: input, history: [], effort: "low") { _ in } }
    }

    private func nextChain() -> UUID {
        lock.withLock {
            turns += 1
            if turns > Self.turnsPerThread { chain = UUID(); turns = 1 }
            return chain
        }
    }

    public func warmUp() async {
        await server.warmUp()
        _ = try? await server.turn(chain: nextChain(), prompt: AddresseeFormat.input(line: "(통화 시작 · 준비용 줄, 판정만 해)", context: .init()),
                                   history: [], effort: "low") { _ in }
    }

    public func reset() { lock.withLock { chain = UUID(); turns = 0 } }

    public func stop() async { await server.stop() }
}
