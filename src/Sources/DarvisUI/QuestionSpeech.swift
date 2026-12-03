import Foundation
import DarvisCore

package struct QuestionSpeechTarget: Equatable {
    package let taskID: UUID
    package let inputID: UUID
    package let questionID: String
    package init(taskID: UUID, inputID: UUID, questionID: String) {
        self.taskID = taskID; self.inputID = inputID; self.questionID = questionID
    }
}

package struct QuestionAnswerDraft: Equatable {
    package var answers: [String: String] = [:]
    package var customQuestions: Set<String> = []
    package init() {}

    package mutating func applySpeech(_ text: String, to question: CodexInputQuestion) -> String {
        let hasDraft = (question.options.isEmpty || customQuestions.contains(question.id)) && !(answers[question.id] ?? "").isEmpty
        let matches = question.options.filter { $0.label.caseInsensitiveCompare(text) == .orderedSame }
        if !hasDraft, matches.count == 1 {
            answers[question.id] = matches[0].label
            customQuestions.remove(question.id)
        } else if question.allowsFreeText {
            answers[question.id] = hasDraft ? answers[question.id]! + " " + text : text
            customQuestions.insert(question.id)
        } else {
            answers.removeValue(forKey: question.id)
            return "‘\(text)’로 들음 · 표시된 선택지에서 고르기"
        }
        return "마이크 꺼짐 · 답 확인 뒤 보내기"
    }
}

package struct QuestionStepper: Equatable {
    package var draft = QuestionAnswerDraft()
    package var step = 0
    package var reviewing = false
    package init(draft: QuestionAnswerDraft = .init(), step: Int = 0, reviewing: Bool = false) {
        self.draft = draft; self.step = step; self.reviewing = reviewing
    }

    package static func isStepped(_ request: CodexInputRequest) -> Bool { request.questions.count >= 2 }

    package func stepIsAnswered(_ question: CodexInputQuestion) -> Bool {
        guard let answer = draft.answers[question.id], !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              answer.utf8.count <= 8000 else { return false }
        return question.allowsFreeText || question.options.contains { $0.label == answer }
    }

    package mutating func next(_ request: CodexInputRequest) {
        guard !reviewing, request.questions.indices.contains(step), stepIsAnswered(request.questions[step]) else { return }
        if step + 1 < request.questions.count { step += 1 } else { reviewing = true }
    }

    package mutating func back() {
        if reviewing { reviewing = false } else if step > 0 { step -= 1 }
    }

    package mutating func edit(_ index: Int) {
        guard index >= 0 else { return }
        step = index; reviewing = false
    }

    package func submission(_ request: CodexInputRequest) -> [String: String]? {
        guard reviewing, (try? request.validate(answers: draft.answers)) != nil else { return nil }
        return draft.answers
    }
}

package struct QuestionFormDraft: Equatable {
    package var stepper: QuestionStepper
    package var voiceNotes: [String: String]
    package init(stepper: QuestionStepper, voiceNotes: [String: String]) { self.stepper = stepper; self.voiceNotes = voiceNotes }

    package func merged(since base: QuestionFormDraft, onto kept: QuestionFormDraft?) -> QuestionFormDraft {
        guard var result = kept else { return self }
        let mine = stepper.draft, old = base.stepper.draft
        let ids = Set(mine.answers.keys).union(old.answers.keys).union(mine.customQuestions).union(old.customQuestions)
        for id in ids where mine.answers[id] != old.answers[id]
            || mine.customQuestions.contains(id) != old.customQuestions.contains(id) {
            result.stepper.draft.answers[id] = mine.answers[id]
            if mine.customQuestions.contains(id) { result.stepper.draft.customQuestions.insert(id) }
            else { result.stepper.draft.customQuestions.remove(id) }
        }
        for id in Set(voiceNotes.keys).union(base.voiceNotes.keys) where voiceNotes[id] != base.voiceNotes[id] {
            result.voiceNotes[id] = voiceNotes[id]
        }
        result.stepper.step = stepper.step
        result.stepper.reviewing = stepper.reviewing
        return result
    }

    package func refreshed(from kept: QuestionFormDraft?) -> QuestionFormDraft {
        guard var result = kept else { return self }
        result.stepper.step = stepper.step
        result.stepper.reviewing = stepper.reviewing
        return result
    }
}

package struct QuestionDrafts {
    private struct Key: Hashable { let taskID: UUID; let inputID: UUID }
    private var kept: [Key: QuestionFormDraft] = [:]
    package init() {}

    package func draft(taskID: UUID, inputID: UUID) -> QuestionFormDraft? { kept[Key(taskID: taskID, inputID: inputID)] }

    package mutating func keep(_ draft: QuestionFormDraft, taskID: UUID, inputID: UUID) {
        kept[Key(taskID: taskID, inputID: inputID)] = draft
    }

    package mutating func drop(taskID: UUID, inputID: UUID) { kept[Key(taskID: taskID, inputID: inputID)] = nil }

    package mutating func removeAll() { kept = [:] }

    package mutating func prune(_ tasks: [TaskRecord], sending: UUID?) {
        guard !kept.isEmpty else { return }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        kept = kept.filter { key, _ in
            guard key.taskID != sending, let task = byID[key.taskID] else { return true }
            return !task.status.isTerminal && task.pendingInput?.id == key.inputID
        }
    }
}
