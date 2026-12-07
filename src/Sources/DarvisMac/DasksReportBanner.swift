import Foundation
import UserNotifications
import DarvisCore

enum DasksReportBanner {
    static func prepare() async { _ = await authorized() }

    private static func authorized() async -> Bool {
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: DasksReportBack.notificationOptions)
            status = await center.notificationSettings().authorizationStatus
        }
        return status == .authorized || status == .provisional
    }

    static func post(_ text: String, identifier: String? = nil) async {
        let center = UNUserNotificationCenter.current()
        guard await authorized() else { return }
        let parts = DasksReportBack.banner(text)
        let content = UNMutableNotificationContent()
        content.title = parts.title
        content.body = parts.body
        content.sound = .default
        content.threadIdentifier = "dasks-report"
        let requestID = identifier ?? "dasks-report-\(UUID().uuidString)"
        try? await center.add(UNNotificationRequest(identifier: requestID, content: content, trigger: nil))
    }
}
