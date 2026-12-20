import Foundation
import DarvisCore

final class DasksTriagePinStore: @unchecked Sendable {
    private struct Pin {
        let draft: DasksBatchTriageDraft
        let board: URL
        let resolution: DasksTriageBatchResolution
    }

    private let lock = NSLock()
    private var pins: [UUID: Pin] = [:]
    private var order: [UUID] = []
    private var refusals: [(draft: DasksBatchTriageDraft, reason: String)] = []

    private static let maxPins = 32
    private static let maxRefusals = 16

    func store(id: UUID, draft: DasksBatchTriageDraft, board: URL, resolution: DasksTriageBatchResolution) {
        lock.withLock {
            refusals.removeAll { $0.draft == draft }
            pins[id] = Pin(draft: draft, board: board, resolution: resolution)
            order.removeAll { $0 == id }
            order.append(id)
            while order.count > Self.maxPins {
                let oldest = order.removeFirst()
                pins.removeValue(forKey: oldest)
            }
        }
    }

    func take(id: UUID) -> (draft: DasksBatchTriageDraft, board: URL, resolution: DasksTriageBatchResolution)? {
        lock.withLock {
            guard let pin = pins.removeValue(forKey: id) else { return nil }
            order.removeAll { $0 == id }
            return (pin.draft, pin.board, pin.resolution)
        }
    }

    func recordRefusal(draft: DasksBatchTriageDraft, reason: String) {
        lock.withLock {
            refusals.removeAll { $0.draft == draft }
            refusals.append((draft, reason))
            if refusals.count > Self.maxRefusals {
                refusals.removeFirst(refusals.count - Self.maxRefusals)
            }
        }
    }

    func takeRefusal(for draft: DasksBatchTriageDraft) -> String? {
        lock.withLock {
            guard let index = refusals.firstIndex(where: { $0.draft == draft }) else { return nil }
            return refusals.remove(at: index).reason
        }
    }
}

extension ConversationTools {
    static var dasksTriageBatchDefinition: [String: Any] {
        [
            "type": "function",
            "name": DasksBatchTriageDraft.toolName,
            "description": "Alex가 대화에서 Dasks 내 차례 카드 1–10건의 결정·질문 응답·답 메모를 말하면 한 번의 Mac 전체 초안 확인 카드로 묶어 기록한다. 먼저 dasks_turns로 정확한 카드 id·종류·선택지 키를 확인한 뒤 호출한다. 보드의 실제 카드 종류에 맞춰 action을 고른다(질문 카드는 ask, 승인·결정 서명 카드는 decide, 서명 없는 카드는 note). Mac 화면에서 Alex가 1탭으로 허용해야 보드에 기록된다. 결과로 받은 보고를 차분하게 요약해 전한다.", // copy:prompt
            "inputSchema": [
                "type": "object",
                "properties": [
                    "items": [
                        "type": "array",
                        "minItems": 1,
                        "maxItems": DasksBatchTriageDraft.maxItems,
                        "description": "처리할 Dasks 카드 목록(1–10건, 카드 id 중복 불가)",
                        "items": [
                            "type": "object",
                            "properties": [
                                "card": ["type": "string", "description": "Dasks 카드 id(예: darvis.t-...)"],
                                "action": ["type": "string", "enum": DasksBatchTriageAction.allCases.map(\.rawValue),
                                           "description": "decide: 승인·결정 서명, ask: 질문(A/B 등) 응답, note: 서명 없는 카드 답 메모"],
                                "choice": ["type": "string", "description": "decide면 approve/reject/retry, ask면 선택지 키(예: A, B, none), note면 빈 문자열"],
                                "comment": ["type": "string", "description": "decide·ask의 짧은 한 줄 메모(없으면 빈 문자열), note면 보드에 남길 답 내용"]
                            ],
                            "required": ["action", "card", "choice", "comment"],
                            "additionalProperties": false
                        ]
                    ]
                ],
                "required": ["items"],
                "additionalProperties": false
            ]
        ]
    }

    static func parseDasksTriageBatch(_ object: [String: Any]) throws -> ConversationToolCall {
        let invalid = DarvisError.unsupported("\(DasksBatchTriageDraft.toolName) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") // copy:prompt
        guard Set(object.keys) == ["items"], let rawItems = object["items"] as? [[String: Any]], !rawItems.isEmpty else {
            throw invalid
        }
        var items: [DasksBatchTriageItem] = []
        items.reserveCapacity(rawItems.count)
        for entry in rawItems {
            guard Set(entry.keys) == ["card", "action", "choice", "comment"],
                  let card = entry["card"] as? String,
                  let actionRaw = entry["action"] as? String,
                  let action = DasksBatchTriageAction(rawValue: actionRaw),
                  let choice = entry["choice"] as? String,
                  let comment = entry["comment"] as? String else {
                throw invalid
            }
            do {
                items.append(try DasksBatchTriageItem(card: card, action: action, choice: choice, comment: comment))
            } catch {
                throw DarvisError.unsupported(error.message)
            }
        }
        do {
            return .dasksTriageBatch(try DasksBatchTriageDraft(items: items))
        } catch {
            throw DarvisError.unsupported(error.message)
        }
    }

