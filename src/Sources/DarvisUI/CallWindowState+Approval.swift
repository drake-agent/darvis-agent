#if os(macOS)
import Foundation
import DarvisCore

extension CallWindowState {
    package nonisolated static func shownApproval(tasks: [TaskRecord], since: Date, lite: Bool, liteCard: CallLiteCard,
                                                  layout: CallLayout, visible: Bool,
                                                  ladder: CallLiteLadder.Step = .notch,
                                                  detail: CanvasDetailTarget? = nil) -> ShownApproval? {
        guard visible else { return nil }
        if layout == .canvas, !lite || ladder != .notch, let detail, let asking = CallCanvasAsk.record(for: detail, tasks: tasks) {
            return ShownApproval(pendingOf: asking)
        }
        if lite, ladder != .notch {
            if layout == .column {
                return CallWorkPanel.turn(in: tasks, since: since, screenFirst: true).flatMap(ShownApproval.init(pendingOf:))
            }
            guard layout == .canvas else { return nil }
            let waiting = tasks.filter { $0.kind == .conversation && $0.createdAt >= since && $0.status == .awaitingApproval
                && $0.pendingApproval != nil }
            guard waiting.count == 1, let task = waiting.first else { return nil }
            return ShownApproval(pendingOf: task)
        }
        if lite {
            if liteCard == .answer { return CallLiteAnswer.shownApproval(tasks: tasks, since: since) }
            guard liteCard == .transcript else { return nil }
            let waiting = tasks.filter { $0.kind == .conversation && $0.createdAt >= since && $0.status == .awaitingApproval
                && $0.pendingApproval != nil }
            guard waiting.count == 1, let task = waiting.first else { return nil }
            return ShownApproval(pendingOf: task)
        }
        guard layout == .work || layout == .column || layout == .canvas,
              let task = CallWorkPanel.turn(in: tasks, since: since) else { return nil }
        return ShownApproval(pendingOf: task)
    }
}
#endif
