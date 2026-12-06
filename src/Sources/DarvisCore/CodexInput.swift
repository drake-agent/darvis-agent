import Foundation

public struct CodexInputOption: Codable, Sendable, Equatable {
    public var label: String
    public var description: String
    public init(label: String, description: String) { self.label = label; self.description = description }
}

public struct CodexInputQuestion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var header: String
    public var question: String
    public var options: [CodexInputOption]
    public var allowsFreeText: Bool
    public init(id: String, header: String, question: String, options: [CodexInputOption], allowsFreeText: Bool) {
        self.id = id; self.header = header; self.question = question
        self.options = options; self.allowsFreeText = allowsFreeText
    }
}

public struct CodexInputRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var questions: [CodexInputQuestion]
    public var isBlocking: Bool
    public var expiresAt: Date
    public init(id: UUID = UUID(), questions: [CodexInputQuestion], isBlocking: Bool, expiresAt: Date = Date().addingTimeInterval(1800)) {
        self.id = id; self.questions = questions; self.isBlocking = isBlocking; self.expiresAt = expiresAt
    }
    public func validate() throws {
        guard (1...3).contains(questions.count), Set(questions.map(\.id)).count == questions.count,
              expiresAt.timeIntervalSince1970.isFinite else { throw DarvisError.invalidRequest }
        for question in questions {
            guard !question.id.isEmpty, question.id.utf8.count <= 128,
                  question.header.utf8.count <= 256, !question.question.isEmpty, question.question.utf8.count <= 8000,
                  question.options.count <= 8, question.allowsFreeText || !question.options.isEmpty,
                  Set(question.options.map(\.label)).count == question.options.count else { throw DarvisError.invalidRequest }
            for option in question.options {
                guard !option.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      option.label.utf8.count <= 256, option.description.utf8.count <= 2000 else { throw DarvisError.invalidRequest }
            }
        }
    }
    public func validate(answers: [String: String]) throws {
        try validate()
        guard Set(answers.keys) == Set(questions.map(\.id)) else {
            throw DarvisError.unsupported("모든 질문에 답 필요")
        }
        for question in questions {
            guard let answer = answers[question.id], !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  answer.utf8.count <= 8000 else { throw DarvisError.unsupported("답 필요 · 답마다 8,000바이트까지") }
            guard question.allowsFreeText || question.options.contains(where: { $0.label == answer }) else {
                throw DarvisError.unsupported("선택지에 없는 답")
            }
        }
    }
}

public struct CodexInputSubmission: Codable, Sendable, Equatable {
    public var requestID: UUID
    public var inputID: UUID
    public var answers: [String: String]
    public init(requestID: UUID = UUID(), inputID: UUID, answers: [String: String]) {
        self.requestID = requestID; self.inputID = inputID; self.answers = answers
    }
}

public struct CodexInputExchange: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID { submission.requestID }
    public var question: CodexInputRequest
    public var submission: CodexInputSubmission
    public var sentAt: Date?
    public var lapsed: Bool?
    public init(question: CodexInputRequest, submission: CodexInputSubmission, sentAt: Date? = nil) {
        self.question = question; self.submission = submission; self.sentAt = sentAt
    }
}
