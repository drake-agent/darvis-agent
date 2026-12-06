import Foundation
import AppKit
import DarvisCore

extension HostClient {
    func appendStep(_ step: AgentStep, to id: UUID, logs: Bool) {
        TraceRecorder.shared.record(.init(trace: id, kind: .agentStep, source: "host", name: step.tool,
                                          text: "\(step.kind.rawValue) \(step.detail)", call: step.callID))
        trackLive(id)
        var steps = liveSteps[id, default: []]
        steps.append(step)
        if steps.count > 30 { steps.removeFirst(steps.count - 30) }
        liveSteps[id] = steps
        if logs {
            var logged = loggedSteps[id, default: []]
            logged.append(WorkReceipt.logged(step))
            if logged.count > WorkReceipt.stepLimit { logged.removeFirst(logged.count - WorkReceipt.stepLimit) }
            loggedSteps[id] = logged
        }
        var summary = liveStepSummaries[id, default: AgentStepSummary()]
        summary.count += 1; summary.added += step.added ?? 0; summary.removed += step.removed ?? 0
        liveStepSummaries[id] = summary
    }
    private func trackLive(_ id: UUID) {
        guard !liveStepOrder.contains(id) else { return }
        liveStepOrder.append(id)
        while liveStepOrder.count > 20 {
            let old = liveStepOrder.removeFirst()
            liveSteps.removeValue(forKey: old); liveStepSummaries.removeValue(forKey: old)
            livePlans.removeValue(forKey: old); liveNarrations.removeValue(forKey: old)
        }
    }
    func setPlan(_ plan: [AgentPlanItem], for id: UUID) {
        trackLive(id)
        let merged = AgentPlan.merge(plan, previous: livePlans[id])
        guard merged != livePlans[id] else { return }
        livePlans[id] = merged
        notifyChanged()
    }
    func setNarration(_ sentence: String, for id: UUID) {
        trackLive(id)
        guard liveNarrations[id] != sentence else { return }
        liveNarrations[id] = sentence
        notifyChanged()
    }
    func finishStep(_ callID: String, failed: Bool, in id: UUID) {
        if let index = loggedSteps[id]?.lastIndex(where: { $0.callID == callID }) { loggedSteps[id]?[index].state = failed ? .failed : .done }
        guard let index = liveSteps[id]?.lastIndex(where: { $0.callID == callID }) else { return }
        liveSteps[id]?[index].state = failed ? .failed : .done
    }
    func closeSteps(_ id: UUID) {
        guard liveSteps[id] != nil else { return }
        liveSteps[id] = liveSteps[id]?.map { step in
            var step = step
            if step.state == .running { step.state = .done }
            return step
        }
        if liveStepSummaries[id]?.finishedAt == nil { liveStepSummaries[id]?.finishedAt = Date() }
    }
}
