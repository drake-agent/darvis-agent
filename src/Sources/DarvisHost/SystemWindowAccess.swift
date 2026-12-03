import AppKit
import ApplicationServices
import CoreGraphics
import DarvisCore

@MainActor public final class SystemWindowAccess: WindowAccessProviding {
    private var elements: [Int: AXUIElement] = [:]
    private var pids: [Int: pid_t] = [:]
    private var nextID = 1

    public init() {}

    public func isTrusted() -> Bool { AXIsProcessTrusted() }

    public func openAccessibilitySettings() { NativeAppAccess.openSettings() }

    public func displays() -> [TileDisplay] {
        guard let primaryHeight = NSScreen.screens.first?.frame.maxY else { return [] }
        return NSScreen.screens.enumerated().map { index, screen in
            let visible = screen.visibleFrame
            return TileDisplay(id: index, visibleFrame: CGRect(x: visible.minX, y: primaryHeight - visible.maxY,
                                                               width: visible.width, height: visible.height))
        }
    }

    public func visibleWindowKeys() -> [TileWindowKey] {
        let own = ProcessInfo.processInfo.processIdentifier
        let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        return listed.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo), bounds.width >= 80, bounds.height >= 60 else { return nil }
            return TileWindowKey(owner: pid, frame: bounds)
        }
    }

    public func windows() throws -> [TileWindow] {
        guard isTrusted() else { throw DarvisError.unsupported(WindowTiler.permissionMissing) }
        let own = ProcessInfo.processInfo.processIdentifier
        let onScreen = visibleWindowKeys().map { (pid: $0.owner, bounds: $0.frame) }
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated && $0.processIdentifier != own
        }
        var found: [(window: TileWindow, rank: Int)] = []
        var seen: [AXUIElement] = []
        for app in apps where onScreen.contains(where: { $0.pid == app.processIdentifier }) {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.5)
            for element in Self.array(root, kAXWindowsAttribute) {
                guard Self.string(element, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                      Self.bool(element, kAXMinimizedAttribute) != true,
                      let frame = Self.frame(element),
                      let rank = onScreen.firstIndex(where: { $0.pid == app.processIdentifier && Self.close($0.bounds, frame) }) else { continue }
                seen.append(element)
                let id = identifier(for: element, pid: app.processIdentifier)
                let title = Self.string(element, kAXTitleAttribute) ?? ""
                found.append((TileWindow(id: id, frame: frame, title: title.isEmpty ? (app.localizedName ?? "") : title,
                                         owner: app.processIdentifier), rank))
            }
        }
        for (id, element) in elements where !seen.contains(where: { CFEqual($0, element) }) { elements[id] = nil; pids[id] = nil }
        return found.sorted { $0.rank < $1.rank }.map(\.window)
    }

    public func frontmostWindowID() -> Int? {
        guard isTrusted(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        return elements.first { CFEqual($0.value, window) }?.key
    }

    public func setFrame(_ id: Int, _ frame: CGRect) throws -> CGRect {
        guard let element = elements[id] else { throw DarvisError.unsupported("창이 닫혀서 옮기지 못했어요.") } // copy:prompt
        try Self.set(element, kAXPositionAttribute, point: frame.origin)
        try Self.set(element, kAXSizeAttribute, size: frame.size)
        try Self.set(element, kAXPositionAttribute, point: frame.origin)
        for attempt in 0..<3 {
            if let actual = Self.frame(element) { return actual }
            if attempt < 2 { usleep(40_000) }
        }
        throw DarvisError.unsupported("창이 어디에 놓였는지 확인하지 못했어요.") // copy:prompt
    }

    public func focus(_ id: Int) throws {
        guard let element = elements[id], let pid = pids[id] else { throw DarvisError.unsupported("그 창이 닫혔어요.") } // copy:prompt
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(root, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    private func identifier(for element: AXUIElement, pid: pid_t) -> Int {
        if let known = elements.first(where: { CFEqual($0.value, element) })?.key { return known }
        let id = nextID; nextID += 1
        elements[id] = element; pids[id] = pid
        return id
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private static func array(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private static func set(_ element: AXUIElement, _ attribute: String, point: CGPoint) throws {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { throw DarvisError.invalidRequest }
        let result = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        guard result == .success else { throw DarvisError.unsupported("창을 옮기지 못했어요 (AX \(result.rawValue)).") }
    }

    private static func set(_ element: AXUIElement, _ attribute: String, size: CGSize) throws {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { throw DarvisError.invalidRequest }
        let result = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        guard result == .success else { throw DarvisError.unsupported("창 크기를 바꾸지 못했어요 (AX \(result.rawValue)).") }
    }
}