    func prepareDasksTriageBatch(_ draft: DasksBatchTriageDraft, now: Date) async -> CodexApprovalRequest? {
        guard AgentWork.enabled else {
            dasksTriagePins.recordRefusal(draft: draft, reason: Self.dasksOffReply)
            return nil
        }
        guard DarvisProfile.allowsEstate("dasks board") else {
            dasksTriagePins.recordRefusal(draft: draft, reason: "이 Darvis에서는 Dasks 보드를 쓰지 않아요.") // copy:prompt
            return nil
        }
        let client = dasksBoard()
        let turns: [DasksTurn]
        do {
            turns = try await client.turns(answered: DasksAnswered(board: client.board).keys)
        } catch {
            dasksTriagePins.recordRefusal(draft: draft, reason: error.message)
            return nil
        }
        let resolution: DasksTriageBatchResolution
        do {
            resolution = try DasksTriageBatchResolution.resolve(draft, turns: turns)
        } catch {
            dasksTriagePins.recordRefusal(draft: draft, reason: error.message)
            return nil
        }
        var card = CodexApprovalRequest(kind: .browser, command: resolution.shown, cwd: "Dasks 보드",
                                        reason: "Darvis 대화에서 요청한 Dasks 일괄 처리예요.",
                                        expiresAt: now.addingTimeInterval(confirmationWindow))
        card.irreversible = Self.irreversibleTool(.dasksTriageBatch(draft))
        dasksTriagePins.store(id: card.id, draft: draft, board: client.board, resolution: resolution)
        return card
    }

    func performDasksTriageBatch(_ draft: DasksBatchTriageDraft, approved: CodexApprovalRequest?) async throws -> String {
        try Self.dasksAllowed()
        guard DarvisProfile.allowsEstate("dasks board") else {
            throw DarvisError.unsupported("이 Darvis에서는 Dasks 보드를 쓰지 않아요.") // copy:prompt
        }
        guard let approved else {
            if let reason = dasksTriagePins.takeRefusal(for: draft) {
                return Self.notStarted(reason)
            }
            Self.noConfirmer(nil)
            throw DarvisError.unsupported(Self.unconfirmed)
        }
        guard approved.acceptsOnlyWholeDraft, approved.irreversible == DasksBatchTriageDraft.toolName,
              let pinned = dasksTriagePins.take(id: approved.id),
              pinned.draft == draft, approved.command == pinned.resolution.shown else {
            Self.noConfirmer(approved)
            throw DarvisError.unsupported(Self.unconfirmed)
        }
        let client = dasksBoard()
        guard client.board == pinned.board else {
            return Self.notStarted("확인하는 사이 Dasks 보드 주소가 바뀌어 실행하지 않았어요. 다시 요청해 주세요.") // copy:prompt
        }
        let answered = DasksAnswered(board: pinned.board)
        var outcomes: [DasksTriageItemOutcome] = []
        var recordedKeys: [String] = []
        var cancelledMidBatch = false
        outcomes.reserveCapacity(pinned.resolution.items.count)
        for (index, item) in pinned.resolution.items.enumerated() {
            if Task.isCancelled {
                guard !outcomes.isEmpty else { throw CancellationError() }
                cancelledMidBatch = true
                for rest in pinned.resolution.items.dropFirst(index) {
                    outcomes.append(DasksTriageItemOutcome(
                        card: rest.card, title: rest.title, choiceLabel: rest.choiceLabel,
                        status: .failed(reason: "중단돼 시도하지 않았어요")
                    ))
                }
                break
            }
            var loggedOutReason: String?
            switch await Self.recordTriageTap(item.tap, on: client) {
            case .success(let reply):
                answered.record(item.answerKey)
                recordedKeys.append(item.answerKey)
                outcomes.append(DasksTriageItemOutcome(
                    card: item.card, title: item.title, choiceLabel: item.choiceLabel,
                    status: .recorded(alreadyRecorded: reply == "이미 기록돼 있어요")
                ))
            case .failure(let error):
                let reason = error.message
                outcomes.append(DasksTriageItemOutcome(
                    card: item.card, title: item.title, choiceLabel: item.choiceLabel,
                    status: .failed(reason: reason)
                ))
                if error == .notLoggedIn { loggedOutReason = reason }
            }
            if let loggedOutReason {
                for rest in pinned.resolution.items.dropFirst(index + 1) {
                    outcomes.append(DasksTriageItemOutcome(
                        card: rest.card, title: rest.title, choiceLabel: rest.choiceLabel,
                        status: .failed(reason: loggedOutReason)
                    ))
                }
                break
            }
        }
        if !recordedKeys.isEmpty, let sync = onDasksBoardWrite {
            let board = pinned.board
            let keys = recordedKeys
            await Task { await sync(board, keys) }.value
        }
        let remaining = (cancelledMidBatch || Task.isCancelled) ? nil : (try? await client.turns(answered: answered.keys).count)
        let batchOutcome = DasksTriageBatchOutcome(results: outcomes, remainingTurns: remaining, cancelled: cancelledMidBatch)
        let report = batchOutcome.report
        IrreversibleGate.noteSaid(approved.id, line: report, id: batchOutcome.recordedIDs)
        return report
    }

    /// One board write as a value, so the batch loop never catches a typed error (Swift 6.3.3 SILGen crashes on that).
    private static func recordTriageTap(_ tap: DasksTap, on client: DasksBoardClient) async -> Result<String, DasksBoardError> {
        do throws(DasksBoardError) {
            return .success(try await client.record(tap))
        } catch {
            return .failure(error)
        }
    }
}
