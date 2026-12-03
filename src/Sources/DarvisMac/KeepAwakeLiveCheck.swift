import Foundation
import DarvisCore

@MainActor
func checkKeepAwakeLive(to dir: URL) async -> Int32 {
    let name = KeepAwake.assertionName
    let pid = ProcessInfo.processInfo.processIdentifier
    let controller = KeepAwakeController(assertion: IOKitPowerAssertion(), readUpdate: { nil }, drainExists: { false }, showWarning: { _ in })
    defer { controller.stop() }

    let pmsetLimit: TimeInterval = 10
    func pmset() async -> String? {
        var command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["-g", "assertions"],
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        command.discardsStderr = true
        let result = await ChildProcess.executeLocal(command, timeout: pmsetLimit)
        return result.status == 0 ? result.output : nil
    }
    func ours(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains {
            $0.contains("PreventUserIdleSystemSleep") && $0.contains(name) && $0.contains("pid \(pid)(")
        }
    }
    func snapshot(_ step: String, held: Bool) async -> Bool {
        var text = ""
        for _ in 0..<15 {
            guard let read = await pmset() else { return false }
            text = read
            if held ? ours(text) : !text.contains(name) { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        do { try Data(text.utf8).write(to: dir.appendingPathComponent("pmset-\(step).txt")) } catch { return false }
        return held ? ours(text) : !text.contains(name)
    }
    func fail(_ step: String) -> Int32 { print("DARVIS_KEEP_AWAKE_LIVE_FAILED \(step)"); return 1 }

    do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch { return fail("dir") }
    controller.update(activeCount: 1, enabled: true)
    guard controller.isHolding, await snapshot("held", held: true) else { return fail("held") }
    controller.update(activeCount: 0, enabled: true)
    guard !controller.isHolding, await snapshot("released", held: false) else { return fail("released") }
    controller.update(activeCount: 1, enabled: true)
    controller.update(activeCount: 2, enabled: false)
    guard !controller.isHolding, await snapshot("disabled", held: false) else { return fail("disabled") }
    controller.update(activeCount: 1, enabled: true)
    controller.stop()
    guard !controller.isHolding, await snapshot("stopped", held: false) else { return fail("stopped") }
    print("DARVIS_KEEP_AWAKE_LIVE_OK")
    return 0
}
