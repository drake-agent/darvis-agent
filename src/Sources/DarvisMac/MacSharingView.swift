import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import DarvisHost
import DarvisUI

struct MacSharingView: View {
    @Bindable var sharing: HostSharing
    let host: HostClient?
    @State private var revealsCode = false
    @State private var copied = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            if sharing.isRunning {
                LabeledContent("연결 주소", value: HostSharing.label(for: sharing.endpoint?.host ?? sharing.address))
                if revealsCode, let endpoint = sharing.endpoint, let code = try? endpoint.pairingCode(), let qr = qrImage(code) {
                    VStack(spacing: DarvisSpace.regular.value) {
                        Image(nsImage: qr).interpolation(.none).resizable().scaledToFit()
                            .frame(width: 208, height: 208).darvisPadding(.regular)
                            .background(.white, in: RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous))
                            .privacySensitive().accessibilityLabel("iPhone의 ‘연결 코드 스캔’으로 읽기")
                        Text("비공개 코드 · 가진 사람은 작업 실행 가능")
                            .font(.caption).foregroundStyle(.darvisSecondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity)
                    HStack {
                        Button(copied ? "복사됨" : "코드 복사", systemImage: "doc.on.doc") { copy(code) }
                        Button("코드 숨기기", systemImage: "eye.slash") { revealsCode = false }
                    }
                } else {
                    HStack {
                        Button("연결 코드 보기", systemImage: "qrcode") { revealsCode = true }
                        Button(copied ? "복사됨" : "코드 복사", systemImage: "doc.on.doc") {
                            if let code = try? sharing.endpoint?.pairingCode() { copy(code) }
                        }
                    }
                }
                HStack {
                    Button("연결 끄기", systemImage: "pause") { revealsCode = false; Task { await sharing.stop() } }
                    Button("새 코드 발급", systemImage: "arrow.clockwise") {
                        guard let host else { return }
                        revealsCode = false
                        Task { await sharing.start(client: host, rotate: true) }
                    }
                }
            } else {
                Picker("연결 주소", selection: $sharing.address) {
                    ForEach(HostSharing.addresses(), id: \.self) { address in
                        Text(HostSharing.label(for: address) + (address == sharing.pairedAddress ? " · 휴대폰 연결됨" : "")).tag(address)
                    }
                }
                Button("연결 켜기", systemImage: "iphone.and.arrow.forward") {
                    guard let host else { return }
                    Task { await sharing.start(client: host) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(host == nil || sharing.address.isEmpty)
                if sharing.error != nil {
                    Button("새 코드 발급", systemImage: "arrow.clockwise") {
                        guard let host else { return }
                        Task { await sharing.start(client: host, rotate: true) }
                    }
                    .disabled(host == nil || sharing.address.isEmpty)
                }
            }
            if sharing.isBusy { ProgressView().controlSize(.small) }
            if let error = sharing.error {
                Label { Text(error) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(SettingsRowTitle.phoneSharing)
        } footer: {
            if sharing.isRunning {
                Text("새 코드 발급 시 이전 코드 끊김").foregroundStyle(.darvisSecondary)
            }
        }
        .disabled(sharing.isBusy)
        .onChange(of: scenePhase) { _, value in if value != .active { revealsCode = false } }
        .onDisappear { revealsCode = false }
    }

    private func qrImage(_ code: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage,
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func copy(_ code: String) {
        let board = NSPasteboard.general
        let change = ConcealedPasteboard.write(code, to: board)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if board.changeCount == change { board.clearContents() }
            copied = false
        }
    }
}
