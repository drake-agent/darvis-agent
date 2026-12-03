import Foundation

public enum PhoneHapticEvent: String, CaseIterable, Sendable {
    case send
    case listenStart, listenEnd, listenFailed
    case firstAnswer
    case attention
    case sent, sendFailed
    case selection
    case sheetOpen
    case stop
    case tap
}

@MainActor public protocol PhoneHapticSink: AnyObject {
    func play(_ event: PhoneHapticEvent)
}

@MainActor public enum PhoneHaptics {
    public static var sink: (any PhoneHapticSink)?
    package static var defaults: UserDefaults = .standard

    public static var isEnabled: Bool { defaults.object(forKey: PhonePrefs.hapticsKey) as? Bool ?? true }

    public static func play(_ event: PhoneHapticEvent) {
        guard let sink, isEnabled else { return }
        sink.play(event)
    }
}

#if os(iOS)
import UIKit

@MainActor public final class SystemPhoneHaptics: PhoneHapticSink {
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let soft = UIImpactFeedbackGenerator(style: .soft)
    private let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private let notification = UINotificationFeedbackGenerator()
    private let selection = UISelectionFeedbackGenerator()

    public init() {
        [light, medium, soft, rigid].forEach { $0.prepare() }
        notification.prepare(); selection.prepare()
    }

    public func play(_ event: PhoneHapticEvent) {
        switch event {
        case .send, .listenEnd, .sheetOpen: light.impactOccurred(); light.prepare()
        case .listenStart, .stop: medium.impactOccurred(); medium.prepare()
        case .listenFailed: rigid.impactOccurred(); rigid.prepare()
        case .firstAnswer: soft.impactOccurred(); soft.prepare()
        case .tap: light.impactOccurred(); light.prepare()
        case .attention: notification.notificationOccurred(.warning); notification.prepare()
        case .sent: notification.notificationOccurred(.success); notification.prepare()
        case .sendFailed: notification.notificationOccurred(.error); notification.prepare()
        case .selection: selection.selectionChanged(); selection.prepare()
        }
    }
}
#endif
