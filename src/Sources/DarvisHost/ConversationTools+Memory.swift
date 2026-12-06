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

    private static let recentRecallTerms: Set<String> = [
        "방금", "방금전", "아까", "직전", "최근", "이전", "다시", "last", "recent", "earlier", "previous", "just"
    ]

    private static let recallAliases: [[String]] = [
        ["카카오톡", "카톡", "kakaotalk"],
        ["크롬", "chrome"],
        ["사파리", "safari"],
        ["텍스트편집기", "텍스트 편집기", "textedit"],
        ["슬랙", "slack"],
        ["유튜브", "youtube"],
        ["노션", "notion"],
        ["터미널", "terminal"],
    ]

    public static func recallConversations(query: String, in records: [TaskRecord],
                                           excluding currentTurn: UUID? = ConversationTurn.id) -> [RecallHit] {
        let finished = records.filter { record in
            guard record.kind == .conversation, record.id != currentTurn,
                  let result = record.result, !result.isEmpty else { return false }
            return !SecretText.containsCredentials(record.prompt) && !SecretText.containsCredentials(result)
        }
        func makeHit(_ record: TaskRecord) -> RecallHit {
            RecallHit(date: record.createdAt, prompt: SecretText.scrub(record.prompt), answer: SecretText.scrub(record.result ?? ""))
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if trimmed.isEmpty || (!tokens.isEmpty && tokens.allSatisfy { recentRecallTerms.contains($0.lowercased()) }) {
            return finished.sorted { $0.createdAt > $1.createdAt }.prefix(5).map(makeHit)
        }
        let meaningful = tokens.count > 1 ? tokens.filter { $0.count >= 2 && !recentRecallTerms.contains($0.lowercased()) } : tokens
        let queryGroups: [[String]] = (meaningful.isEmpty ? tokens : meaningful).map { token in
            let lower = token.lowercased()
            if let group = recallAliases.first(where: { $0.contains(where: { $0.lowercased() == lower || lower.contains($0.lowercased()) }) }) {
                return Array(Set([token] + group))
            }
            return [token]
        }
        let scored: [(score: Int, record: TaskRecord)] = finished.compactMap { record in
            let haystack = SecretText.scrub(record.prompt) + "\n" + SecretText.scrub(record.result ?? "")
            var score = haystack.localizedCaseInsensitiveContains(trimmed) ? 10 : 0
            for group in queryGroups {
                if group.contains(where: { haystack.localizedCaseInsensitiveContains($0) }) { score += 1 }
            }
            return score > 0 ? (score, record) : nil
        }
        return scored.sorted { a, b in a.score != b.score ? a.score > b.score : a.record.createdAt > b.record.createdAt }
            .prefix(5)
            .map { makeHit($0.record) }
    }
}
