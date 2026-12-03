import SwiftUI
import Accessibility
import DarvisCore

package typealias DarvisAnnouncementPriority = AttributeScopes.AccessibilityAttributes.AnnouncementPriorityAttribute.AnnouncementPriority

@MainActor
package enum DarvisAnnouncer {
    private static var last: (text: String, at: Date)?

    package static func announce(_ text: String, priority: DarvisAnnouncementPriority = .default) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let now = Date()
        if let last, last.text == text, now.timeIntervalSince(last.at) < 3 { return }
        last = (text, now)
        var announcement = AttributedString(text)
        announcement.accessibilitySpeechAnnouncementPriority = priority
        AccessibilityNotification.Announcement(announcement).post()
    }
}

private struct DarvisAnnouncements: ViewModifier {
    var model: DarvisViewModel
    @State private var known: [UUID: TaskStatus]?
    @State private var knownNarrations: [UUID: String]?
    @State private var startedMissions: Set<UUID> = []

    private var statuses: [UUID: TaskStatus] {
        Dictionary(model.tasks.map { ($0.id, $0.status) }, uniquingKeysWith: { _, new in new })
    }

    private var narrations: [UUID: String] {
        Dictionary(model.tasks.filter { $0.kind == .mission }.map { ($0.id, $0.mission?.narration ?? "") },
                   uniquingKeysWith: { _, new in new })
    }

    func body(content: Content) -> some View {
        content
            .onAppear { known = statuses; knownNarrations = narrations }
            .onChange(of: statuses) { _, next in
                guard let previous = known, !model.isDemo else { known = next; return }
                known = next
                for task in model.tasks {
                    let before = previous[task.id]
                    guard before != task.status else { continue }
                    if task.kind == .mission {
                        announceMission(task, before: before, firstLoad: previous.isEmpty)
                        continue
                    }
                    switch task.status {
                    case .awaitingApproval where task.pendingApproval != nil:
                        DarvisAnnouncer.announce("실행 확인이 필요해요. \(task.title)", priority: .high)
                    case .awaitingInput where task.pendingInput != nil:
                        let question = task.pendingInput?.questions.first?.question ?? task.title
                        DarvisAnnouncer.announce("질문이 도착했어요. \(question)", priority: .high)
                    case .completed where before != nil:
                        DarvisAnnouncer.announce(task.kind == .conversation ? "답변이 도착했어요" : "결과가 도착했어요. \(task.title)")
                    case .failed where before != nil:
                        DarvisAnnouncer.announce("작업이 실패했어요. \(task.title)", priority: .high)
                    default:
                        break
                    }
                }
            }
            .onChange(of: narrations) { _, next in
                guard let previous = knownNarrations, !model.isDemo else { knownNarrations = next; return }
                knownNarrations = next
                for task in model.tasks where task.kind == .mission && !task.status.isTerminal {
                    guard let before = previous[task.id], let line = next[task.id], !line.isEmpty, line != before else { continue }
                    DarvisAnnouncer.announce(line)
                }
            }
            .onChange(of: model.errorMessage) { _, error in
                if let error, !error.isEmpty { DarvisAnnouncer.announce("오류. \(error)", priority: .high) }
            }
    }

    private func announceMission(_ task: TaskRecord, before: TaskStatus?, firstLoad: Bool) {
        switch task.status {
        case .queued, .running:
            guard !startedMissions.contains(task.id),
                  before != nil || !firstLoad || model.lastSubmittedTaskID == task.id else { return }
            startedMissions.insert(task.id)
            DarvisAnnouncer.announce("임무를 시작했어요. \(task.title)")
        case .completed where before != nil:
            DarvisAnnouncer.announce("임무를 마쳤어요. \(task.mission?.rows.count ?? 0)개 찾았어요. \(task.title)")
        case .cancelled where before != nil:
            DarvisAnnouncer.announce("임무를 멈췄어요. 찾은 내용은 표에 남아 있어요.")
        case .failed where before != nil:
            DarvisAnnouncer.announce("임무를 끝내지 못했어요. 찾은 내용은 표에 남아 있어요.", priority: .high)
        default:
            break
        }
    }
}

extension View {
    package func darvisAnnouncements(model: DarvisViewModel) -> some View {
        modifier(DarvisAnnouncements(model: model))
    }
}
