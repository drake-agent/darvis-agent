#if os(macOS)
import AppKit
import Carbon
import ApplicationServices
import ScreenCaptureKit
import Vision
import DarvisCore

package enum CaptureSelection {
    package static func shownPIDs(_ apps: [MomentApp], ownPID: Int32,
                                  ownBundleID: String? = Bundle.main.bundleIdentifier) -> Set<Int32> {
        let blocked = Set(apps.compactMap { MomentContext.isBlocked($0, ownBundleID: ownBundleID) ? $0.pid : nil })
        return Set(apps.compactMap(\.pid)).subtracting(blocked).subtracting([ownPID])
    }

    package static let includesMenuBar = true
}

public struct SystemComputerDriver: ComputerDriver {
    private let postEvent: @Sendable (CGEvent) -> Void
    private let readReceiver: @MainActor @Sendable (CGPoint) -> ClickReceiver

    public init() { postEvent = { $0.post(tap: .cghidEventTap) }; readReceiver = { Self.liveReceiver(at: $0) } }

    package init(postEvent: @escaping @Sendable (CGEvent) -> Void,
                 receiver: @escaping @MainActor @Sendable (CGPoint) -> ClickReceiver = { Self.liveReceiver(at: $0) }) {
        self.postEvent = postEvent; readReceiver = receiver
    }

    public func accessibilityTrusted() async -> Bool { AXIsProcessTrusted() }

    public func openAccessibilitySettings() async { await NativeAppAccess.openSettings() }

    public func screenRecordingAllowed() async -> Bool { CGPreflightScreenCaptureAccess() }

    public func requestScreenRecording() async { _ = CGRequestScreenCaptureAccess() }

