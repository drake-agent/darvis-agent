import Foundation
import DarvisCore
import DarvisUI
#if os(macOS)
import AppKit
import SwiftUI
#endif

extension SelfTest {
    static func previewActionsCheck() async throws {
        setbuf(stdout, nil)
        #if os(macOS)
        try await MainActor.run { try previewActionsCheckOnMain() }
        #endif
        print("DARVIS_PREVIEW_ACTIONS_OK")
    }
}

#if os(macOS)
private final class OpenLog { var urls: [URL] = [] }

@MainActor
private func previewActionsCheckOnMain() throws {
    let csv = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-preview-actions-\(UUID()).csv")
    try Data("이름,회사\n".utf8).write(to: csv)
    defer { try? FileManager.default.removeItem(at: csv) }
    let stages: [(stage: String, presses: [String])] = [
        ("mission-completed", ["행.", "출처 열기", "페이지 열기", "CSV 열기"]),
        ("browser", ["여기서 열기"]),
        ("reader", ["원문 열기"]),
        ("research", ["원문 열기"])
    ]
    var failures: [String] = []
    for guide in [false, true] {
        for (stage, presses) in stages {
            let model = DarvisViewModel()
            model.loadPreview(stage)
            model.guideLook = guide
            if stage == "mission-completed" { model.tasks[0].mission?.csvPath = csv.path }
            let look = guide ? "guide look" : "plain preview"
            try require(model.isDemo && model.showsPreviewMarks == !guide, "\(stage) \(look) is a preview")
            let log = OpenLog()
            let root = DarvisConversationView(model: model)
                .frame(width: 375, height: 812)
                .environment(\.colorScheme, .light)
                .environment(\.openURL, OpenURLAction { url in log.urls.append(url); return .handled })
            let pressed = try pressOpenActions(root, labels: presses)
            for label in presses {
                try require(pressed[label, default: 0] > 0, "\(stage) \(look): the \(label) action is on screen and pressed")
            }
            let label = "\(stage) \(look): pressing every open action opened nothing"
            if log.urls.isEmpty { print("PASS: \(label)") } else { failures.append("\(label) (opened \(log.urls.map(\.absoluteString)))") }
        }
    }
    for failure in failures { print("FAIL: \(failure)") }
    try require(failures.isEmpty, "no preview open action opened anything (\(failures.count) screens did)")
}

@MainActor
private func pressOpenActions<V: View>(_ root: V, labels: [String]) throws -> [String: Int] {
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 375, height: 812), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    _ = NSApp.perform(Selector(("accessibilitySetValue:forAttribute:")), with: true, with: "AXEnhancedUserInterface")
    func settle() {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
    }
    settle()
    var opened = Set<String>()
    for _ in 0..<4 {
        let closed = axElements(host).filter { $0.role == NSAccessibility.Role.disclosureTriangle.rawValue && !opened.contains($0.label) }
        if closed.isEmpty { break }
        for element in closed { element.press(); opened.insert(element.label) }
        settle()
    }
    var pressed: [String: Int] = [:]
    for element in axElements(host) {
        for target in labels where element.label.contains(target) && element.canPress {
            element.press()
            pressed[target, default: 0] += 1
        }
        for action in element.customActions where labels.contains(action.name) {
            if let handler = action.handler { _ = handler() } else if let target = action.target as? NSObject, let selector = action.selector {
                _ = target.perform(selector, with: action)
            }
            pressed[action.name, default: 0] += 1
        }
    }
    settle()
    return pressed
}

private struct AXElement {
    let object: NSObject
    private func call(_ name: String) -> Any? {
        object.responds(to: Selector((name))) ? object.perform(Selector((name)))?.takeUnretainedValue() : nil
    }
    var role: String { (call("accessibilityRole") as? String) ?? "" }
    var label: String { [call("accessibilityLabel"), call("accessibilityTitle")].compactMap { $0 as? String }.joined(separator: " ") }
    var children: [NSObject] { (call("accessibilityChildren") as? [NSObject]) ?? [] }
    var customActions: [NSAccessibilityCustomAction] { (call("accessibilityCustomActions") as? [NSAccessibilityCustomAction]) ?? [] }
    var canPress: Bool { object.responds(to: Selector(("accessibilityPerformPress"))) }
    func press() { _ = object.perform(Selector(("accessibilityPerformPress"))) }
}

@MainActor
private func axElements(_ root: NSView) -> [AXElement] {
    var found: [AXElement] = []
    var queue: [NSObject] = AXElement(object: root).children
    while !queue.isEmpty, found.count < 5000 {
        let element = AXElement(object: queue.removeFirst())
        found.append(element)
        queue += element.children
    }
    return found
}
#endif
