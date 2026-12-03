import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

struct LocalAskSettings: View {
    @AppStorage(LocalAskServer.enabledKey) private var enabled = false
    @State private var failure: String?

    var body: some View {
        Section {
            Toggle(SettingsRowTitle.localAsk, isOn: $enabled)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.darvisSecondary)
            }
        } footer: {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text("켜면 이 Mac의 프로그램이 darvis-ask로 말을 맡기고 작업·세션·사용량 상태를 읽음")
                Text("동작마다 화면에서 확인 · 승인은 스크립트가 못 함")
                Text(verbatim: Self.exampleCommand(askPath: Self.bundledAskPath))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            }
            .font(.callout).foregroundStyle(.darvisSecondary)
        }
        .onChange(of: enabled) { _, _ in
            LocalAskSwitch.shared.apply()
            failure = LocalAskSwitch.shared.failure
        }
    }

    static var bundledAskPath: String? {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return nil }
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/darvis-ask").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    static func exampleCommand(askPath: String?) -> String {
        let tail = " \"말\" --wait"
        guard let askPath else { return "darvis-ask" + tail }
        let plain = askPath.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || "/._-+".contains($0) }
        return (plain ? askPath : ShellCommand.quoted(askPath)) + tail
    }
}