    public func capture(maximumLongSide: Int) async throws -> ScreenCapture {
        let (image, mapping) = try await screenImage(maximumLongSide: maximumLongSide)
        let bitmap = NSBitmapImageRep(cgImage: image)
        for quality in [0.7, 0.5, 0.35] {
            if let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]), jpeg.count <= 900_000 {
                return ScreenCapture(jpeg: jpeg, mapping: mapping)
            }
        }
        throw DarvisError.transport("화면 이미지가 너무 커서 보내지 못했어요.") // copy:prompt
    }

    public func recognizeText() async throws -> [ScreenTextLine] {
        let (image, mapping) = try await screenImage(maximumLongSide: 4096)
        await ScreenTextImageCache.shared.keep(image, bounds: mapping.bounds)
        return await Self.recognize(image, bounds: mapping.bounds, refiner: .warmOnly)
    }

    public func refineText(_ lines: [ScreenTextLine]) async -> [ScreenTextLine] {
        guard let (image, bounds) = await ScreenTextImageCache.shared.recent() else { return lines }
        return await ScreenTextRefiner(budget: 8).refine(lines, image: image, bounds: bounds)
    }

    package static func recognize(_ image: CGImage, bounds: CGRect, refiner: ScreenTextRefiner = ScreenTextRefiner()) async -> [ScreenTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return await refiner.refine(readingOrder(screenLines(request, in: bounds)), image: image, bounds: bounds)
    }

    static func screenLines(_ request: VNRecognizeTextRequest, in bounds: CGRect) -> [ScreenTextLine] {
        (request.results ?? []).compactMap { observation -> ScreenTextLine? in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.3 else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let box = observation.boundingBox
            let rect = CGRect(x: bounds.minX + box.minX * bounds.width, y: bounds.minY + (1 - box.maxY) * bounds.height,
                              width: box.width * bounds.width, height: box.height * bounds.height)
            return ScreenTextLine(text: text, rect: rect)
        }
    }

    public static let columnGap: CGFloat = 120

    public static func readingOrder(_ lines: [ScreenTextLine]) -> [ScreenTextLine] {
        let edges = lines.map(\.rect.minX).sorted()
        var starts: [CGFloat] = []
        for (index, edge) in edges.enumerated() where index == 0 || edge - edges[index - 1] > columnGap { starts.append(edge) }
        func column(_ line: ScreenTextLine) -> Int { starts.lastIndex { $0 <= line.rect.minX } ?? 0 }
        return lines.sorted { a, b in
            let columnA = column(a), columnB = column(b)
            if columnA != columnB { return columnA < columnB }
            let tolerance = min(a.rect.height, b.rect.height) / 2
            if abs(a.rect.midY - b.rect.midY) > tolerance { return a.rect.midY < b.rect.midY }
            return a.rect.minX < b.rect.minX
        }
    }

    private func screenImage(maximumLongSide: Int) async throws -> (CGImage, ScreenMapping) {
        let (displayID, bounds, scale) = await MainActor.run { Self.pointerDisplay() }
        let mapping = ScreenMapping.make(displayID: displayID, bounds: bounds, backingScale: scale, maximumLongSide: maximumLongSide)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw DarvisError.transport("화면을 찾지 못했어요. 다시 시도해 주세요.") // copy:prompt
        }
        let shown = CaptureSelection.shownPIDs(content.applications.map {
            MomentApp(name: $0.applicationName, bundleID: $0.bundleIdentifier, pid: $0.processID)
        }, ownPID: ProcessInfo.processInfo.processIdentifier)
        let filter = SCContentFilter(display: display, including: content.applications.filter { shown.contains($0.processID) },
                                     exceptingWindows: [])
        filter.includeMenuBar = CaptureSelection.includesMenuBar
        let configuration = SCStreamConfiguration()
        configuration.width = mapping.imageWidth
        configuration.height = mapping.imageHeight
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return (image, mapping)
    }

    public func elements(at point: CGPoint) async -> [ComputerElement]? { Self.readElements(at: point) }

    static func readElements(at point: CGPoint) -> [ComputerElement]? {
        guard let pid = Self.windowOwner(at: point) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, var current = hit else { return nil }
        var chain: [ComputerElement] = []
        for _ in 0..<6 {
            chain.append(Self.describe(current))
            guard let parent: AXUIElement = Self.attribute(current, kAXParentAttribute) else { break }
            current = parent
        }
        return chain
    }

    public func focusedElement() async -> ComputerElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        guard let focused: AXUIElement = Self.attribute(system, kAXFocusedUIElementAttribute) else { return nil }
        return Self.describe(focused)
    }

    public func click(_ point: CGPoint) async throws {
        let (move, down, up) = try Self.clickEvents(point)
        try Task.checkCancellation()
        try ScreenPostGate.allow()
        postEvent(move)
        try await Task.sleep(for: .milliseconds(40))
        try await pressAndRelease(down: down, up: up)
    }

    public func guardedClick(_ point: CGPoint) async throws -> ClickReceiver {
        if case .receiver(let receiver) = try await clickAfterMove(point, refusal: nil) { return receiver }
        return .unreadable
    }

    public func checkedClick(_ point: CGPoint, refusal: @escaping @Sendable ([ComputerElement]?) -> String?) async throws -> CheckedClick {
        try await clickAfterMove(point, refusal: refusal)
    }

    private func clickAfterMove(_ point: CGPoint, refusal: (@Sendable ([ComputerElement]?) -> String?)?) async throws -> CheckedClick {
        let (move, down, up) = try Self.clickEvents(point)
        try Task.checkCancellation()
        try ScreenPostGate.allow()
        postEvent(move)
        try await Task.sleep(for: .milliseconds(40))
        let result = try await MainActor.run { [postEvent, readReceiver] () throws -> CheckedClick in
            try Task.checkCancellation()
            try ScreenPostGate.allow()
            let receiver = readReceiver(point)
            guard receiver == .clear else { return .receiver(receiver) }
            if let refusal, let refused = refusal(Self.readElements(at: point)) { return .refused(refused) }
            postEvent(down)
            return .receiver(receiver)
        }
        guard result == .receiver(.clear) else { return result }
        defer { postEvent(up) }
        try await Task.sleep(for: .milliseconds(20))
        return result
    }

    private static func clickEvents(_ point: CGPoint) throws -> (CGEvent, CGEvent, CGEvent) {
        guard let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left),
              let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            throw DarvisError.transport("클릭을 만들지 못했어요.") // copy:prompt
        }
        move.flags = []; down.flags = []; up.flags = []
        return (move, down, up)
    }

    public func clickReceiver(at point: CGPoint) async -> ClickReceiver { await MainActor.run { [readReceiver] in readReceiver(point) } }

    @MainActor static func liveReceiver(at point: CGPoint) -> ClickReceiver {
        let mouse = ownMouseState()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return .unreadable
        }
        let own = ProcessInfo.processInfo.processIdentifier
        let windows = list.compactMap { window -> ScreenWindow? in
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo) else { return nil }
            let number = (window[kCGWindowNumber as String] as? NSNumber)?.intValue
            return ScreenWindow(pid: pid, owner: window[kCGWindowOwnerName as String] as? String ?? "", bounds: bounds,
                                alpha: (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                                takesMouse: pid == own ? number.flatMap { mouse[$0] } : nil)
        }
        return ClickReceiver.at(point, windows: windows, ownPID: own)
    }

    @MainActor static func ownMouseState() -> [Int: Bool] {
        Dictionary((NSApp?.windows ?? []).map { ($0.windowNumber, $0.isVisible && !$0.ignoresMouseEvents) }, uniquingKeysWith: { first, _ in first })
    }

    public func type(_ chunk: String) async throws {
        let units = Array(chunk.utf16)
        try ScreenPostGate.allow()
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { throw DarvisError.transport("입력을 만들지 못했어요.") } // copy:prompt
            event.flags = []
            units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
            event.post(tap: .cghidEventTap)
        }
    }

    public func press(_ key: ComputerKey) async throws {
        let codes: [ComputerKey: CGKeyCode] = [.return: 36, .tab: 48, .escape: 53, .space: 49, .delete: 51, .up: 126, .down: 125,
                                               .left: 123, .right: 124, .cmdN: 45, .cmdT: 17, .cmdL: 37, .cmdW: 13, .cmdA: 0, .cmdReturn: 36]
        guard let code = codes[key] else { throw DarvisError.invalidRequest }
        let command = key.rawValue.hasPrefix("cmd+")
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw DarvisError.transport("키 입력을 만들지 못했어요.") // copy:prompt
        }
        down.flags = command ? .maskCommand : []; up.flags = down.flags
        try await pressAndRelease(down: down, up: up)
    }

    public func pasteKey() async -> UInt16? { await MainActor.run { Self.commandVKeyCode() } }

    public func pasteClipboard(to pid: Int32, key: UInt16) async throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
            throw DarvisError.transport("키 입력을 만들지 못했어요.") // copy:prompt
        }
        down.flags = .maskCommand; up.flags = .maskCommand
        try ScreenPostGate.allow()
        down.postToPid(pid)
        defer { up.postToPid(pid) }
        try? await Task.sleep(for: .milliseconds(20))
    }

    @MainActor static func commandVKeyCode() -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let modifiers = UInt32((cmdKey >> 8) & 0xFF)
        return data.withUnsafeBytes { buffer -> CGKeyCode? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
                if status == noErr, length == 1, characters[0] == 0x76 { return CGKeyCode(code) }
            }
            return nil
        }
    }

    private func pressAndRelease(down: CGEvent, up: CGEvent) async throws {
        try Task.checkCancellation()
        try ScreenPostGate.allow()
        postEvent(down)
        defer { postEvent(up) }
        try await Task.sleep(for: .milliseconds(20))
    }

    public func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws {
        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            move.flags = []
            try ScreenPostGate.allow()
            move.post(tap: .cghidEventTap)
        }
        try await Task.sleep(for: .milliseconds(60))
        var left = max(0, distance)
        while left > 0 {
            try Task.checkCancellation()
            let step = Int32(min(60, left).rounded())
            let vertical: Int32 = direction == .down ? -step : direction == .up ? step : 0
            let horizontal: Int32 = direction == .right ? -step : direction == .left ? step : 0
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0) else {
                throw DarvisError.transport("스크롤을 만들지 못했어요.") // copy:prompt
            }
            event.location = point
            event.flags = []
            try ScreenPostGate.allow()
            event.post(tap: .cghidEventTap)
            left -= Double(step)
            try await Task.sleep(for: .milliseconds(12))
        }
        try await Task.sleep(for: .milliseconds(250))
    }

    public func openApp(_ name: String) async throws -> String {
        try await openApp(name, activate: true)
    }

    public func openApp(_ name: String, activate: Bool) async throws -> String {
        guard let url = Self.findApp(name) else { throw DarvisError.unsupported("\(name) 앱을 찾지 못했어요.") } // copy:prompt
        try Task.checkCancellation()
        try ScreenPostGate.allow()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        let running = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        if activate {
            await Self.bringForward(running.processIdentifier)
        }
        return Self.displayName(url)
    }

    static let appFolders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                             FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]

    static func findApp(_ name: String) -> URL? {
        if name.contains("."), !name.contains(" "), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
        func normal(_ text: String) -> String { text.lowercased().replacingOccurrences(of: " ", with: "") }
        let wanted = normal(name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
        guard !wanted.isEmpty else { return nil }
        var partial: [URL] = []
        for folder in appFolders {
            guard let items = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil) else { continue }
            for url in items where url.pathExtension == "app" {
                let bundle = Bundle(url: url)
                let names = [url.deletingPathExtension().lastPathComponent, displayName(url),
                             bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                             bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
                             bundle?.bundleIdentifier].compactMap { $0 }.map(normal)
                if names.contains(wanted) { return url }
                if names.contains(where: { $0.contains(wanted) }) { partial.append(url) }
            }
        }
        return partial.count == 1 ? partial[0] : nil
    }

    static func displayName(_ url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    @MainActor static func pointerDisplay() -> (CGDirectDisplayID, CGRect, CGFloat) {
        let location = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        return (id, CGDisplayBounds(id), screen.backingScaleFactor)
    }

    static func windowOwner(at point: CGPoint) -> pid_t? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        for window in windows {
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != own,
                  !Self.passThroughOwners.contains(window[kCGWindowOwnerName as String] as? String ?? ""),
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo), bounds.contains(point) else { continue }
            return pid
        }
        return nil
    }

    public static func bringForward(_ pid: pid_t) async {
        try? await Task.sleep(for: .milliseconds(300))
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let window: AXUIElement = attribute(app, kAXMainWindowAttribute) ?? attribute(app, kAXFocusedWindowAttribute) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
    }

    static let passThroughOwners = ClickReceiver.passThroughOwners

    static func describe(_ element: AXUIElement) -> ComputerElement {
        let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
            .compactMap { (name: String) -> String? in Self.attribute(element, name) }
            .filter { !$0.isEmpty }.map { String($0.prefix(200)) }
        return ComputerElement(role: attribute(element, kAXRoleAttribute) ?? "", subrole: attribute(element, kAXSubroleAttribute) ?? "", texts: texts)
    }

    static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! T)
        }
        return value as? T
    }
}
#endif
