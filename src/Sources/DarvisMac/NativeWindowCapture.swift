import AppKit
import ScreenCaptureKit

private enum NativeCaptureError: Error { case unavailable }

@MainActor func captureNativeWindow(_ window: NSWindow, to url: URL, crop: CGRect? = nil) async throws {
    let content = try await SCShareableContent.currentProcess
    guard let own = content.windows.first(where: {
        $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
    }) else { throw NativeCaptureError.unavailable }
    let configuration = SCStreamConfiguration()
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    configuration.shouldBeOpaque = false
    let size = crop?.size ?? window.frame.size
    configuration.width = Int(size.width * 2)
    configuration.height = Int(size.height * 2)
    if let crop {
        configuration.sourceRect = crop
    }
    let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: own), configuration: configuration)
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw NativeCaptureError.unavailable }
    try png.write(to: url, options: .atomic)
}
