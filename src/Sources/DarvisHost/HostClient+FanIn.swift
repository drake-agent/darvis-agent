import Foundation
import DarvisCore

extension HostClient {
    func requestFanInCheck() {
        guard !fanInChecking else { fanInAgain = true; return }
        fanInChecking = true
        migrationCallbacks += 1
        Task {
            await self.checkFanIn()
            await self.checkCompare()
            self.fanInCheckFinished()
        }
    }

    private func fanInCheckFinished() {
        migrationCallbacks -= 1
        fanInChecking = false
        if fanInAgain { fanInAgain = false; requestFanInCheck() }
    }

    public func checkFanIn(now: Date = Date()) async {
        guard await store.fanInPending() else { return }
        let records = await store.all()
        for group in CodingFanIn.ready(records) {
            let noteID = UUID()
            do {
                guard let write = try await store.summarizeFanIn(turn: group.turn, tasks: group.tasks.map(\.id),
                                                                 line: CodingFanIn.line(group), noteID: noteID, now: now) else { continue }
                if let chain = write.chain { ConversationChainLedger.shared.answeredOutsideSessions(chain: chain, turnID: noteID) }
                if let onContextNote { await onContextNote(noteID) }
                notifyChanged()
            } catch {
                continue
            }
        }
    }

    public func fanInShown(_ turn: UUID) async {
        if (try? await store.markFanInShown(turn: turn)) == true { notifyChanged() }
    }
}
