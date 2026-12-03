import AppKit
import Carbon
import SwiftUI
import ScreenCaptureKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
final class TextGrabController {
    static let shared = TextGrabController()
    static let historyKey = "snatch-history.json"
    static let storageKey = "darvis.snatchShortcut"
    static let legacyKeyCodeKey = "darvis.snatch.keyCode"
    static let legacyModifiersKey = "darvis.snatch.modifiers"
    static let standard = TalkShortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: TalkShortcut.command | TalkShortcut.shift, key: "2")
    static var saved: TalkShortcut {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: storageKey), let shortcut = TalkShortcut(stored: stored), !shortcut.isModifierOnly { return shortcut }
        if let code = defaults.object(forKey: legacyKeyCodeKey) as? Int, let mask = defaults.object(forKey: legacyModifiersKey) as? Int,
           (0..<128).contains(code) {
            let legacy = TalkShortcut(keyCode: UInt32(code), modifiers: UInt32(mask), key: TalkShortcutCenter.keyName(UInt16(code)))
            if legacy.acceptable { return legacy }
        }
        return standard
    }
    static var shortcutLabel: String { TextGrabShortcutCenter.shared.current.display }

    var history = TextGrabHistory()
    private var historyURL: URL?
    private var hotKey: EventHotKeyRef?
    private var routed = false
    private var overlays: [TextGrabOverlayPanel] = []
    private var sourceApp: String?
    private let toast = TextGrabToast()
    private var historyWindow: NSWindow?
    private var busy = false

    func configure(base: URL) {
        let url = base.appendingPathComponent(Self.historyKey)
        historyURL = url
        let loaded = TextGrabHistory.load(from: url)
        guard !loaded.isUnavailable else { history = loaded; return }
        history = TextGrabClipboard.scrubbed(loaded)
        if history.records.count != loaded.records.count {
            do { try history.save(to: url) } catch { showSaveFailure() }
        }
    }

    private func commit(_ change: (inout TextGrabHistory) -> Void) -> Bool {
        var next = history
        change(&next)
        guard let historyURL, !next.isUnavailable else { history = next; return true }
        do { try next.save(to: historyURL) } catch { return false }
        history = next
        return true
    }

    private func showSaveFailure() {
        toast.show(title: "기록 저장 실패", detail: "기록 그대로 · 다시 시도", symbol: "exclamationmark.triangle.fill")
    }

    var lastToast: (title: String, detail: String?)? { toast.last }

    func install() -> Bool {
        if !routed {
            guard HotKeyRegistry.installHandler() else { return false }
            HotKeyRegistry.route(.textGrab) { [weak self] in self?.begin() }
            routed = true
        }
        let ok = register(TextGrabShortcutCenter.shared.current) == noErr
        TextGrabShortcutCenter.shared.registered = ok
        return ok
    }

    func register(_ shortcut: TalkShortcut) -> OSStatus {
        unregister()
        return HotKeyRegistry.register(.textGrab, keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, &hotKey)
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    func begin() {
        guard overlays.isEmpty, !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            toast.show(title: "화면 기록 권한 필요", detail: "시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음", symbol: "exclamationmark.triangle.fill")
            return
        }
        Task { await OpenOCRServer.shared.warm() }
        sourceApp = NSWorkspace.shared.frontmostApplication?.localizedName
        overlays = NSScreen.screens.map { screen in
            TextGrabOverlayPanel(screen: screen, onFinish: { [weak self] rect in self?.finish(rect) })
        }
        for overlay in overlays { overlay.orderFrontRegardless() }
        MicrophoneArbiter.shared.claim("text-grab")
        let mouse = NSEvent.mouseLocation
        (overlays.first { $0.frame.contains(mouse) } ?? overlays.first)?.makeKey()
        NSCursor.crosshair.push()
    }

    private func closeOverlays() {
        guard !overlays.isEmpty else { return }
        for overlay in overlays { overlay.orderOut(nil) }
        overlays.removeAll()
        NSCursor.pop()
        MicrophoneArbiter.shared.release("text-grab")
    }

    private func finish(_ rect: CGRect?) {
        closeOverlays()
        guard let rect, rect.width >= 4, rect.height >= 4 else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let image = try await Self.capture(rect)
                await deliver(image)
            } catch {
                toast.show(title: "화면 캡처 실패", detail: Self.captureFailureDetail(error), symbol: "exclamationmark.triangle.fill")
            }
        }
    }

    func deliver(_ image: CGImage) async {
        toast.show(title: "읽는 중…", detail: nil, symbol: "text.viewfinder", sticky: true)
        guard let reading = await TextGrabReader.read(image) else {
            toast.show(title: "글자 없음", detail: "더 좁게 잡거나 확대", symbol: "questionmark.circle")
            return
        }
        copy(reading.text, kind: reading.kind, engine: reading.engine, app: sourceApp)
        sourceApp = nil
    }

    func copy(_ text: String, kind: TextGrabKind, engine: String, app: String?) {
        let concealed = TextGrabClipboard.write(text)
        let saved = concealed || commit { $0.add(TextGrabRecord(text: text, kind: kind, engine: engine, app: app)) }
        let title = switch kind {
        case .link: "링크를 복사했어요"
        case .code: "QR 코드를 복사했어요"
        case .text: "복사했어요"
        }
        let detail = concealed ? "비밀번호 같아 기록 안 함" : history.isUnavailable ? "기록 파일을 못 읽어 기록 안 함"
            : saved ? TextGrabText.preview(text) : "기록 저장 실패 · 기록 안 함"
        toast.show(title: title, detail: detail,
                   symbol: !saved ? "exclamationmark.triangle.fill" : kind == .code ? "qrcode" : "checkmark")
        DarvisAnnouncer.announce(title)
    }

    func readClipboardImage() {
        guard let image = NSImage(pasteboard: NSPasteboard.general)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            toast.show(title: "클립보드에 이미지 없음", detail: nil, symbol: "photo")
            return
        }
        sourceApp = "클립보드"
        Task { await OpenOCRServer.shared.warm(); await deliver(image) }
    }

    func removeFromHistory(_ id: UUID) {
        if !commit({ $0.remove(id) }) { showSaveFailure() }
    }

    func clearHistory() {
        if !commit({ $0.clear() }) { showSaveFailure() }
    }

    func showHistory() {
        if let historyWindow { historyWindow.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "복사 기록"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TextGrabHistoryView(controller: self).darvisCanvas())
        window.center()
        historyWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private static func captureFailureDetail(_ error: Error) -> String {
        if let stream = error as? SCStreamError, stream.code == .userDeclined { return "화면 기록 권한 없음 · 시스템 설정에서 허용" }
        if case DarvisError.transport(let cause) = error { return "\(cause) · 다시 시도" }
        return "다시 시도"
    }

    static func capture(_ rect: CGRect) async throws -> CGImage {
        let (displayID, bounds, scale) = { () -> (CGDirectDisplayID, CGRect, CGFloat) in
            let center = NSPoint(x: rect.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - rect.midY)
            let screen = NSScreen.screens.first { NSMouseInRect(center, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            return (id, CGDisplayBounds(id), screen.backingScaleFactor)
        }()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw DarvisError.transport("화면 없음") }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let local = rect.intersection(bounds).offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        guard !local.isEmpty else { throw DarvisError.transport("선택한 곳이 화면 밖") }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = local
        configuration.width = Int((local.width * scale).rounded())
        configuration.height = Int((local.height * scale).rounded())
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingApplications: own, exceptingWindows: []), configuration: configuration)
    }
}

