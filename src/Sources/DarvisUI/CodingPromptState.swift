import Foundation
import DarvisCore

enum CodingPromptState {
    struct Draft {
        let request: TaskRequest
        let prepared: CodexPromptDraft
        let preparationID: UUID?
        var speaksReply: Bool
        var mode: AgentMode { request.agentMode.flatMap(AgentMode.init(rawValue:)) ?? .build }
    }

    case idle
    case preparing(TaskRequest, speaksReply: Bool)
    case ready(Draft)
    case sending(Draft)

    var draft: Draft? {
        switch self {
        case .idle, .preparing: nil
        case .ready(let draft), .sending(let draft): draft
        }
    }

    var request: TaskRequest? {
        if case .preparing(let request, _) = self { return request }
        return draft?.request
    }

    var preparationID: UUID? {
        if case .preparing(let request, _) = self { return request.requestID }
        return draft?.preparationID
    }

    mutating func silenceReply() {
        switch self {
        case .idle: break
        case .preparing(let request, _): self = .preparing(request, speaksReply: false)
        case .ready(var draft):
            draft.speaksReply = false
            self = .ready(draft)
        case .sending(var draft):
            draft.speaksReply = false
            self = .sending(draft)
        }
    }
}
