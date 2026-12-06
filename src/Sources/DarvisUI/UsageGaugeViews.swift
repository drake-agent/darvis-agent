import SwiftUI
import Observation
import DarvisCore

@MainActor @Observable
public final class UsageGaugeStore {
    public static let shared = UsageGaugeStore()
    public var snapshot = PlanUsageSnapshot.empty
    public init() {}
}

public struct AgentUsageSection: View {
    @State private var store = UsageGaugeStore.shared
    @Environment(\.colorScheme) private var scheme
    private let snapshotOverride: PlanUsageSnapshot?
    private let now: Date?

    public init(snapshot: PlanUsageSnapshot? = nil, now: Date? = nil) { self.snapshotOverride = snapshot; self.now = now }

    @State private var tick = Date()

    public var body: some View {
        let snapshot = snapshotOverride ?? store.snapshot
        let now = self.now ?? tick
            Section {
                if snapshot.readings.isEmpty {
                    Text("한도 정보 없음").foregroundStyle(.secondary)
                }
                ForEach(snapshot.readings, id: \.agent) { reading in
                    ForEach(reading.windows, id: \.id) { window in
                        row(reading, window, now: now)
                    }
                }
            } header: {
                Text("사용 한도")
            } footer: {
                Text("10분마다 확인 · 80%부터 노치에 표시 · 95%면 루틴 건너뜀")
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    tick = Date()
                }
            }
    }

    private func row(_ reading: UsageReading, _ window: UsageWindow, now: Date) -> some View {
        let stale = reading.isStale(at: now)
        let reset = window.hasReset(at: now)
        let trailing = reset ? "리셋됨" : (stale ? "오래됨" : UsageGauge.usageLine(window, now: now))
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            LabeledContent {
                Text(verbatim: trailing).monospacedDigit().foregroundStyle(.secondary)
            } label: {
                Text(verbatim: reading.agent.title + " · " + window.title)
            }
            ProgressView(value: min(max(reset ? 0 : window.usedPercent, 0), 100), total: 100)
                .tint(window.usedPercent >= UsageGauge.fullAt && !reset ? DarvisTheme.attention(for: scheme) : .accentColor)
                .opacity(stale ? 0.4 : 1)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

extension DarvisViewModel {
    public func pairedUsage() async -> PlanUsageSnapshot? {
        guard let remoteClient else { return nil }
        return try? await remoteClient.usage()
    }
}
