import AppKit
import SwiftUI
import ApplicationServices
import DarvisCore
import DarvisHost

@MainActor func checkNativeActions() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-native-check-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try TaskStore(directory: directory)
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
    let trusted = NativeAppAccess.isTrusted
    print("NATIVE_ACCESS_TRUSTED=\(trusted)")
    var failures: [String] = []
    var wroteTestDocument = false
    let prompts = trusted ? [
        "계산기에서 12 더하기 3 계산해줘",
        "계산기에서 3 빼기 12 계산해줘",
        "계산기에서 1.5 곱하기 2 계산해줘",
        "계산기에서 10 나누기 4 계산해줘",
        "텍스트 편집기에 \"Darvis CHECK\n둘째 줄  유지\" 입력해줘",
        "텍스트 편집기에서 모두 선택해줘",
        "텍스트 편집기에서 새 문서 만들어줘"
    ] : ["계산기에서 12 더하기 3 계산해줘", "텍스트 편집기에 \"Darvis CHECK\" 입력해줘"]
    for prompt in prompts {
        guard let command = try AppControlCommand.parse(prompt), let app = command.app else { throw DarvisError.invalidRequest }
        if command.operation == .selectAll, !wroteTestDocument { continue }
        var request = TaskRequest(kind: .appControl, prompt: prompt, target: app.rawValue)
        request.appControl = command
        let before = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).map(\.processIdentifier)
        let submitted = try await host.submit(request)
        var finished: TaskRecord?
        for _ in 0..<200 {
            if let task = await store.get(submitted.id), task.status.isTerminal { finished = task; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let finished else { throw DarvisError.transport("native action check timed out") }
        if trusted {
            guard finished.status == .completed else {
                let failure = "\(command.operation.rawValue): \(finished.error ?? "Native action did not complete")"
                failures.append(failure)
                print("FAIL: \(failure)")
                if app == .calculator { printCalculatorCheckMetadata() }
                continue
            }
            if command.operation == .writeText { wroteTestDocument = true }
            print("PASS: \(command.operation.rawValue) observed in \(app.rawValue)\(app == .calculator ? " [\(command.payload ?? "")]" : "")")
        } else {
            guard finished.status == .failed, finished.error == NativeAppAccess.guidance,
                  before == NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).map(\.processIdentifier) else { throw DarvisError.transport("Permission denial did not fail before opening an app") }
            print("PASS: \(command.operation.rawValue) permission denial; no app launch")
        }
    }
    if !failures.isEmpty { throw DarvisError.transport(failures.joined(separator: "\n")) }
    print(trusted ? "DARVIS_NATIVE_ACTIONS_LIVE_OK" : "DARVIS_NATIVE_ACTIONS_DENIAL_OK; live actions require manual Accessibility permission")
}

@MainActor private func printCalculatorCheckMetadata() {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: LaunchableApp.calculator.bundleID).first else { return }
    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    guard let window = value(root, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() else { return }
    var queue = [unsafeBitCast(window, to: AXUIElement.self)], index = 0
    while index < queue.count, index < 120 {
        let element = queue[index]; index += 1
        let role = value(element, kAXRoleAttribute) as? String ?? ""
        if [kAXStaticTextRole, kAXTextFieldRole, kAXTextAreaRole].contains(role) {
            var fields = ["role": role]
            for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute] {
                fields[name] = value(element, name) as? String ?? ""
            }
            let text = value(element, kAXValueAttribute) as? String ?? ""
            fields["testValue"] = text.unicodeScalars.allSatisfy { !CharacterSet.decimalDigits.contains($0) || ["0", "1", "5"].contains(String($0)) } ? String(text.prefix(120)) : "<redacted>"
            if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]), let line = String(data: data, encoding: .utf8) {
                print("CALCULATOR_CHECK_ELEMENT \(line)")
            }
        }
        queue.append(contentsOf: value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [])
    }
}

@MainActor enum NativePreviewBackdrop {
    private static var window: NSWindow?
    static func show(opticalGrid: Bool = false) {
        guard let screen = NSScreen.main else { return }
        let backdrop = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backdrop.backgroundColor = NSColor(white: 0.18, alpha: 1)
        if opticalGrid { backdrop.contentView = OpticalPreviewGrid(frame: screen.frame) }
        backdrop.level = .floating
        backdrop.ignoresMouseEvents = true
        backdrop.isReleasedWhenClosed = false
        backdrop.orderFrontRegardless()
        window = backdrop
        for preview in NSApp.windows where preview !== backdrop {
            preview.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            if preview.frame.width > 300, preview.sheetParent == nil {
                preview.setFrameOrigin(NSPoint(x: screen.frame.minX + 80, y: screen.frame.midY - preview.frame.height / 2))
            }
            preview.orderFrontRegardless()
        }
        NSApp.activate()
        let evidence = "UI_EVIDENCE_BACKDROP_READY screen=\(screen.frame) windows=\(NSApp.windows.filter { $0 !== backdrop }.map { $0.frame })\n"
        FileHandle.standardOutput.write(Data(evidence.utf8))
    }
}

struct GlassEvidenceBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { OpticalPreviewGrid() }
    func updateNSView(_ view: NSView, context: Context) {}
}

@MainActor private final class OpticalPreviewGrid: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.16, alpha: 1).setFill()
        bounds.fill()
        for column in 0...Int(bounds.width / 80) {
            (column.isMultiple(of: 2)
                ? NSColor(calibratedRed: 0.24, green: 0.55, blue: 0.62, alpha: 1)
                : NSColor(calibratedWhite: 0.65, alpha: 1)).setFill()
            NSRect(x: CGFloat(column) * 80, y: 0, width: 24, height: bounds.height).fill()
        }
        NSColor.white.withAlphaComponent(0.4).setStroke()
        let grid = NSBezierPath()
        for row in 0...Int(bounds.height / 40) {
            grid.move(to: NSPoint(x: 0, y: CGFloat(row) * 40))
            grid.line(to: NSPoint(x: bounds.width, y: CGFloat(row) * 40))
        }
        grid.lineWidth = 2
        grid.stroke()
    }
}
