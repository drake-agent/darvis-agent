import Foundation
import DarvisCore

package enum AgentLiveLine {
    package static let storageKey = "darvis.notch.agentLive"
    package static let setting = Setting(storageKey, default: Mode.always.rawValue)
    package static let briefWindow: TimeInterval = 6

    package enum Mode: String, CaseIterable, Sendable {
        case always
        case brief
        case bubble

        package var title: String {
            switch self {
            case .always: return "계속 넓게"
            case .brief: return "처음 몇 초만"
            case .bubble: return "방울만"
            }
        }

        package static var stored: Mode {
            Mode(rawValue: setting.value()) ?? .always
        }
    }

    package struct Line: Equatable, Sendable {
        package let taskID: UUID
        package let kind: TaskKind
        package let verb: String
        package let detail: String
        package let counts: String?
        package let added: Int?
        package let removed: Int?
        package let startedAt: Date
        package let stepID: UUID?
        package var thought: ThoughtMark?
        package var recording: Bool { thought == .recording }

        package var text: String { detail.isEmpty ? verb : "\(verb) · \(detail)" }
        package var glyph: String { kind.agentGlyph }
        package var accessibilityText: String {
            switch thought {
            case .recording?: return "생각 녹음 중 · 누르면 멈추고 정리"
            case .done?, .failed?: return "\(verb) · 누르면 메모 열기"
            case nil: break
            }
            return "\(kind.agentTitle) \(text)" + (counts.map { " \($0)" } ?? "")
        }
    }

    package static func recording(id: UUID, startedAt: Date) -> Line {
        var line = Line(taskID: id, kind: .conversation, verb: "녹음 중", detail: "", counts: nil, added: nil, removed: nil,
                        startedAt: startedAt, stepID: nil)
        line.thought = .recording
        return line
    }

    package enum ThoughtMark: Equatable, Sendable { case recording, done, failed }

    package static func thoughtNote(id: UUID, text: String, failed: Bool) -> Line {
        var line = Line(taskID: id, kind: .conversation, verb: text, detail: "", counts: nil, added: nil, removed: nil,
                        startedAt: Date(), stepID: nil)
        line.thought = failed ? .failed : .done
        return line
    }

    package static func task(in tasks: [TaskRecord]) -> TaskRecord? {
        let working = tasks.filter { $0.kind.isCodingAgent && [.queued, .running, .cancelling].contains($0.status) }
        return working.count == 1 ? working[0] : nil
    }

    package static func line(in tasks: [TaskRecord], mode: Mode, now: Date = Date()) -> Line? {
        guard mode != .bubble, let task = task(in: tasks) else { return nil }
        if mode == .brief, let first = task.steps?.first?.startedAt, now.timeIntervalSince(first) >= briefWindow { return nil }
        return line(for: task)
    }

    package static func currentStep(_ steps: [AgentStep]) -> AgentStep? {
        if let running = steps.last(where: { $0.state == .running }) { return running }
        return steps.contains(where: { $0.state != nil }) ? nil : steps.last
    }

    package static func line(for task: TaskRecord) -> Line {
        let steps = task.steps ?? []
        guard let step = currentStep(steps) else {
            let verb = steps.isEmpty ? (task.status == .queued ? "기다리는 중" : "시작하는 중") : "정리하는 중"
            return Line(taskID: task.id, kind: task.kind, verb: verb, detail: task.title, counts: nil,
                        added: nil, removed: nil, startedAt: task.createdAt, stepID: nil)
        }
        let counts = step.kind == .edit ? counts(added: step.added, removed: step.removed) : nil
        return Line(taskID: task.id, kind: task.kind, verb: verb(step.kind), detail: step.detail.isEmpty ? (step.kind == .other ? step.tool : "") : step.detail,
                    counts: counts, added: counts == nil ? nil : step.added ?? 0, removed: counts == nil ? nil : step.removed ?? 0,
                    startedAt: task.createdAt, stepID: step.id)
    }

    package static func verb(_ kind: AgentStep.Kind) -> String {
        switch kind {
        case .read: return "읽는 중"
        case .search: return "찾는 중"
        case .edit: return "고치는 중"
        case .write: return "쓰는 중"
        case .run: return "실행 중"
        case .web: return "검색 중"
        case .other: return StatusWord.working
        }
    }

    package static func counts(added: Int?, removed: Int?) -> String? {
        guard added != nil || removed != nil else { return nil }
        return "+\(added ?? 0) −\(removed ?? 0)"
    }
}
