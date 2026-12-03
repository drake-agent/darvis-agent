import Foundation
import AppKit
import DarvisCore

extension HostClient {
    func startSummary(_ record: TaskRecord, text: String) async {
        guard summaries[record.id] == nil, record.status == .completed else { return }
        do { try await store.setCodexSummary(record.id, result: text, summary: .init(state: .preparing)) }
        catch { return }
        summaries[record.id] = Task { [weak self, codexWriting, store] in
            let summary = await codexWriting.summarize(AppPreview.stripped(text))
            try? await store.setCodexSummary(record.id, result: text, summary: summary)
            await self?.summaryFinished(record.id)
        }
    }
    private func summaryFinished(_ id: UUID) { summaries.removeValue(forKey: id) }
    func researchProgress(_ message: String, record: TaskRecord) async throws {
        try Task.checkCancellation()
        _ = try await store.update(record.id, generation: record.generation, status: .running, progress: message)
    }
    func researchContext(for record: TaskRecord) async throws -> [TaskRecord] {
        var history: [TaskRecord] = [], next = record.parentTaskID, seen: Set<UUID> = [record.id]
        while let id = next, history.count < 8 {
            guard seen.insert(id).inserted, let previous = await store.get(id),
                  previous.kind == .research, previous.canFollowUp else { throw DarvisError.invalidRequest }
            history.append(previous)
            next = previous.parentTaskID
        }
        return history.reversed()
    }
    package func conversationContext(for record: TaskRecord) async throws -> [ConversationMessage] {
        var history: [[ConversationMessage]] = [], next = record.parentTaskID, seen: Set<UUID> = [record.id]
        var bytes = 0, pairs = 0
        while let id = next, pairs < LocalConversation.maximumContextTurns {
            try Task.checkCancellation()
            guard seen.insert(id).inserted, let previous = await store.get(id), previous.kind == .conversation,
                  previous.canFollowUp, let answer = previous.result else { throw DarvisError.invalidRequest }
            let notes = (previous.contextNotes ?? []).flatMap { [ConversationMessage(role: .user, text: CodingFanIn.contextPrompt),
                                                                 ConversationMessage(id: $0.id, role: .assistant, text: $0.text)] }
            let turn = [ConversationMessage(role: .user, text: previous.prompt), .init(id: previous.id, role: .assistant, text: answer)] + notes
            let turnBytes = turn.reduce(0) { $0 + $1.text.utf8.count }
            guard bytes + turnBytes <= LocalConversation.maximumContextBytes, pairs + turn.count / 2 <= LocalConversation.maximumContextTurns else { break }
            history.append(turn)
            bytes += turnBytes
            pairs += turn.count / 2
            next = previous.parentTaskID
        }
        return history.reversed().flatMap { $0 }
    }
    func conversationRoot(for record: TaskRecord) async throws -> UUID {
        var root = record.id, next = record.parentTaskID, seen: Set<UUID> = [record.id]
        while let id = next {
            guard seen.insert(id).inserted, let parent = await store.get(id), parent.kind == .conversation else {
                throw DarvisError.invalidRequest
            }
            root = id
            next = parent.parentTaskID
        }
        return root
    }
    func finishResearch(_ result: ResearchResult, record: TaskRecord) async {
        researchFetches.removeValue(forKey: record.id)
        guard let current = await store.get(record.id), !current.status.isTerminal, current.generation == record.generation else { return }
        do {
            _ = try await store.update(record.id, generation: record.generation, status: result.isComplete ? .completed : .failed,
                                       progress: result.isComplete ? "출처의 근거 문구를 확인했어요" : "일부 출처를 확인하지 못했어요",
                                       error: !result.isComplete ? "답변에 필요한 출처를 확인하지 못했어요. 읽을 수 있는 다른 후보로 다시 요청해 주세요." : nil,
                                       research: result)
        } catch DarvisError.staleGeneration { }
        catch DarvisError.invalidTransition { }
        catch { persistenceFaults[record.id] = error.localizedDescription }
    }
    func failResearch(_ message: String, record: TaskRecord) async {
        researchFetches.removeValue(forKey: record.id)
        guard let current = await store.get(record.id), !current.status.isTerminal, current.generation == record.generation else { return }
        do { _ = try await store.update(record.id, generation: record.generation, status: .failed, progress: record.parentTaskID == nil ? "비교를 완료하지 못했어요" : "후속 답변을 완료하지 못했어요", error: message) }
        catch DarvisError.staleGeneration { }
        catch DarvisError.invalidTransition { }
        catch { persistenceFaults[record.id] = error.localizedDescription }
    }
}
