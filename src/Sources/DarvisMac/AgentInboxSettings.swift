import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

struct AgentInboxSettings: View {
    @AppStorage(AgentInboxSwitch.enabledKey) private var enabled = false
    @State private var asking = false
    @State private var failure = AgentInboxSwitch.shared.failure
    @State private var status = AgentInboxSwitch.shared.status

    var body: some View {
        Section {
            Toggle(SettingsRowTitle.agentInbox, isOn: Binding(get: { enabled }, set: { on in
                if on { asking = true } else { enabled = false; apply() }
            }))
            if enabled {
                LabeledContent("Claude Code", value: status.claude ? "연결됨" : "끊김")
                LabeledContent("Codex", value: status.codex ? "연결됨" : "끊김")
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.darvisSecondary)
            }
        } footer: {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text("켜면 Darvis 밖 Claude Code · Codex 세션 상태가 노치에")
                Text("기존 훅 유지 · 바꾸기 전 백업")
            }
            .font(.callout).foregroundStyle(.darvisSecondary)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: AgentInboxSwitch.changed)) { _ in refresh() }
        .confirmationDialog("Claude Code와 Codex 설정에 Darvis 연결을 추가할까요?", isPresented: $asking) {
            Button("추가") { enabled = true; apply() }
            Button("취소", role: .cancel) {}
        }
    }

    private func apply() {
        AgentInboxSwitch.shared.apply()
        refresh()
    }

    private func refresh() {
        failure = AgentInboxSwitch.shared.failure
        status = AgentInboxSwitch.shared.status
    }
}
