import SwiftUI
import DarvisUI

extension DarvisSettingsView {
    @ViewBuilder var updateSettings: some View {
        let updater = AppUpdater.shared
        Section {
            Toggle(SettingsRowTitle.autoUpdate, isOn: Binding(get: { updater.automaticallyChecks },
                                                             set: { updater.automaticallyChecks = $0 }))
            LabeledContent("마지막 확인", value: updater.lastCheck?.formatted(date: .abbreviated, time: .shortened) ?? "없음")
            if let version = updater.availableVersion {
                LabeledContent("새 버전", value: version)
            }
            Button(updater.checking ? "확인하는 중" : "지금 확인") { updater.checkNow() }
                .disabled(updater.blocked != nil || !updater.canCheck)
        } header: {
            Text("업데이트")
        } footer: {
            if let blocked = updater.blocked {
                Text(Self.updateBlockedHint(blocked)).foregroundStyle(.darvisSecondary)
            }
        }
    }

    static func updateBlockedHint(_ blocked: AppUpdater.Blocked) -> String {
        switch blocked {
        case .noSigningKey: "업데이트 서명 키 없음 · 지금 확인 꺼짐"
        case .guestBuild: "이 빌드는 자동 업데이트 없음"
        case .noFeed: "업데이트 주소 없음 · 개발 빌드"
        }
    }
}