final class TextGrabOverlayPanel: NSPanel {
    init(screen: NSScreen, onFinish: @escaping (CGRect?) -> Void) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        sharingType = .none
        contentView = TextGrabSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), screenFrame: screen.frame, onFinish: onFinish)
    }
    override var canBecomeKey: Bool { true }
}

final class TextGrabSelectionView: NSView {
    private let screenFrame: NSRect
    private let onFinish: (CGRect?) -> Void
    private var start: NSPoint?
    private var current: NSPoint?
    private var finished = false

    init(frame: NSRect, screenFrame: NSRect, onFinish: @escaping (CGRect?) -> Void) {
        self.screenFrame = screenFrame
        self.onFinish = onFinish
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: NSRect? {
        guard let start, let current else { return nil }
        return NSRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(start.x - current.x), height: abs(start.y - current.y))
            .intersection(bounds)
    }

    func preview(from: NSPoint, to: NSPoint) { start = from; current = to; needsDisplay = true }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil); current = start; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) { current = convert(event.locationInWindow, from: nil); needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        guard let selection, selection.width >= 4, selection.height >= 4 else { done(nil); return }
        let mainTop = NSScreen.screens.first?.frame.maxY ?? screenFrame.maxY
        done(CGRect(x: screenFrame.minX + selection.minX, y: mainTop - (screenFrame.minY + selection.maxY), width: selection.width, height: selection.height))
    }
    override func keyDown(with event: NSEvent) { if event.keyCode == UInt16(kVK_Escape) { done(nil) } else { super.keyDown(with: event) } }
    override func rightMouseDown(with event: NSEvent) { done(nil) }

    private func done(_ rect: CGRect?) {
        guard !finished else { return }
        finished = true
        onFinish(rect)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        if let selection { dim.append(NSBezierPath(rect: selection)); dim.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.22).setFill()
        dim.fill()
        guard let selection else { return }
        let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        NSColor.white.withAlphaComponent(0.95).setStroke()
        border.stroke()
        let dashes = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        dashes.setLineDash([4, 4], count: 2, phase: 0)
        NSColor.black.withAlphaComponent(0.6).setStroke()
        dashes.stroke()
        let label = "\(Int(selection.width)) × \(Int(selection.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: DarvisTextSize.caption.value, weight: .medium), .foregroundColor: NSColor.white]
        let size = label.size(withAttributes: attributes)
        var origin = NSPoint(x: selection.maxX - size.width - 12, y: selection.minY - size.height - 10)
        if origin.y < 4 { origin.y = selection.maxY + 6 }
        origin.x = max(4, origin.x)
        let pill = NSRect(x: origin.x - 6, y: origin.y - 3, width: size.width + 12, height: size.height + 6)
        NSColor(DarvisTheme.notchSurface).withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        label.draw(at: origin, withAttributes: attributes)
    }
}

