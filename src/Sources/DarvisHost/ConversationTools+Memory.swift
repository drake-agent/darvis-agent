import Foundation
import DarvisCore

extension ConversationTools {
    static func performRemember(_ text: String, memory: ConversationMemory, proposer: (any MemoryProposing)?,
                                provider: (any MemoryProvider)?) async throws -> String {
        switch try await memory.remember(text) {
        case .stored(let fact):
            if let provider { await provider.save(fact) } else { await proposer?.propose(MemoryProposal(kind: .remember, fact: fact)) }
            return "기억했어요: \(fact.text)"
        case .existing(let fact): return "이미 기억하고 있어요: \(fact.text)"
        }
    }

    static func performForget(_ query: String, memory: ConversationMemory, proposer: (any MemoryProposing)?,
                              provider: (any MemoryProvider)?) async throws -> String {
        let removed = try await memory.forget(query)
        var texts = removed.map(\.text)
        if let provider {
            for fact in removed { await provider.forget(fact) }
            for text in await provider.forget(matching: query) where !texts.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
                texts.append(text)
            }
        } else {
            for fact in removed { await proposer?.propose(MemoryProposal(kind: .forget, fact: fact)) }
        }
        return texts.isEmpty ? "그런 기억이 없어요." : "잊었어요: " + texts.joined(separator: "; ")
    }

    static func performRecall(_ query: String, memory: ConversationMemory, provider: (any MemoryProvider)?,
                              recall: @escaping @Sendable (String) async -> [RecallHit], estateRecall: @escaping @Sendable (String) async -> [EstateRecallHit],
                              workRecall: @escaping @Sendable (String) async -> [WorkRecallHit], pages: (any LivePageControlling)?) async -> String {
        let search: @Sendable (String) async -> [EstateRecallHit]
        if let provider { search = { await provider.search($0) } } else { search = estateRecall }
        async let estateHits = search(query)
        async let workHits = workRecall(query)
        let hits = await recall(query).sorted { $0.date > $1.date }
        let facts = await memory.snapshot().facts.filter { $0.text.localizedCaseInsensitiveContains(query) }
        var estate = await estateHits
        if provider?.kind == .local {
            estate.removeAll { hit in facts.contains { $0.text.caseInsensitiveCompare(hit.text) == .orderedSame } }
        }
        let label = provider?.recallLabel ?? "estate 정본"
        let shown = (estate.isEmpty && facts.isEmpty) || { do { try pages?.notePersonalRecall(); return true } catch { return false } }()
        let work = await workHits
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let personal = !shown ? ["개인 기억을 찾았지만 페이지 파일에 표시를 남기지 못해 보여 주지 않았어요. 앱 데이터 폴더의 권한과 디스크 공간을 확인해 주세요."]
            : facts.map { "기억: \($0.text)" } + estate.prefix(5).map { "\(label)\($0.since.isEmpty ? "" : " \($0.since)"): \($0.text)" }
        let lines = hits.prefix(5).map { "\(formatter.string(from: $0.date)) · 사용자: \(String($0.prompt.prefix(160))) · Darvis: \(String($0.answer.prefix(160)))" }
            + personal + work.prefix(5).map(\.line)
        return lines.isEmpty ? "관련된 지난 대화나 기억을 찾지 못했어요." : ConversationTools.limited(lines.joined(separator: "\n"))
    }
}
