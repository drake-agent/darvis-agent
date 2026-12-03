import Foundation
import DarvisCore

public final class AgentHookRepair {
    public static let interval: TimeInterval = 30
    public static let window: TimeInterval = 3_600
    public static let limit = 3

    public enum Outcome: Equatable, Sendable {
        case fine
        case absent
        case repaired
        case refused
        case waiting
        case stopped
    }

    public struct State: Equatable, Sendable {
        public var repairs: [TimeInterval] = []
        public var refused: AgentHookInstaller.Fingerprint?
        public var stopped = false
        public init() {}
    }

    public enum Action: Equatable, Sendable { case none, install, stop }

    public static func decide(_ state: State, folder: Bool, hooked: Bool, fingerprint: AgentHookInstaller.Fingerprint,
                              now: TimeInterval) -> Action {
        guard folder, !hooked, !state.stopped else { return .none }
        if let refused = state.refused, refused == fingerprint { return .none }
        let recent = state.repairs.filter { now - $0 < window }
        return recent.count >= limit ? .stop : .install
    }

    private let installer: AgentHookInstaller
    private let clock: () -> TimeInterval
    private let isOn: () -> Bool
    public private(set) var states: [AgentHookInstaller.Agent: State] = [:]
    public private(set) var reasons: [AgentHookInstaller.Agent: String] = [:]

    public init(installer: AgentHookInstaller, clock: @escaping () -> TimeInterval = AgentHookRepair.monotonic,
                isOn: @escaping () -> Bool) {
        self.installer = installer; self.clock = clock; self.isOn = isOn
    }

    public static func monotonic() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }

    public var failure: String? {
        let lines = AgentHookInstaller.Agent.allCases.compactMap { reasons[$0] }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    @discardableResult
    public func check() -> [AgentHookInstaller.Agent: Outcome] {
        guard isOn() else { return [:] }
        let status = installer.status()
        var outcomes: [AgentHookInstaller.Agent: Outcome] = [:]
        for agent in AgentHookInstaller.Agent.allCases {
            guard isOn() else { break }
            outcomes[agent] = check(agent, hooked: status[agent])
        }
        return outcomes
    }

    private func check(_ agent: AgentHookInstaller.Agent, hooked: Bool) -> Outcome {
        var state = states[agent] ?? State()
        defer { states[agent] = state }
        let folder = installer.folderExists(agent)
        if folder, hooked {
            state.refused = nil
            if !state.stopped { reasons[agent] = nil }
            return .fine
        }
        if state.stopped { return .stopped }
        let fingerprint = installer.fingerprint(agent)
        switch Self.decide(state, folder: folder, hooked: hooked, fingerprint: fingerprint, now: clock()) {
        case .none:
            if !folder { reasons[agent] = nil; return .absent }
            return .waiting
        case .stop:
            state.stopped = true
            reasons[agent] = Self.stoppedReason(agent)
            return .stopped
        case .install:
            do {
                try installer.install(agent)
                state.repairs = state.repairs.filter { clock() - $0 < Self.window } + [clock()]
                state.refused = nil
                reasons[agent] = nil
                return .repaired
            } catch {
                state.refused = fingerprint
                let said = (error as? LocalizedError)?.errorDescription
                reasons[agent] = said.map { $0.hasPrefix(agent.name) ? $0 : "\(agent.name) · \($0)" } ?? Self.refusedReason(agent)
                return .refused
            }
        }
    }

    static func stoppedReason(_ agent: AgentHookInstaller.Agent) -> String {
        let error: DarvisError = agent == .claude
            ? DarvisError.unsupported("Claude Code 훅 계속 지워짐 · 자동 복구 멈춤")
            : DarvisError.unsupported("Codex 훅 계속 지워짐 · 자동 복구 멈춤")
        return error.errorDescription ?? agent.name
    }

    static func refusedReason(_ agent: AgentHookInstaller.Agent) -> String {
        let error: DarvisError = agent == .claude
            ? DarvisError.unsupported("Claude Code 훅 복구 실패 · 설정 파일 확인")
            : DarvisError.unsupported("Codex 훅 복구 실패 · 설정 파일 확인")
        return error.errorDescription ?? agent.name
    }
}
