import Foundation
import DarvisCore

package enum TalkPhase: Equatable, Sendable { case idle, armed, preparing, listening, finishing }

extension TalkHold {
    var phase: TalkPhase {
        switch self {
        case .idle: .idle
        case .armed: .armed
        case .preparing: .preparing
        case .listening: .listening
        case .finishing, .attachingPictures: .finishing
        }
    }
}

package enum ThoughtRecordingEffect: Equatable, Sendable {
    case none
    case stopSpeaking
    case scheduleNotices
}

package enum VoiceReducer {
    package static func dictationPhase(_ talk: TalkPhase) -> DictationPhase {
        switch talk {
        case .listening: .capturing
        case .finishing: .finishing
        case .idle, .armed, .preparing: .waiting
        }
    }

    package static func state(talk: TalkPhase, dictating: Bool, output: @autoclosure () -> VoiceOutputOwner) -> VoiceState {
        if dictating { return .dictating(dictationPhase(talk)) }
        switch talk {
        case .preparing: return .preparing
        case .listening: return .listening
        case .finishing: return .finishing
        case .idle, .armed:
            switch output() {
            case .idle: return .idle
            case .speaking: return .speaking
            case .recordingThought: return .recordingThought
            }
        }
    }

    package static func speaking(_ playing: Bool, owner: VoiceOutputOwner) -> VoiceOutputOwner {
        if playing { return owner == .idle ? .speaking : owner }
        return owner == .speaking ? .idle : owner
    }

    package static func recordingThought(_ on: Bool, owner: VoiceOutputOwner) -> (owner: VoiceOutputOwner, effect: ThoughtRecordingEffect) {
        if on { return owner == .recordingThought ? (owner, .none) : (.recordingThought, .stopSpeaking) }
        return owner == .recordingThought ? (.idle, .scheduleNotices) : (owner, .none)
    }

    package static func accepts(generation: Int, current: Int) -> Bool { generation == current }

    package static let joinWindow: TimeInterval = 0.15

    package static func lineStarted(_ text: String, answer: UUID, previous: SpokenNow?, now: Date, id: UUID) -> SpokenNow {
        if let previous, previous.answer == answer, now.timeIntervalSince(previous.startedAt) < joinWindow {
            return SpokenNow(text: previous.text + " " + text, answer: answer, startedAt: previous.startedAt, id: id)
        }
        return SpokenNow(text: text, answer: answer, startedAt: now, id: id)
    }

    package static func canAnswer(_ target: QuestionSpeechTarget, task: TaskRecord?, now: Date) -> Bool {
        guard let task, task.id == target.taskID, task.status == .awaitingInput,
              let input = task.pendingInput, input.id == target.inputID, now < input.expiresAt else { return false }
        return input.questions.contains { $0.id == target.questionID }
    }
}

package enum ConversationReducer {
    package static func openApproval(_ current: TaskRecord?, now: Date) -> CodexApprovalRequest? {
        guard let current, current.status == .awaitingApproval, let approval = current.pendingApproval,
              now < approval.expiresAt else { return nil }
        return approval
    }
}

package struct CallIntakeFacts: Equatable, Sendable {
    package var persistenceFailed: Bool
    package var durable: Bool
    package var wouldStart: Bool

    package init(persistenceFailed: Bool, durable: Bool, wouldStart: Bool) {
        self.persistenceFailed = persistenceFailed; self.durable = durable; self.wouldStart = wouldStart
    }
}

package enum CallIntakeReducer {
    package static let refusedLine = "보내지 않았어요 · 다시 말해 주세요" // copy:voice

    package static let refused = CallIntake(jobID: nil, state: nil, line: refusedLine)

    package static func lostOnSave(state: CallJobState, interrupted: Bool) -> Bool { state == .failed && interrupted }

    package static func line(jobID: String, state: CallJobState, summary: String?, held: Bool, facts: CallIntakeFacts) -> String {
        if state == .failed { return summary ?? refusedLine }
        if facts.persistenceFailed { return "\(jobID)번 · 저장을 확인하지 못해 멈췄어요" } // copy:voice
        let head = facts.durable ? "\(jobID)번 받았어요" : "\(jobID)번" // copy:voice
        let starts = held ? facts.wouldStart : state == .running
        if !starts { return head + " · 앞 일이 끝나면 시작해요" } // copy:voice
        return head + (held ? " · 2초 뒤 시작해요" : " · 시작해요") // copy:voice
    }

    package static func launchUnproven(jobID: String, state: CallJobState, unproven: Bool, heldOnDisk: Bool) -> String? {
        guard unproven, state.isActive, !heldOnDisk else { return nil }
        return "\(jobID)번 · 저장을 확인하지 못했어요 · 앱을 다시 열면 시작될 수 있어요" // copy:voice
    }

    package struct HeldSlot: Equatable, Sendable {
        package private(set) var id: String?

        package init(id: String? = nil) { self.id = id }

        package mutating func hold(jobID: String, held: Bool) { if held { id = jobID } }

        package mutating func take() -> String? {
            defer { id = nil }
            return id
        }

        package mutating func started(_ jobID: String) { if id == jobID { id = nil } }

        package mutating func dropped(stillHeldActive: Bool) { if !stillHeldActive { id = nil } }
    }
}
