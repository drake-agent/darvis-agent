import AppKit
import SwiftUI
import DarvisUI

@MainActor func agentSnapshot(_ view: AnyView, size: CGSize, to url: URL, canvas: Bool = false) async throws {
    let content = view.frame(width: size.width, height: size.height, alignment: .top)
        .background(canvas ? DarvisNotchStyle.canvas : Color.clear)
        .environment(\.colorScheme, .dark)
    let hosting = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(700))
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw PanelCheckError.failed("no bitmap") }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PanelCheckError.failed("no png") }
    try png.write(to: url)
}