@MainActor
final class TextGrabToast {
    private var panel: NSPanel?
    private var hide: Task<Void, Never>?
    private(set) var last: (title: String, detail: String?)?

    func show(title: String, detail: String?, symbol: String, sticky: Bool = false) {
        last = (title, detail)
        let view = TextGrabToastView(title: title, detail: detail, symbol: symbol)
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let top = screen.frame.maxY - (screen.frame.maxY - screen.visibleFrame.maxY) - 10
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        let panel = self.panel ?? {
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.sharingType = .none
            return panel
        }()
        self.panel = panel
        panel.contentView = hosting
        panel.setFrame(frame, display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hide?.cancel()
        guard !sticky else { return }
        hide = Task { [weak panel] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let panel else { return }
            await NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 0 }
            if !Task.isCancelled { panel.orderOut(nil) }
        }
    }
}

struct TextGrabToastView: View {
    let title: String
    let detail: String?
    let symbol: String

    var body: some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Image(systemName: symbol)
                .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                .foregroundStyle(DarvisTheme.notchCanvas)
                .frame(width: 22, height: 22)
                .background(Circle().fill(DarvisTheme.accentDark))
            VStack(alignment: .leading, spacing: 1) {  // design-ok:
                Text(title).font(.body.weight(.medium)).foregroundStyle(.white)
                if let detail { Text(detail).font(.callout).foregroundStyle(.white.opacity(0.62)).lineLimit(1) }
            }
        }
        .darvisPadding(.leading, .compact).darvisPadding(.trailing, .roomy).darvisPadding(.vertical, .compact)
        .frame(maxWidth: 420, alignment: .leading)
        .background(Capsule().fill(DarvisTheme.notchSurface))
        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

