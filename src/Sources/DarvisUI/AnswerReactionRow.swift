import SwiftUI
import DarvisCore

@MainActor @Observable public final class AnswerReactionBook {
    public static let shared = AnswerReactionBook()
    public static let notApprovedLine = "👍 표시만 · 승인 없음 · 보낸 말 없음"

    public private(set) var marks: [UUID: AnswerReaction] = [:]
    public private(set) var notes: [UUID: String] = [:]
    private var thumbLines: [UUID: String] = [:]

    public init() {}

    public struct Context {
        public var tasks: @MainActor () -> [TaskRecord]
        public var composer: @MainActor (UUID) -> AnswerComposerState
        public var now: () -> Date
        public var send: @MainActor (TaskRecord, String) -> Void

        public init(tasks: @escaping @MainActor () -> [TaskRecord], composer: @escaping @MainActor (UUID) -> AnswerComposerState,
                    now: @escaping () -> Date, send: @escaping @MainActor (TaskRecord, String) -> Void) {
            self.tasks = tasks; self.composer = composer; self.now = now; self.send = send
        }

        public static func live(_ model: DarvisViewModel) -> Context {
            Context(tasks: { model.tasks },
                    composer: { id in
                        AnswerComposerState(draft: model.draft, attachmentCount: model.pendingAttachmentCount, isBusy: model.isBusy,
                                            sheetOpen: model.showCodexPrompt || model.showWorkPlan,
                                            canSend: model.canChangeFollowUpTarget && model.reachesMac && !model.isListening,
                                            followUpUnavailableReason: model.followUpUnavailableReason(id))
                    },
                    now: Date.init,
                    send: { model.sendFollowUp(task: $0, text: $1) })
        }
    }

    public enum Outcome: Equatable {
        case marked, unmarked, sent(AnswerOfferKind), refused(AnswerGoRefusal)
    }

    @discardableResult
    public func tap(_ reaction: AnswerReaction, on taskID: UUID, context: Context) -> Outcome {
        if marks[taskID] == reaction {
            marks[taskID] = nil; notes[taskID] = nil
            return .unmarked
        }
        marks[taskID] = reaction
        notes[taskID] = nil
        guard reaction == .thumbsUp else { return .marked }
        if let line = thumbLines[taskID] { notes[taskID] = line; return .refused(.alreadyTried) }
        let tasks = context.tasks()
        switch AnswerGoRule.decide(taskID: taskID, tasks: tasks, now: context.now(), composer: context.composer(taskID)) {
        case .go(let kind):
            guard let record = tasks.first(where: { $0.id == taskID }) else { return .refused(.missingTask) }
            thumbLines[taskID] = kind.sentLine
            notes[taskID] = kind.sentLine
            context.send(record, kind.goText)
            return .sent(kind)
        case .refuse(let reason):
            thumbLines[taskID] = Self.notApprovedLine
            notes[taskID] = Self.notApprovedLine
            return .refused(reason)
        }
    }
}

struct AnswerReactionRow: View {
    var model: DarvisViewModel
    var task: TaskRecord
    var allowsInteraction: Bool
    var book: AnswerReactionBook = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                ForEach(AnswerReaction.allCases) { reaction in
                    let marked = book.marks[task.id] == reaction
                    Button {
                        book.tap(reaction, on: task.id, context: .live(model))
                    } label: {
                        Text(verbatim: reaction.rawValue)
                            .font(.callout)
                            .frame(minWidth: 30, minHeight: 26)
                            .background(Capsule().fill(marked ? Color.accentColor.opacity(0.18) : Color.clear))
                            .overlay(Capsule().strokeBorder(marked ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!allowsInteraction)
                    .accessibilityLabel(reaction.spokenName)
                    .accessibilityAddTraits(marked ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            if let note = book.notes[task.id] {
                Text(verbatim: note)
                    .font(.caption)
                    .foregroundStyle(.darvisSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
