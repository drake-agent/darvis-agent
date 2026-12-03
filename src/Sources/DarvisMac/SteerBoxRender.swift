import AppKit
import SwiftUI
import DarvisUI

@MainActor
func renderSteerBox(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var written: [URL] = []
    for (name, scheme) in [("steer-box-light.png", ColorScheme.light), ("steer-box-dark.png", .dark)] {
        let size = CGSize(width: 560, height: 250)
        let content = SteerBoxPreview().padding(16)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(scheme == .dark ? Color.black : Color.white)
            .environment(\.colorScheme, scheme)
        let hosting = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(600))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw SteerBoxRenderFailure.noImage }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]), png.count >= 4000 else { throw SteerBoxRenderFailure.noImage }
        let url = directory.appendingPathComponent(name)
        try png.write(to: url)
        window.orderOut(nil)
        written.append(url)
    }
    print("DARVIS_STEER_BOX_RENDER_OK: \(written.map(\.lastPathComponent).joined(separator: " "))")
}

private enum SteerBoxRenderFailure: Error { case noImage }
