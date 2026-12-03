import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
enum UsageLive {
    private static var reader: UsageReader?
    private static var listener: Task<Void, Never>?

    static func start(codex: URL?, claude: URL?, client: HostClient) {
        guard reader == nil, codex != nil || claude != nil else { return }
        let reader = UsageReader.live(codex: codex, claude: claude) { snapshot in
            UsageBoard.shared.set(snapshot)
            await MainActor.run { UsageGaugeStore.shared.snapshot = snapshot }
        }
        self.reader = reader
        UsageBoard.shared.bind()
        Task { await reader.start() }
        listener = Task {
            for await _ in client.changes() { await reader.noteActivity() }
        }
    }
}
