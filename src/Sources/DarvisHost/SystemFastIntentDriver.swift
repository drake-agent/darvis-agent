#if os(macOS)
import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import ScreenCaptureKit
import Vision
import DarvisCore

public final class SystemFastIntentDriver: FastIntentDriver, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.darvis.fast-intents.ax")
    private var pressable: [Int: AXUIElement] = [:]
    private var electronAccessibility: Set<Int32> = []
    static let messagingTimeout: Float = 0.25

    public init() {
        queue.async { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1) }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: work()) } }
    }

    package static func performAction(on queue: DispatchQueue, _ work: @escaping @Sendable () -> Bool) async -> Bool {
        let gate = AppLaunchGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    var result = false
                    _ = gate.dispatch { result = work() }
                    continuation.resume(returning: result)
                }
            }
        } onCancel: { _ = gate.cancel() }
    }

    public func accessibilityTrusted() -> Bool { AXIsProcessTrusted() }

    public func open(_ app: FastIntentApp) async throws -> FastOpenedApp {
        try Task.checkCancellation()
        guard let url = app.bundleIDs.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else {
            throw FastIntentFailure("\(app.title) 앱이 이 Mac에 없어요.")
        }
        let wasRunning = app.bundleIDs.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let running: NSRunningApplication
        do {
            try Task.checkCancellation()
            running = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        catch { throw FastIntentFailure("\(app.title) 앱을 열지 못했어요.") }
        try Task.checkCancellation()
        await SystemComputerDriver.bringForward(running.processIdentifier)
        return FastOpenedApp(pid: running.processIdentifier, bundleID: running.bundleIdentifier ?? "", wasRunning: wasRunning)
    }

    public func menuItems(pid: Int32) async -> [FastMenuItem] {
        await onQueue { [self] in
            if electronAccessibility.insert(pid).inserted {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
            var (items, elements) = Self.menuTree(pid: pid, budget: 1.5)
            if items.isEmpty {
                Thread.sleep(forTimeInterval: 0.3)
                (items, elements) = Self.menuTree(pid: pid, budget: 1.5)
            }
            pressable = elements
            return items
        }
    }

    static func menuTree(pid: Int32, budget: TimeInterval) -> ([FastMenuItem], [Int: AXUIElement]) {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, messagingTimeout)
        guard let bar: AXUIElement = attribute(root, kAXMenuBarAttribute) else { return ([], [:]) }
        let deadline = Deadline(seconds: budget)
        var items: [FastMenuItem] = [], elements: [Int: AXUIElement] = [:]
        func walk(_ menu: AXUIElement, path: [String], index: Int, depth: Int) {
            guard depth < 4 else { return }
            for child in (attribute(menu, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
                guard items.count < 800, !deadline.expired else { return }
                let role: String = attribute(child, kAXRoleAttribute) ?? ""
                if role == kAXMenuRole as String { walk(child, path: path, index: index, depth: depth + 1); continue }
                guard role == kAXMenuItemRole as String, let title: String = attribute(child, kAXTitleAttribute), !title.isEmpty else { continue }
                let id = items.count
                elements[id] = child
                items.append(.init(id: id, path: path + [title], enabled: (attribute(child, kAXEnabledAttribute) as Bool?) ?? false, menuIndex: index))
                if let submenu = ((attribute(child, kAXChildrenAttribute) as [AXUIElement]?) ?? []).first {
                    walk(submenu, path: path + [title], index: index, depth: depth + 1)
                }
            }
        }
        for (index, top) in ((attribute(bar, kAXChildrenAttribute) as [AXUIElement]?) ?? []).enumerated() where !deadline.expired {
            let title: String = attribute(top, kAXTitleAttribute) ?? ""
            for menu in (attribute(top, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(menu, path: [title], index: index, depth: 0) }
        }
        return (items, elements)
    }

    public func press(_ item: FastMenuItem, pid: Int32) async -> Bool {
        await Self.performAction(on: queue) { [self] in
            guard let element = pressable[item.id], (Self.attribute(element, kAXTitleAttribute) as String?) == item.title else { return false }
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
    }

    static func controls(root: AXUIElement, limit: Int, budget: TimeInterval) -> ([FastControl], [Int: AXUIElement]) {
        let deadline = Deadline(seconds: budget)
        let window: AXUIElement? = attribute(root, kAXFocusedWindowAttribute) ?? attribute(root, kAXMainWindowAttribute)
            ?? (attribute(root, kAXWindowsAttribute) as [AXUIElement]?)?.first
        let menus = ((attribute(root, kAXChildrenAttribute) as [AXUIElement]?) ?? []).filter { (attribute($0, kAXRoleAttribute) as String?) == kAXMenuRole as String }
        var queue = (window.map { [$0] } ?? []) + menus, index = 0
        var controls: [FastControl] = [], elements: [Int: AXUIElement] = [:]
        while index < queue.count, controls.count < limit, !deadline.expired {
            let element = queue[index]; index += 1
            let id = controls.count
            elements[id] = element
            controls.append(FastControl(id: id, role: attribute(element, kAXRoleAttribute) ?? "",
                                        title: String(((attribute(element, kAXTitleAttribute) as String?) ?? "").prefix(120)),
                                        description: String(((attribute(element, kAXDescriptionAttribute) as String?) ?? "").prefix(120)),
                                        value: String(((attribute(element, kAXValueAttribute) as String?) ?? "").prefix(120))))
            queue.append(contentsOf: (attribute(element, kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        return (controls, elements)
    }

    public func windowText(pid: Int32) async -> FastWindowText? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let mainID = list.first(where: { entry in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid, (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let info = entry[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: info) else { return false }
            return bounds.width >= 200 && bounds.height >= 150
        }).flatMap({ ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }) else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let main = content.windows.first(where: { $0.windowID == mainID }) else { return nil }
            let frame = main.frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(center) }) ?? content.displays.first else { return nil }
            let own = content.windows.filter { $0.owningApplication?.processID == pid && $0.isOnScreen }
            let configuration = SCStreamConfiguration()
            let displayBounds = CGDisplayBounds(display.displayID)
            configuration.sourceRect = frame.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
            let scale = min(1.5, 2400 / max(frame.width, frame.height))
            configuration.width = Int(frame.width * scale); configuration.height = Int(frame.height * scale)
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, including: own), configuration: configuration)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ko-KR", "en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            let lines = SystemComputerDriver.screenLines(request, in: frame)
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            return FastWindowText(frame: frame, lines: lines, png: png)
        } catch { return nil }
    }

    public func blockingDialog(pid: Int32) async -> String? {
        await onQueue {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, Self.messagingTimeout)
            for window in (Self.attribute(root, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
                for child in (Self.attribute(window, kAXChildrenAttribute) as [AXUIElement]?) ?? []
                where (Self.attribute(child, kAXRoleAttribute) as String?) == kAXSheetRole as String {
                    return "sheet: " + ((Self.attribute(child, kAXTitleAttribute) as String?) ?? (Self.attribute(child, kAXDescriptionAttribute) as String?) ?? "")
                }
            }
            if let focused: AXUIElement = Self.attribute(root, kAXFocusedWindowAttribute),
               let subrole: String = Self.attribute(focused, kAXSubroleAttribute), [kAXDialogSubrole as String, kAXSystemDialogSubrole as String].contains(subrole) {
                return "dialog: " + ((Self.attribute(focused, kAXTitleAttribute) as String?) ?? "")
            }
            return nil
        }
    }

    public func pressDialogButton(pid: Int32, titles: [String]) async -> String? {
        let box = DialogPressBox()
        _ = await Self.performAction(on: queue) {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, Self.messagingTimeout)
            var containers: [AXUIElement] = []
            for window in (Self.attribute(root, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
                let subrole: String = Self.attribute(window, kAXSubroleAttribute) ?? ""
                if [kAXDialogSubrole as String, kAXSystemDialogSubrole as String].contains(subrole) { containers.append(window) }
                containers += ((Self.attribute(window, kAXChildrenAttribute) as [AXUIElement]?) ?? [])
                    .filter { (Self.attribute($0, kAXRoleAttribute) as String?) == kAXSheetRole as String }
            }
            for container in containers {
                var queue = [container], index = 0
                while index < queue.count, index < 200 {
                    let element = queue[index]; index += 1
                    if (Self.attribute(element, kAXRoleAttribute) as String?) == kAXButtonRole as String,
                       let title: String = Self.attribute(element, kAXTitleAttribute), titles.contains(title),
                       AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
                        box.value = title
                        return true
                    }
                    queue += (Self.attribute(element, kAXChildrenAttribute) as [AXUIElement]?) ?? []
                }
            }
            return false
        }
        return box.value
    }

    public static func owner(at point: CGPoint) -> String {
        guard let pid = SystemComputerDriver.windowOwner(at: point), let app = NSRunningApplication(processIdentifier: pid) else { return "none" }
        return app.bundleIdentifier ?? app.localizedName ?? "pid \(pid)"
    }

    public func click(_ point: CGPoint, pid: Int32) async -> Bool {
        guard SystemComputerDriver.windowOwner(at: point) == pid else { return false }
        do { try await SystemComputerDriver().click(point) } catch { return false }
        return true
    }

    public func windowState(pid: Int32, content: Bool) async -> FastWindowState {
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = Set(list.compactMap { entry -> Int? in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid, (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { return nil }
            return (entry[kCGWindowNumber as String] as? NSNumber)?.intValue
        })
        let (title, fingerprint) = await onQueue { () -> (String?, Int?) in
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, Self.messagingTimeout)
            let focused: AXUIElement? = Self.attribute(root, kAXFocusedWindowAttribute)
            return (focused.flatMap { Self.attribute($0, kAXTitleAttribute) as String? }, content ? focused.map { Self.fingerprint($0, budget: 0.5) } : nil)
        }
        return FastWindowState(frontmost: frontmost, windows: windows, focusedTitle: title, content: fingerprint)
    }

    static func fingerprint(_ window: AXUIElement, budget: TimeInterval) -> Int {
        var hasher = Hasher()
        var queue = [window], index = 0
        let deadline = Deadline(seconds: budget)
        while index < queue.count, index < 300, !deadline.expired {
            let element = queue[index]; index += 1
            hasher.combine(attribute(element, kAXRoleAttribute) as String?)
            hasher.combine(attribute(element, kAXTitleAttribute) as String?)
            hasher.combine((attribute(element, kAXDescriptionAttribute) as String?).map { String($0.prefix(60)) })
            queue.append(contentsOf: (attribute(element, kAXChildrenAttribute) as [AXUIElement]?) ?? [])
        }
        return hasher.finalize()
    }

    static let players = ["com.apple.Music", "com.spotify.client", "com.apple.TV", "com.apple.podcasts", "org.videolan.vlc",
                          "com.colliderli.iina", "com.apple.QuickTimePlayerX"]

    public func runningPlayers() async -> [String] {
        Self.players.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    public func mediaKey(_ command: MediaCommand) async throws {
        try Task.checkCancellation()
        let code: Int
        switch command {
        case .play, .pause: code = 16
        case .next: code = 17
        case .previous: code = 18
        default: throw FastIntentFailure("미디어 키가 아니에요.")
        }
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            guard let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                                 subtype: 8, data1: (code << 16) | (state << 8), data2: -1)?.cgEvent else {
                throw FastIntentFailure("미디어 키를 만들지 못했어요.")
            }
            event.post(tap: .cghidEventTap)
        }
    }

    public func volume() async -> Double? {
        guard let device = Self.outputDevice() else { return nil }
        var value = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? Double(value) : nil
    }

    public func setVolume(_ target: Double) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard let device = Self.outputDevice() else { return false }
        var value = Float32(min(1, max(0, target)))
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    public func isMuted() async -> Bool? {
        guard let device = Self.outputDevice() else { return nil }
        var value = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
        var address = Self.address(kAudioDevicePropertyMute)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value != 0 : nil
    }

    public func setMuted(_ muted: Bool) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard let device = Self.outputDevice() else { return false }
        var value = UInt32(muted ? 1 : 0)
        var address = Self.address(kAudioDevicePropertyMute)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    private static func outputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return device
    }

    static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? { SystemComputerDriver.attribute(element, name) }

    public static func dump(bundleID: String, electron: Bool) -> [String: Any] {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return ["bundleID": bundleID, "error": "not running"]
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
        let root = AXUIElementCreateApplication(app.processIdentifier)
        if electron { AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        let deadline = Deadline(seconds: 20)
        func menu(_ element: AXUIElement, depth: Int) -> [[String: Any]] {
            guard depth < 6, !deadline.expired else { return [] }
            return ((attribute(element, kAXChildrenAttribute) as [AXUIElement]?) ?? []).flatMap { child -> [[String: Any]] in
                let role: String = attribute(child, kAXRoleAttribute) ?? ""
                if role == kAXMenuRole as String { return menu(child, depth: depth + 1) }
                var entry: [String: Any] = ["role": role, "title": (attribute(child, kAXTitleAttribute) as String?) ?? "",
                                            "enabled": (attribute(child, kAXEnabledAttribute) as Bool?) ?? false]
                if let key: String = attribute(child, kAXMenuItemCmdCharAttribute), !key.isEmpty {
                    entry["key"] = key
                    entry["modifiers"] = (attribute(child, kAXMenuItemCmdModifiersAttribute) as NSNumber?)?.intValue ?? 0
                }
                let children = menu(child, depth: depth + 1)
                if !children.isEmpty { entry["children"] = children }
                return [entry]
            }
        }
        let bar: AXUIElement? = attribute(root, kAXMenuBarAttribute)
        let menuBar = bar.map { menu($0, depth: 0) } ?? []
        let (controls, _) = controls(root: root, limit: 1500, budget: 10)
        let reading = ChatGPTWindowMode.read(controls)
        return ["bundleID": bundleID, "pid": app.processIdentifier,
                "version": app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] } ?? NSNull(),
                "accessibilityTrusted": AXIsProcessTrusted(), "electronAccessibilitySet": electron, "menuBar": menuBar,
                "frontWindow": controls.filter { !$0.texts.isEmpty || FastControl.pressRoles.contains($0.role) }
                    .map { ["role": $0.role, "title": $0.title, "description": $0.description, "value": $0.value] },
                "frontWindowElementsRead": controls.count, "mode": reading.mode.rawValue, "modeMarkers": reading.markers]
    }

    public static func dumpMenus(bundleID: String, electron: Bool, to out: URL) -> Int32 {
        let dump = dump(bundleID: bundleID, electron: electron)
        let data = (try? JSONSerialization.data(withJSONObject: dump, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        let written = (try? data.write(to: out)) != nil // pattern-ok:
        print(written ? "DUMP_MENUS_OK: \(out.path)" : "DUMP_MENUS_FAILED: could not write \(out.path)")
        return written && dump["error"] == nil ? 0 : 1
    }
}
#endif

private final class DialogPressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
