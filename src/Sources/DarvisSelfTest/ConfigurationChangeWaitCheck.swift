import Foundation
import DarvisUI

@MainActor
func configurationChangeWaitCheck() async throws {
    var failures: [String] = []
    func row(_ ok: Bool, _ what: String) {
        print("\(ok ? "PASS" : "FAIL"): ConfigurationChangeWait \(what)")
        if !ok { failures.append(what) }
    }

    let selfPosted = ConfigurationChangeWait()
    var selfPostedVerdicts: [ConfigurationChangeWait.Verdict] = []
    let arrivalA = selfPosted.changed(startedAt: Date().addingTimeInterval(-0.3), isRunning: { true }) { selfPostedVerdicts.append($0) }

    let airpods = ConfigurationChangeWait()
    let started = Date().addingTimeInterval(-0.3)
    var airpodsRestarts: [Date] = []
    let first = airpods.changed(startedAt: started, isRunning: { false }) { if $0 == .restart { airpodsRestarts.append(Date()) } }

    let closing = ConfigurationChangeWait()
    var closingVerdicts: [ConfigurationChangeWait.Verdict] = []
    closing.changed(startedAt: Date().addingTimeInterval(-0.3), isRunning: { false }) { closingVerdicts.append($0) }
    let waited = closing.pending != nil
    closing.cancel()

    try await Task.sleep(for: .seconds(0.2))
    let second = airpods.changed(startedAt: started, isRunning: { false }) { if $0 == .restart { airpodsRestarts.append(Date()) } }
    row(first == .deferred && second == .joined, "(b) a second change during the wait joins the first (\(first), \(second))")
    try await Task.sleep(for: .seconds(0.3))
    row(airpodsRestarts.isEmpty && airpods.pending != nil, "(b) no restart before the warm-up ends")

    let midCall = ConfigurationChangeWait()
    var midCallVerdicts: [ConfigurationChangeWait.Verdict] = []
    let arrivalC = midCall.changed(startedAt: Date().addingTimeInterval(-1.5), isRunning: { true }) { midCallVerdicts.append($0) }
    row(arrivalC == .restartNow && midCallVerdicts == [.restart] && midCall.pending == nil, "(c) a change after the warm-up restarts at once")

    let gap = ConfigurationChangeWait()
    let gapStarted = Date().addingTimeInterval(-0.95)
    var gapRestarts = 0
    gap.changed(startedAt: gapStarted, isRunning: { false }) { if $0 == .restart { gapRestarts += 1 } }
    try await Task.sleep(for: .seconds(0.1))
    gap.changed(startedAt: gapStarted, isRunning: { false }) { if $0 == .restart { gapRestarts += 1 } }

    try await Task.sleep(for: .seconds(0.7))
    row(arrivalA == .deferred && selfPostedVerdicts == [.ignoredStillRunning] && selfPosted.pending == nil,
        "(a) a warm-up change with the engine still running restarts nothing (\(selfPostedVerdicts))")
    let atB = airpodsRestarts.first.map { $0.timeIntervalSince(started) } ?? -1
    row(airpodsRestarts.count == 1 && atB >= 1.0 && airpods.pending == nil,
        "(b) exactly one restart, at warm-up end + 0.1 s (\(airpodsRestarts.count) at \(String(format: "%.2f", atB)) s)")
    row(waited && closingVerdicts.isEmpty && closing.pending == nil, "(d) a cancelled wait restarts nothing")
    row(gapRestarts == 1 && gap.pending == nil, "a change after the warm-up while a wait is pending restarts once (\(gapRestarts))")

    if !failures.isEmpty { throw CheckError.failed("ConfigurationChangeWait: " + failures.joined(separator: "; ")) }
    print("CONFIG_CHANGE_WAIT_OK")
}
