import AppKit
import DarvisCore
import DarvisHost

@MainActor final class AutoContinueTicker {
    static let shared = AutoContinueTicker()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start(_ client: HostClient) {
        guard timer == nil else { return }
        let pass: @Sendable () -> Void = { Task { await client.autoContinuePass(now: Date(), usage: UsageBoard.shared.snapshot) } }
        pass()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in pass() }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            pass()
        })
    }
}
