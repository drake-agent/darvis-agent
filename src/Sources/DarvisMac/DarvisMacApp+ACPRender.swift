import SwiftUI
import AppKit
import DarvisCore
import DarvisUI

extension DarvisMacApp {
    @MainActor
    func renderACPRecords(to directory: URL) async {
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let records = try decoder.decode([String: TaskRecord].self, from: Data(contentsOf: directory.appendingPathComponent("acp-records.json")))
            var written: [String] = []
            for (name, record) in records.sorted(by: { $0.key < $1.key }) {
                for scheme in [ColorScheme.light, .dark] {
                    let preview = DarvisViewModel()
                    preview.loadPreview("idle")
                    preview.tasks = [record]
                    preview.messages = [ConversationMessage(role: .user, text: record.prompt)]
                    let width: CGFloat = 440, height: CGFloat = 920
                    let hosting = NSHostingView(rootView: DarvisConversationView(model: preview).frame(width: width, height: height)
                        .environment(\.colorScheme, scheme))
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                                          backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    window.contentView = hosting
                    window.setFrameOrigin(NSPoint(x: 120, y: 100))
                    window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(400))
                    hosting.layoutSubtreeIfNeeded()
                    hosting.displayIfNeeded()
                    let file = "acp-\(name)-\(scheme == .dark ? "dark" : "light").png"
                    let url = directory.appendingPathComponent(file)
                    do { try await captureNativeWindow(window, to: url) } catch {
                        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw error }
                        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw error }
                        try png.write(to: url, options: .atomic)
                    }
                    window.orderOut(nil)
                    written.append(file)
                }
            }
            print("RENDER_ACP_OK: \(written.count) \(written.joined(separator: ", "))")
        } catch {
            print("RENDER_ACP_FAILED: \(error)")
        }
        NSApp.terminate(nil)
    }
}
