import Foundation
import OSLog
import DarvisCore

extension DarvisViewModel {
    package func storedWakeMAC(for endpoint: PairingEndpoint) -> String? {
        UserDefaults.standard.string(forKey: Self.wakeMACKey(endpoint))
    }

    package nonisolated static func wakeMACKey(_ endpoint: PairingEndpoint) -> String {
        "darvis.phone.wakeMAC.\(endpoint.identity.uuidString)"
    }

    public func openMemos() {
        if showWorkPlan { guard !isSendingWorkPlan else { return }; closeWorkPlan() }
        showSettings = false
        showMemos = true
    }

    public func openSettings(page: SettingsPage? = nil) {
        if showWorkPlan { guard !isSendingWorkPlan else { return }; closeWorkPlan() }
        requestedSettingsPage = page?.rawValue
        showMemos = false
        showSettings = true
    }
}
