import SwiftUI
import DarvisCore
import DarvisUI

extension NotchPanelController {
    func toggleOverview() {
        guard isExpanded else { return }
        if !showsOverview {
            model?.showSettings = false
            model?.showMemos = false
            model?.closeWorkPlan()
        }
        showsOverview.toggle()
        refreshContentSize()
    }

    func swallowQuietFanIn(_ group: CodingFanIn.Group, hasMore: Bool, tasks: [TaskRecord], after single: Bool) -> Bool {
        guard ResultCard.mode == .look, !CodingFanIn.needsLook(group) else { return false }
        fanInHandled.insert(group.turn)
        onFanInShown?(group.turn)
        if hasMore { syncFanInSummary(tasks, after: single) }
        else { syncCompareSummary(tasks, after: single) }
        return true
    }
}

struct NotchOverviewPage: View {
    var model: DarvisViewModel
    var controller: NotchPanelController

    var body: some View {
        NotchOverviewView(
            model: model,
            inbox: AgentInboxModel.shared,
            dasks: LaunchMode.isPlain ? DasksTurnsModel.shared : nil,
            goals: LaunchMode.isPlain ? GoalCenter.shared.waitingGoals : [],
            onSelectTask: { id in
                controller.showsOverview = false
                controller.selectedTaskID = id
                controller.refreshContentSize()
            },
            onOpenDasks: { id in
                controller.showsOverview = false
                controller.onOpenDasks?(id)
            },
            onOpenGoal: { id in
                controller.showsOverview = false
                controller.onOpenGoals?(id)
            },
            onOpenSession: { session in
                AgentInboxModel.shared.open?(session)
            },
            onNewChat: {
                controller.showsOverview = false
                controller.openConversation()
            },
            onDismiss: {
                controller.showsOverview = false
                controller.refreshContentSize()
            }
        )
    }
}

struct ResultCardSync: ViewModifier {
    var model: DarvisViewModel
    var controller: NotchPanelController
    private var agentStatusKey: [String] {
        model.tasks.filter { $0.kind.isCodingAgent }.map {
            "\($0.id.uuidString)|\($0.status.rawValue)|\($0.crossReview?.state.rawValue ?? "")|\($0.fanIn == nil ? 0 : $0.fanIn?.shownAt == nil ? 1 : 2)|\($0.compareOutcome == nil ? 0 : $0.compareOutcome?.shownAt == nil ? 1 : 2)|\($0.attention?.kind.rawValue ?? "")|\($0.attention?.answer?.rawValue ?? "")"
        }
    }
    func body(content: Content) -> some View {
        content
            .onAppear { controller.syncResultCard() }
            .onChange(of: agentStatusKey) { _, _ in controller.syncResultCard() }
            .onChange(of: controller.isExpanded) { _, open in if !open { controller.showWaitingSpot(); controller.syncFanInSummary(model.tasks) } }
            .onChange(of: controller.isVisible) { _, visible in if !visible { controller.showWaitingSpot(); controller.syncFanInSummary(model.tasks) } }
    }
}
