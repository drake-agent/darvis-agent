import AppKit
import ApplicationServices
import DarvisHost

@MainActor func printMoment() async {
    let probes = SystemMomentProbes.shared
    probes.start()
    let context = MomentContext(probes: probes, enabled: { true })
    var rounds: [[String: Any]] = []
    for round in 1...3 {
        let started = ContinuousClock.now
        let raw = await context.collect()
        let snapshot = MomentContext.filter(raw, now: Date(), ownBundleID: Bundle.main.bundleIdentifier, until: started + MomentContext.budget)
        let total = Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())
        rounds.append(["round": round, "elapsedMs": total, "probesMs": raw.elapsedMilliseconds, "answered": raw.answered.sorted(),
                       "sent": snapshot.map { $0.payload as Any } ?? NSNull(), "omittedWhole": snapshot == nil,
                       "ds4Line": snapshot?.plainLine ?? ""])
        try? await Task.sleep(for: .milliseconds(300))
    }
    let report: [String: Any] = [
        "setting": MomentContext.isEnabled() ? "on" : "off",
        "accessibilityTrusted": AXIsProcessTrusted(),
        "calendar": MacCalendar.statusText,
        "pasteboardAccessBehavior": NSPasteboard.general.accessBehavior.rawValue,
        "rounds": rounds,
        "selectionCheck": SystemMomentProbes.selectionDiagnosis(),
        "ambientProviders": AmbientContextReader.providerList()]
    let data = (try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    print(String(decoding: data, as: UTF8.self))
}