struct TextGrabHistoryView: View {
    let controller: TextGrabController
    @State private var query = ""
    @State private var kind: TextGrabKind?
    @State private var version = 0

    var body: some View {
        let _ = version
        let records = controller.history.filtered(query, kind: kind)
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack {
                Button { controller.begin() } label: {
                    Label("화면 글자 복사", systemImage: "text.viewfinder")
                    Spacer()
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .help("화면 글자 복사 (\(TextGrabController.shortcutLabel))")
                Button { controller.readClipboardImage() } label: { Image(systemName: "doc.on.clipboard") }
                    .buttonStyle(.bordered).controlSize(.large)
                    .help("클립보드 이미지 읽기")
                    .accessibilityLabel("클립보드 이미지 읽기")
            }
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: "magnifyingglass").foregroundStyle(.darvisSecondary)
                TextField("검색", text: $query).textFieldStyle(.plain)
            }
            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
            .background(DarvisTheme.fieldFill, in: RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius))
            Picker("종류", selection: $kind) {
                Text("전체").tag(TextGrabKind?.none)
                Text("텍스트").tag(TextGrabKind?.some(.text))
                Text("링크").tag(TextGrabKind?.some(.link))
                Text("QR").tag(TextGrabKind?.some(.code))
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    ForEach(records) { record in
                        Button { controller.copy(record.text, kind: record.kind, engine: record.engine, app: record.app); version += 1 } label: {
                            HStack(alignment: .top, spacing: DarvisSpace.regular.value) {
                                Image(systemName: record.kind == .link ? "link" : record.kind == .code ? "qrcode" : "text.alignleft")
                                    .foregroundStyle(.darvisSecondary).frame(width: 16).darvisPadding(.top, .hairline)
                                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                                    Text(record.text).lineLimit(2)
                                        .font(record.kind == .text ? .body : .system(.callout, design: .monospaced))
                                    Text("\(record.app ?? "알 수 없음") · \(record.createdAt.formatted(.relative(presentation: .named)))")
                                        .font(.caption).foregroundStyle(.darvisSecondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .darvisPadding(.regular).frame(maxWidth: .infinity, alignment: .leading)
                            .background(DarvisTheme.fieldFill, in: RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("다시 복사")
                        .contextMenu {
                            Button("다시 복사") { controller.copy(record.text, kind: record.kind, engine: record.engine, app: record.app); version += 1 }
                            if record.kind != .text, let url = TextGrabText.link(in: record.text) { Button("열기") { NSWorkspace.shared.open(url) } }
                            Button("기록에서 지우기", role: .destructive) { controller.removeFromHistory(record.id); version += 1 }
                        }
                    }
                }
            }
            .overlay { if records.isEmpty { Text(query.isEmpty ? "복사 기록 없음" : "기록 없음").foregroundStyle(.darvisSecondary) } }
            HStack {
                Spacer()
                Button("기록 지우기") { controller.clearHistory(); version += 1 }.font(.caption).disabled(controller.history.records.isEmpty)
                    .help("기록은 이 Mac에만 저장")
            }
        }
        .padding(DarvisTheme.horizontalPadding)
    }
}

final class TextGrabShortcutCenter: ShortcutRecorder {
    static let shared = TextGrabShortcutCenter(target: ShortcutTarget(
        title: "화면 글자 복사", titleObject: "화면 글자 복사를", standard: TextGrabController.standard,
        load: { TextGrabController.saved },
        save: { UserDefaults.standard.set($0.stored, forKey: TextGrabController.storageKey) },
        register: { TextGrabController.shared.register($0) },
        unregister: { TextGrabController.shared.unregister() },
        refusal: { candidate in
            ThoughtShortcut.typingRefusal(candidate) ?? ShortcutConflicts.refusal(candidate, for: .textGrab)
        }))
}
