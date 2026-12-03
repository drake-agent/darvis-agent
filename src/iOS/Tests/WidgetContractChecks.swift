import Foundation

@main
enum WidgetContractChecks {
    static func main() throws {
        let id = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
        for destination in [WidgetRoute.Destination.open, .compose] {
            for computer in [nil, id] {
                let route = WidgetRoute(destination: destination, computerID: computer)
                precondition(WidgetRoute(url: route.url) == route)
            }
        }
        for invalid in [
            "https://widget/open", "darvis://elsewhere/open", "darvis://widget/send",
            "darvis://widget/compose?computer=invalid", "darvis://widget/open?text=send",
            "darvis://widget/open?computer=\(id)&computer=\(id)",
            "darvis://widget/open#send", "darvis://user@widget/open", "darvis://widget:80/open",
            "darvis://widget/open/extra", "darvis://widget/compose?computer="
        ] {
            precondition(WidgetRoute(url: URL(string: invalid)!) == nil, invalid)
        }
        var snapshot = WidgetSnapshot(computerID: id, computerName: "Test Mac",
                                      taskTitle: "예시 작업", taskStatus: "awaitingApproval",
                                      lastSyncedAt: now, connectionAvailable: true)
        precondition(snapshot.statusLabel(at: now) == "허용 기다리는 중")
        precondition(snapshot.statusLabel(at: now.addingTimeInterval(899)) == "허용 기다리는 중")
        precondition(snapshot.statusLabel(at: now.addingTimeInterval(900)) == "앱에서 상태 확인")
        precondition(WidgetSnapshot.empty.statusLabel(at: now) == "Mac 연결 필요")
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: encoded)
        precondition(decoded == snapshot)
        let keys = Set((try JSONSerialization.jsonObject(with: encoded) as! [String: Any]).keys)
        precondition(keys == ["version", "computerID", "computerName", "taskTitle", "taskStatus",
                              "lastSyncedAt", "connectionAvailable"])
        for (percent, resetIn) in [(82.0, 3 * 3600.0), (100.0, 2 * 86_400.0), (95.0, 125.0)] {
            let window = UsageWindow(id: "codex.primary", minutes: 10_080, usedPercent: percent, resetsAt: now.addingTimeInterval(resetIn))
            let alert = UsageGauge.alert(PlanUsageSnapshot(readings: [UsageReading(agent: .codex, windows: [window], readAt: now)]), now: now)!
            var limited = snapshot
            limited.usageAgent = alert.agent.title; limited.usagePercent = Int(percent); limited.usageResetsAt = window.resetsAt; limited.usageReadAt = now
            precondition(limited.usageLine(at: now) == alert.line, "\(String(describing: limited.usageLine(at: now))) vs \(alert.line)")
            precondition(limited.usageLine(at: now.addingTimeInterval(31 * 60)) == nil)
            precondition(limited.usageLine(at: now.addingTimeInterval(resetIn)) == nil)
            let round = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(limited))
            precondition(round == limited)
            precondition(limited.usageLineEnds(after: now) == [now.addingTimeInterval(min(resetIn, 30 * 60 + 1)), now.addingTimeInterval(max(resetIn, 30 * 60 + 1))])
        }
        precondition(snapshot.usageLine(at: now) == nil)
        precondition(snapshot.dasksSummaryLine(at: now) == nil)
        precondition(snapshot.dasksQuotaDisplayLine(at: now) == nil)
        var withDasks = snapshot
        withDasks.dasksTurnCount = 2; withDasks.dasksTurnsReadAt = now
        withDasks.dasksDoingCount = 1; withDasks.dasksDoingReadAt = now
        withDasks.dasksQuotaLine = "Claude Main 42%"; withDasks.dasksQuotaReadAt = now
        precondition(withDasks.dasksSummaryLine(at: now) == "내 차례 2 · 진행 1")
        precondition(withDasks.dasksQuotaDisplayLine(at: now) == "Claude Main 42%")
        precondition(withDasks.dasksSummaryLine(at: now.addingTimeInterval(31 * 60)) == nil)
        precondition(withDasks.dasksQuotaDisplayLine(at: now.addingTimeInterval(31 * 60)) == nil)
        precondition(withDasks.dasksLineEnds(after: now) == [now.addingTimeInterval(30 * 60 + 1)])
        var mixed = withDasks
        mixed.dasksTurnsReadAt = now.addingTimeInterval(-60 * 60)
        mixed.dasksQuotaReadAt = now.addingTimeInterval(-60 * 60)
        precondition(mixed.dasksSummaryLine(at: now) == "진행 1")
        precondition(mixed.dasksQuotaDisplayLine(at: now) == nil)
        let dasksRound = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(withDasks))
        precondition(dasksRound == withDasks)
        var onlyDoing = snapshot
        onlyDoing.dasksTurnCount = 0; onlyDoing.dasksDoingCount = 3; onlyDoing.dasksDoingReadAt = now
        precondition(onlyDoing.dasksSummaryLine(at: now) == "진행 3")
        var heartbeat = snapshot
        heartbeat.lastSyncedAt = now.addingTimeInterval(60)
        precondition(snapshot.hasSameContent(as: heartbeat))
        heartbeat.taskStatus = "completed"
        precondition(!snapshot.hasSameContent(as: heartbeat))
        snapshot.connectionAvailable = false
        precondition(snapshot.statusLabel(at: now) == "앱에서 상태 확인")
        snapshot.connectionAvailable = true
        snapshot.lastSyncedAt = nil
        precondition(snapshot.statusLabel(at: now) == "앱에서 상태 확인")
        snapshot.lastSyncedAt = Date(timeIntervalSince1970: 0)
        precondition(snapshot.hasRealSync == false)
        precondition(snapshot.statusLabel(at: now) == "앱에서 상태 확인")
        snapshot.lastSyncedAt = now
        precondition(snapshot.hasRealSync)
        snapshot.taskStatus = nil
        precondition(snapshot.statusLabel(at: now) == "맡긴 일 없음")
        snapshot.taskStatus = "future-status"
        precondition(snapshot.statusLabel(at: now) == "앱에서 상태 확인")
        var drifted: [String] = []
        for status in TaskStatus.allCases {
            let synced = WidgetSnapshot(computerID: id, computerName: "Test Mac", taskTitle: "예시 작업",
                                        taskStatus: status.rawValue, lastSyncedAt: now, connectionAvailable: true)
            let label = synced.statusLabel(at: now)
            if label != status.title {
                drifted.append("\(status.rawValue): widget \"\(label)\" vs app \"\(status.title)\"")
            }
        }
        if !drifted.isEmpty {
            for line in drifted { print("Widget status title drifted from the app: \(line)") }
            exit(1)
        }
        print("Widget contracts passed: strict routes, stale/offline/empty states, minimal snapshot, status titles match the app.")
    }
}
