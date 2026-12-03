import Foundation
import Observation
import Sparkle
import DarvisCore

@MainActor @Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    static let shared = AppUpdater()

    enum Blocked: Equatable {
        case noSigningKey
        case guestBuild
        case noFeed
    }

    private(set) var blocked: Blocked?
    private(set) var canCheck = false
    private(set) var lastCheck: Date?
    private(set) var availableVersion: String?
    private(set) var checking = false

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

    static let automaticChecksKey = "SUEnableAutomaticChecks"
    static let placeholderKeyPrefix = "PLACEHOLDER"

    var automaticallyChecks: Bool {
        get {
            access(keyPath: \.automaticallyChecks)
            if let updater = controller?.updater { return updater.automaticallyChecksForUpdates }
            return UserDefaults.standard.object(forKey: Self.automaticChecksKey) as? Bool
                ?? (Bundle.main.object(forInfoDictionaryKey: Self.automaticChecksKey) as? Bool ?? true)
        }
        set {
            withMutation(keyPath: \.automaticallyChecks) {
                if let updater = controller?.updater {
                    updater.automaticallyChecksForUpdates = newValue
                } else {
                    UserDefaults.standard.set(newValue, forKey: Self.automaticChecksKey)
                }
            }
        }
    }

    static func blocker(info: [String: Any]?, guest: Bool) -> Blocked? {
        if guest { return .guestBuild }
        guard let feed = info?["SUFeedURL"] as? String, URL(string: feed)?.scheme == "https" else { return .noFeed }
        guard let key = info?["SUPublicEDKey"] as? String, !key.isEmpty, !key.hasPrefix(placeholderKeyPrefix) else {
            return .noSigningKey
        }
        return nil
    }

    func start() {
        guard controller == nil else { return }
        blocked = Self.blocker(info: Bundle.main.infoDictionary, guest: DarvisProfile.isGuest)
        guard blocked == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do {
            try controller.updater.start()
        } catch {
            NSLog("Darvis update: Sparkle did not start: %@", error.localizedDescription)
            blocked = .noSigningKey
            return
        }
        self.controller = controller
        lastCheck = controller.updater.lastUpdateCheckDate
        canCheck = controller.updater.canCheckForUpdates
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] updater, _ in
            MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
        }
    }

    func checkNow() {
        guard let controller, canCheck else { return }
        checking = true
        controller.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        availableVersion = item.displayVersionString
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        availableVersion = nil
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        lastCheck = updater.lastUpdateCheckDate
        checking = false
    }
}
