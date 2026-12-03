import Foundation
import DarvisCore

public struct VariantPick: Sendable, Equatable {
    public var letter: String
    public var group: UUID?
    public init(letter: String, group: UUID? = nil) { self.letter = letter.uppercased(); self.group = group }
}

extension ConversationTools {
    static let pickVariantName = "pick_variant"

    static var pickVariantDefinition: [String: Any] {
        ["type": "function", "name": pickVariantName,
         "description": "dispatch_coding의 variants로 만든 여러 버전이나 끝난 비교 실행(compare_agents)의 결과 중 Alex가 고른 하나를 남기고 나머지는 접는다('B로', '두 번째 거'). 비교 실행은 고른 것만 기록한다. 지워지는 것은 없다. 비교 실행의 나머지 작업 공간을 지우는 것은 compare_pick이 한다. group을 안 주면 이 대화의 가장 최근 버전 묶음이나 비교 실행.", // copy:prompt
         "inputSchema": ["type": "object", "properties": [
            "letter": ["type": "string", "description": "고른 버전의 글자: A, B 또는 C"],
            "group": ["type": "string", "description": "버전 묶음 id (dispatch_coding 결과에 나온 것) 또는 비교 실행 그룹 id. 없으면 가장 최근 묶음"] // copy:prompt
         ], "required": ["letter"], "additionalProperties": false]]
    }

    static func parsePickVariant(_ object: [String: Any]) throws -> ConversationToolCall {
        let invalid = DarvisError.unsupported("\(pickVariantName) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") // copy:prompt
        guard Set(object.keys).isSubset(of: ["letter", "group"]), let letter = object["letter"] as? String,
              letter.count == 1, letter.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) && $0.isASCII }) else { throw invalid }
        var group: UUID?
        if let raw = object["group"] {
            guard let text = raw as? String, let id = UUID(uuidString: text) else { throw invalid }
            group = id
        }
        return .pickVariant(VariantPick(letter: letter, group: group))
    }

    static func performPickVariant(_ pick: VariantPick, dispatcher: CodingDispatcher?) async -> String {
        guard let host = dispatcher?.bound else { return "여러 버전을 고를 수 없어요." } // copy:prompt
        return await host.pickVariant(pick, turn: ConversationTurn.id)
    }
}

extension HostClient {
    public func pickVariant(_ pick: VariantPick, turn: UUID?) async -> String {
        let records = await store.all()
        var group: UUID?, compare = false
        if let named = pick.group {
            if records.contains(where: { $0.codingVariant?.group == named }) { group = named }
            else if CompareRun.group(named, in: records) != nil { group = named; compare = true }
        } else if let turn {
            let chain = conversationRoot(turn, records: records)
            var newest: (group: UUID, at: Date, compare: Bool)?
            for task in records where (task.codingVariant != nil && task.reviewOf == nil) || task.compare != nil {
                guard let by = task.dispatchedBy, conversationRoot(by, records: records) == chain,
                      let id = task.codingVariant?.group ?? task.compare?.group, task.createdAt >= (newest?.at ?? .distantPast) else { continue }
                newest = (id, task.createdAt, task.codingVariant == nil)
            }
            group = newest?.group; compare = newest?.compare ?? false
        }
        guard let group else { return "고를 버전 묶음이 없어요. 바뀐 것은 없어요." } // copy:prompt
        if compare { return await pickCompareRecord(group: group, letter: pick.letter) }
        do {
            guard try await store.pickVariant(group: group, letter: pick.letter) else {
                return "그 묶음에 버전 \(pick.letter)이(가) 없어요. 바뀐 것은 없어요." // copy:prompt
            }
        } catch { return "버전을 고르지 못했어요: \(error.localizedDescription)" } // copy:prompt
        notifyChanged()
        let others = records.filter { $0.codingVariant?.group == group && $0.codingVariant?.letter != pick.letter }
            .compactMap { $0.codingVariant?.letter }.sorted()
        return "버전 \(pick.letter)를 골랐어요" + (others.isEmpty ? "." : ". \(others.joined(separator: ", "))는 접었어요(지우지 않았어요).") // copy:prompt
    }

    private func pickCompareRecord(group: UUID, letter: String) async -> String {
        guard let run = CompareRun.group(group, in: await store.all()) else { return "그 비교 실행을 찾지 못했어요. 바뀐 것은 없어요." } // copy:prompt
        guard run.synthesis != nil else { return "비교 실행이 아직 끝나지 않았어요. 바뀐 것은 없어요." } // copy:prompt
        guard let slot = CompareRun.slot(letter), let kept = run.entry(slot: slot) else {
            return "그 비교 실행에는 \(letter)가 없어요. 바뀐 것은 없어요." // copy:prompt
        }
        if let picked = run.picked, picked != slot { return "이미 \(CompareRun.letter(picked))를 골랐어요. 바뀐 것은 없어요." } // copy:prompt
        if run.picked == nil {
            do {
                guard try await store.pickCompare(group: group, slot: slot) else {
                    return "이미 다른 결과를 골랐거나 아직 끝나지 않은 비교 실행이에요. 바뀐 것은 없어요." // copy:prompt
                }
            } catch { return "비교 결과를 고르지 못했어요: \(error.localizedDescription)" } // copy:prompt
            notifyChanged()
        }
        let others = Self.removable(run, keeping: slot).map(\.label)
        return "비교 실행에서 \(kept.label)를 골랐어요. 지운 것은 없어요" // copy:prompt
            + (others.isEmpty ? "." : ". \(others.joined(separator: ", ")) 작업 공간을 지우려면 compare_pick으로 정리해요.") // copy:prompt
    }

    private func conversationRoot(_ turn: UUID, records: [TaskRecord]) -> UUID {
        var current = turn
        for _ in 0..<64 {
            guard let parent = records.first(where: { $0.id == current })?.parentTaskID else { break }
            current = parent
        }
        return current
    }
}
