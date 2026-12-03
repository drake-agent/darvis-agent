import Foundation
import DarvisHost

final class CallFrontDeskLuna: @unchecked Sendable {
    static let turnsPerThread = 40
    private let server: CodexConversationServer
    private let lock = NSLock()
    private var chain = UUID()
    private var turns = 0

    init(executable: URL, logDirectory: URL, environment: [String: String]? = nil, extraConfig: [String] = []) {
        server = CodexConversationServer(
            executable: executable,
            logDirectory: logDirectory,
            textInstructions: CallFrontDesk.system,
            environment: environment,
            extraConfig: extraConfig,
            keepsThread: true
        )
    }

    var writer: OneShotWriter {
        { [self] _, input in
            try await server.turn(chain: nextChain(), prompt: input, history: [], effort: "low") { _ in }
        }
    }

    private func nextChain() -> UUID {
        lock.withLock {
            turns += 1
            if turns > Self.turnsPerThread {
                chain = UUID()
                turns = 1
            }
            return chain
        }
    }

    func warmUp() async {
        await server.warmUp()
        let primer = CallFrontDesk.input(line: "(통화 시작 · 준비용 줄, 짧게 답해)", context: .init(), jobs: [])
        _ = try? await server.turn(chain: nextChain(), prompt: primer, history: [], effort: "low") { _ in }
    }

    func reset() { lock.withLock { chain = UUID(); turns = 0 } }

    func stop() async { await server.stop() }
}
