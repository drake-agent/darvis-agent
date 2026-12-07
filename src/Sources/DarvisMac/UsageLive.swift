import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
enum UsageLive {
    private static var reader: UsageReader?
    private static var listener: Task<Void, Never>?

    @discardableResult
    static func start(codex: URL?, claude: URL?, client: HostClient) -> Task<Void, Never> {
        guard reader == nil, codex != nil || claude != nil else { return Task {} }
        let reader = UsageReader.live(codex: codex, claude: claude) { snapshot in
            UsageBoard.shared.set(snapshot)
            await MainActor.run { UsageGaugeStore.shared.snapshot = snapshot }
        }
        self.reader = reader
        UsageBoard.shared.bind()
        let initialRead = Task {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                final class Gate: @unchecked Sendable {
                    private let lock = NSLock()
                    private var continuation: CheckedContinuation<Void, Never>?
                    init(_ cont: CheckedContinuation<Void, Never>) { continuation = cont }
                    func resumeOnce() {
                        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                            let current = continuation
                            continuation = nil
                            return current
                        }
                        c?.resume()
                    }
                }
                let gate = Gate(cont)
                let timer = Task {
                    try? await Task.sleep(for: .seconds(4))
                    gate.resumeOnce()
                }
                Task {
                    await reader.refresh()
                    timer.cancel()
                    gate.resumeOnce()
                }
            }
            await reader.start()
        }
        listener = Task {
            for await _ in client.changes() { await reader.noteActivity() }
        }
        return initialRead
    }
}
