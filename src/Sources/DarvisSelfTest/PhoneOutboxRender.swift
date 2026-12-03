#if os(macOS)
import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

extension SelfTest {
    @MainActor static func renderPhoneOutbox(_ directory: String) throws {
        let suite = "darvis.selftest.outbox-render.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
        let outbox = PhoneOutbox(endpoint: endpoint, suiteName: suite)
        for words in ["내일 아침 7시에 날씨 알려줘", "Dash 로그인 버그 고쳐 줘", "어제 회의 메모 정리해 줘"] {
            outbox.append(PhoneOutboxItem(text: words, followUpTaskID: nil))
        }
        let model = DarvisViewModel(client: RemoteClient(endpoint: endpoint, transport: { _, _ in throw DarvisError.transport("off") }))
        model.outboxSuiteName = suite
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for (name, editing) in [("outbox-list", nil), ("outbox-editing", outbox.items[1])] as [(String, PhoneOutboxItem?)] {
            let view = PhoneOutboxList(model: model, editing: editing)
                .padding(16).frame(width: 390, alignment: .topLeading).background(Color(nsColor: .windowBackgroundColor))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else { throw CheckError.failed("render failed") }
            let file = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
            try png.write(to: file)
            print("OUTBOX_RENDER \(file.path)")
        }
    }
}
#endif
