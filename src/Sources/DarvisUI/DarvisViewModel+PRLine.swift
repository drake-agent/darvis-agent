import Foundation
import SwiftUI
import DarvisCore

public struct PRLineOffer: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let line: PRLineNote.Line
    public let words: String
    public let note: String
    public let askText: String
    public let attachments: [PointingAttachment]
    public var working = false
    public var problem: String?
    public var commentLocked = false

    public init(id: UUID = UUID(), line: PRLineNote.Line, words: String, askText: String, attachments: [PointingAttachment]) {
        self.id = id; self.line = line; self.words = words; self.note = PRLineNote.note(line, words: words)
        self.askText = askText; self.attachments = attachments
    }
}

extension DarvisViewModel {
    static let prLineSent = "에이전트에게 보냄"
    static let prLineQueued = "끝나고 하기로 보냄"
    static let prLineCommented = "PR 코멘트 남김"
    static let prLineLeftInComposer = "말은 입력창에 남김"

    package func offerPRLine(_ outcome: PointingOutcome, words transcript: String) -> Bool {
        switch outcome.prLine {
        case nil:
            return false
        case .unresolved(_, let reason)?:
            draft = draft.isEmpty ? outcome.text : draft + " " + outcome.text
            pendingAttachments = outcome.attachments
            errorMessage = "\(reason) · \(Self.prLineLeftInComposer)"
            return true
        case .line(let line)?:
            guard let words = PRLineNote.words(transcript) else { return false }
            prLineOffer = PRLineOffer(line: line, words: words, askText: outcome.text, attachments: outcome.attachments)
            if let notice = outcome.notice { showPointingNotice(notice) }
            onPRLineOffer()
            return true
        }
    }

    public func prLineDestination(_ offer: PRLineOffer) -> PRLineNote.Route { prLineRoute(offer.line.target) }

    public func prLineWorker(_ route: PRLineNote.Route) -> TaskRecord? {
        guard case .worker(let id, _) = route else { return nil }
        return tasks.first { $0.id == id }
    }

    private func currentPRLine(_ id: UUID) -> PRLineOffer? {
        guard let offer = prLineOffer, offer.id == id else { return nil }
        return offer
    }

    public func sendPRLine(_ id: UUID) {
        guard var offer = currentPRLine(id), !offer.working else { return }
        let route = prLineDestination(offer)
        guard case .worker(_, let afterDone) = route, let task = prLineWorker(route) else {
            offer.problem = PRLineNote.noWorker
            prLineOffer = offer
            return
        }
        offer.working = true; offer.problem = nil
        prLineOffer = offer
        steer(task: task, text: offer.note, afterDone: afterDone) { [weak self] ok in
            guard let self, self.prLineOffer?.id == id else { return }
            if ok {
                self.prLineOffer = nil
                self.showPointingNotice("\(afterDone ? Self.prLineQueued : Self.prLineSent) · \(offer.line.path):\(offer.line.line)")
            } else {
                self.prLineOffer?.working = false
                self.prLineOffer?.problem = self.errorMessage ?? PRLineNote.notSent
            }
        }
    }

    public func commentPRLine(_ id: UUID) {
        guard var offer = currentPRLine(id), !offer.working, !offer.commentLocked, let post = postPRLineComment else { return }
        guard PRLineNote.commentable(offer.words) else {
            offer.problem = PRLineNote.secretRefused
            prLineOffer = offer
            return
        }
        offer.working = true; offer.problem = nil
        prLineOffer = offer
        Task { [weak self] in
            let failure = await post(offer.line, offer.words)
            guard let self, self.prLineOffer?.id == id else { return }
            if let failure {
                self.prLineOffer?.working = false
                self.prLineOffer?.problem = failure
                if failure == PRLineNote.postUnknown { self.prLineOffer?.commentLocked = true }
            } else {
                self.prLineOffer = nil
                self.showPointingNotice("\(Self.prLineCommented) · \(offer.line.path):\(offer.line.line)")
            }
        }
    }

    public func askPRLine(_ id: UUID) {
        guard let offer = currentPRLine(id), !offer.working else { return }
        prLineOffer = nil
        draft = draft.isEmpty ? offer.askText : draft + " " + offer.askText
        pendingAttachments = offer.attachments
        send(timingID: UUID(), usesVoice: true)
    }

    public func dismissPRLine(_ id: UUID) {
        guard currentPRLine(id) != nil else { return }
        prLineOffer = nil
    }

    package func previewPRLine(_ offer: PRLineOffer?) { prLineOffer = offer }
}
