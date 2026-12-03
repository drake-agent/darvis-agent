import Foundation
import AppKit

public struct OnePasswordBroker: Sendable {
    public enum Outcome: Sendable, Equatable { case filled, timedOut, pageChanged, stopped }

    public let isInstalled: @Sendable () -> Bool
    public let bringChromeForward: @Sendable () async -> Void
    public let pollInterval: Duration
    public let timeout: Duration

    public init(isInstalled: @escaping @Sendable () -> Bool, bringChromeForward: @escaping @Sendable () async -> Void,
                pollInterval: Duration = .seconds(1), timeout: Duration = .seconds(120)) {
        self.isInstalled = isInstalled; self.bringChromeForward = bringChromeForward
        self.pollInterval = pollInterval; self.timeout = timeout
    }

    public static let system = OnePasswordBroker(
        isInstalled: {
            ["com.1password.1password", "com.agilebits.onepassword7"].contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        },
        bringChromeForward: {
            await MainActor.run { _ = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first?.activate() }
        })

    func run(focus: @Sendable () async -> Bool, passwordChanged: @Sendable () async -> Bool?) async -> Outcome {
        await bringChromeForward()
        guard !Task.isCancelled else { return .stopped }
        guard await focus() else { return Task.isCancelled ? .stopped : .pageChanged }
        let clock = ContinuousClock(), deadline = clock.now + timeout
        while clock.now < deadline {
            do { try await Task.sleep(for: pollInterval) } catch { return .stopped }
            switch await passwordChanged() {
            case true?: return .filled
            case nil: return Task.isCancelled ? .stopped : .pageChanged
            default: continue
            }
        }
        return .timedOut
    }
}
