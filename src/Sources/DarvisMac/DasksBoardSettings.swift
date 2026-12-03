import SwiftUI
import DarvisCore
import DarvisUI

struct DasksBoardSettings: View {
    let model: DasksTurnsModel
    @State private var address = ""
    @State private var passphrase = ""
    @State private var checking = false
    @State private var loggingIn = false
    @State private var addressError: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: DarvisSpace.compact.value) {
                    TextField("보드 주소", text: $address, prompt: Text("비어 있으면 꺼짐"))
                        .labelsHidden().frame(width: 200).onSubmit(saveAddress)
                    Button("저장", action: saveAddress).disabled(!addressChanged)
                }
            } label: {
                Text("보드 주소")
            }
            if let addressError {
                Text(addressError).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            if !isOn {
                LabeledContent("상태") { Text("꺼짐 · 보드 주소 없음").foregroundStyle(.secondary) }
            } else {
            LabeledContent {
                Button { Task { await check() } } label: {
                    Label(checking ? "확인 중…" : "다시 확인", systemImage: "arrow.clockwise")
                }
                .disabled(checking)
            } label: {
                Text("상태")
                Text(statusLine).foregroundStyle(model.loadError == nil ? Color.secondary : DarvisTheme.attention(for: colorScheme))
            }
            if model.needsLogin {
                LabeledContent {
                    HStack(spacing: DarvisSpace.compact.value) {
                        SecureField("보드 비밀번호", text: $passphrase).frame(maxWidth: 200).onSubmit(login)
                        Button(loggingIn ? "확인 중…" : "로그인", action: login)
                            .disabled(loggingIn || passphrase.isEmpty || addressChanged)
                    }
                } label: {
                    Text("로그인")
                    Text("카드 답하기에 필요 · 비밀번호는 이 Mac 키체인에만 저장")
                }
            } else {
                LabeledContent("로그인") {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Label("로그인됨", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(DarvisTheme.success(for: colorScheme))
                        Button("로그아웃", role: .destructive) { Task { await model.logout() } }
                    }
                }
            }
            if let notice = model.notice, notice.id.isEmpty, !notice.ok {
                Text(notice.text).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            }
        } header: {
            Text(SettingsRowNames.dasksBoard.screen)
        } footer: {
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text("에이전트 할 일 카드 보드 · 내 Dasks 보드가 있을 때만")
                Text("주소: 보드를 띄운 컴퓨터:포트 · 예: localhost:4747")
            }
            .font(.caption).foregroundStyle(.darvisSecondary)
        }
        .onChange(of: model.board) { passphrase = "" }
        .onAppear {
            address = shownAddress
            if isOn && !model.loaded { Task { await check() } }
        }
    }

    private var isOn: Bool { model.board != DasksRequests.unsetBoard }

    private var shownAddress: String { model.board == DasksRequests.unsetBoard ? "" : model.board.absoluteString }

    private var addressChanged: Bool { address.trimmingCharacters(in: .whitespaces) != shownAddress }

    private var statusLine: String {
        if checking || !model.loaded { return "확인 중…" }
        if let error = model.loadError { return error }
        let count = model.turns.count
        return count == 0 ? "연결됨 · 내 차례 카드 없음" : "연결됨 · 내 차례 \(count)개"
    }

    private func saveAddress() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL?
        if text.isEmpty { url = nil } else {
            guard let parsed = DasksBoardSettings.boardURL(text) else {
                addressError = "주소 읽기 실패 · 예: localhost:4747"
                return
            }
            url = parsed
        }
        addressError = nil
        Task {
            await model.useBoard(url)
            address = shownAddress
        }
    }

    private func check() async {
        checking = true
        await model.refresh()
        checking = false
    }

    private func login() {
        guard !addressChanged else { return }
        let p = passphrase
        loggingIn = true
        Task {
            if await model.login(passphrase: p) { passphrase = "" }
            loggingIn = false
        }
    }

    static func boardURL(_ text: String) -> URL? {
        let raw = text.contains("://") ? text : "http://" + text
        guard var c = URLComponents(string: raw), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil else { return nil }
        c.path = ""; c.query = nil; c.fragment = nil
        return c.url
    }
}
