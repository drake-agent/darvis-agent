import AppKit
import SwiftUI
import ApplicationServices
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func renderBluey(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let overlay = BlueyOverlayController(forceReduceMotion: true, isSpeaking: { true })
    let bounds = BlueyOverlayController.pointerDisplayBounds()
    let target = CGPoint(x: bounds.minX + bounds.width * 0.62, y: bounds.minY + bounds.height * 0.4)
    await overlay.fly(to: target, label: "TextEdit 창")
    overlay.showCaption("TextEdit 창이 여기 있어요.")
    let center = overlay.state.center
    let distance = hypot(center.x - target.x, center.y - target.y)
    guard overlay.state.visible, overlay.state.captionVisible, distance > BlueyOverlayController.diameter / 2, distance < BlueyOverlayController.diameter else {
        throw PanelCheckError.failed("Bluey is not beside the target (distance \(distance))")
    }
    let panels = overlay.panelWindows
    guard panels.count == NSScreen.screens.count, panels.allSatisfy({ $0.ignoresMouseEvents && !$0.canBecomeKey && !$0.canBecomeMain
              && $0.collectionBehavior.contains(.canJoinAllSpaces) && $0.styleMask.contains(.nonactivatingPanel) && $0.level == .statusBar }) else {
        throw PanelCheckError.failed("Bluey panels missing or not click-through, non-activating and on all spaces")
    }
    let scene = BlueySnapshot(state: overlay.state, bounds: bounds, target: target)
    let renderer = ImageRenderer(content: scene)
    renderer.scale = 2
    guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw PanelCheckError.failed("Bluey overlay did not render")
    }
    overlay.hide()
    let url = directory.appendingPathComponent("bluey-overlay.png")
    try png.write(to: url)
    print("DARVIS_BLUEY_RENDER_OK: \(url.path) (\(image.width)×\(image.height) px) target=(\(Int(target.x)),\(Int(target.y))) character=(\(Int(center.x)),\(Int(center.y))) distance=\(Int(distance))pt panels=\(panels.count)")
}

@MainActor
func checkBlueyLive() async throws {
    setbuf(stdout, nil)
    guard AXIsProcessTrusted() else { print("BLUEY_LIVE_BLOCKED: accessibility permission is off for this binary (AXIsProcessTrusted=false)"); return }
    guard CGPreflightScreenCaptureAccess() else { print("BLUEY_LIVE_BLOCKED: screen recording permission is off for this binary (CGPreflightScreenCaptureAccess=false)"); return }
    let overlay = BlueyOverlayController()
    let computer = ComputerControl(driver: SystemComputerDriver())
    computer.setPresenter(overlay)
    let prompt = "텍스트 편집기 열고 Bluey 테스트라고 써 줘"
    func step(_ name: String, _ call: ComputerCall) async throws -> ComputerControl.Outcome {
        let started = Date()
        let outcome = try await computer.perform(call, prompt: prompt, confirm: nil)
        print("BLUEY_LIVE_STEP \(name): success=\(outcome.success) seconds=\(String(format: "%.2f", Date().timeIntervalSince(started))) text=\(outcome.text)"
              + (outcome.image.map { " image=\($0.count)B" } ?? ""))
        guard outcome.success else { throw PanelCheckError.failed("\(name) refused") }
        return outcome
    }
    _ = try await step("open_any_app", .openApp("TextEdit"))
    try await Task.sleep(for: .seconds(1.5))
    _ = try await step("press_key cmd+n", .key(.cmdN))
    try await Task.sleep(for: .seconds(1))
    _ = try await step("look_at_screen", .look)
    guard let mapping = computer.lastMapping else { throw PanelCheckError.failed("no mapping") }
    if let frame = textEditWindowFrame(), mapping.bounds.intersects(frame) {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let x = (center.x - mapping.bounds.minX) * Double(mapping.imageWidth) / mapping.bounds.width
        let y = (center.y - mapping.bounds.minY) * Double(mapping.imageHeight) / mapping.bounds.height
        _ = try await step("point_at (\(Int(x)),\(Int(y)))", .point(x: x, y: y, label: "TextEdit 새 문서"))
    } else {
        print("BLUEY_LIVE_STEP point_at: skipped, TextEdit window is not on the pointer's display")
    }
    _ = try await step("type_text", .type("Bluey 테스트"))
    print("BLUEY_LIVE_STEP enter: not pressed")
    try await Task.sleep(for: .seconds(3))
    overlay.hide()
    try await Task.sleep(for: .milliseconds(400))
    print("DARVIS_BLUEY_LIVE_OK")
}

@MainActor
private func textEditWindowFrame() -> CGRect? {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: LaunchableApp.textEdit.bundleID).first else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    var window: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success, let window,
          CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
    let windowElement = window as! AXUIElement
    var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(windowElement, kAXPositionAttribute as CFString, &positionValue) == .success,
          AXUIElementCopyAttributeValue(windowElement, kAXSizeAttribute as CFString, &sizeValue) == .success,
          let positionValue, let sizeValue else { return nil }
    var position = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
    AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    return CGRect(origin: position, size: size)
}
