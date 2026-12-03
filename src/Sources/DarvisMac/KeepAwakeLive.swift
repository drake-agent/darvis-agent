import AppKit
import IOKit.pwr_mgt
import DarvisCore
import DarvisUI

final class IOKitPowerAssertion: PowerAssertion {
    private var id: IOPMAssertionID?

    func acquire(name: String) -> Bool {
        if id != nil { return true }
        var newID = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &newID)
        guard result == kIOReturnSuccess else { return false }
        id = newID
        return true
    }

    func release() {
        guard let id else { return }
        IOPMAssertionRelease(id)
        self.id = nil
    }
}

func liveMacOSUpdate() -> String? {
    KeepAwake.macOSUpdateName(NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist") as? [String: Any])
}

func liveDrainExists() -> Bool {
    FileManager.default.fileExists(atPath: NSHomeDirectory() + "/" + KeepAwake.drainMarkerPath)
}

@MainActor
enum KeepAwakeLive {
    private static var controller: KeepAwakeController?
    private static var tick: Task<Void, Never>?
    private static var powerOffObserver: NSObjectProtocol?

    static func start(model: DarvisViewModel) {
        guard controller == nil else { return }
        let controller = KeepAwakeController(assertion: IOKitPowerAssertion(), readUpdate: liveMacOSUpdate, drainExists: liveDrainExists,
                                             showWarning: { [weak model] line in model?.showRestartWarning(line) })
        self.controller = controller
        let count = { [weak model] in activeCount(model) }
        controller.update(activeCount: count(), enabled: KeepAwake.enabled)
        tick = Task { @MainActor in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                controller.update(activeCount: count(), enabled: KeepAwake.enabled)
            }
        }
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { controller.powerOff(activeCount: count()) }
        }
    }

    static func stop() {
        tick?.cancel()
        tick = nil
        if let powerOffObserver { NSWorkspace.shared.notificationCenter.removeObserver(powerOffObserver) }
        powerOffObserver = nil
        controller?.stop()
    }

    private static func activeCount(_ model: DarvisViewModel?) -> Int {
        return KeepAwake.activeCount(tasks: model?.tasks.map(\.status) ?? [])
    }
}
