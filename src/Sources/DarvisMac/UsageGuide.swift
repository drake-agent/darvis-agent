import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

struct UsageGuidePage: Identifiable, Equatable {
    let id: Int
    let title: String
    let body: String
    let keys: [(keys: String, label: String)]
    let symbol: String

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    @MainActor static func pages(talk: String? = nil, point: String? = nil,
                                 textGrab: String? = nil, thought: String? = nil) -> [UsageGuidePage] {
        let talk = talk ?? TalkShortcutCenter.shared.display(.voice)
        let point = point ?? TalkShortcutCenter.shared.display(.point)
        let textGrab = textGrab ?? TextGrabController.shortcutLabel
        let thought = thought ?? ThoughtShortcutCenter.shared.current.display
        return [
            .init(id: 1, title: "말로 맡기기",
                  body: "두 키 누른 채 말하기 · 떼면 보내기\n답은 노치에 글로, 소리로도",
                  keys: [(talk, "누른 채 말하기")], symbol: "waveform"),
            .init(id: 2, title: "가리키며 묻기",
                  body: "두 키 누른 채 화면에 동그라미 그리고 말하기\n그린 부분까지 같이 보고 답",
                  keys: [(point, "누른 채 그리기")], symbol: "hand.point.up.left"),
            .init(id: 3, title: "통화하기",
                  body: "통화 창 열면 손 안 대고 계속 대화\n옆 사람과 하는 말은 빼고, 나한테 한 말만 보냄\nDarvis 말하는 중에 끼어들면 바로 멈춤",
                  keys: [(CallHotKey.label, "또는 \"통화하자\"")], symbol: "phone"),
            .init(id: 5, title: "글자 복사·생각 녹음",
                  body: "화면에서 끌어서 글자 바로 복사\n길게 말한 생각 녹음 → 메모 카드로 정리",
                  keys: [(textGrab, "글자 복사"), (thought, "생각 녹음")], symbol: "text.viewfinder"),
        ]
    }

    var image: NSImage? {
        let name = "mac-\(id)"
        if let dir = ProcessInfo.processInfo.environment["DARVIS_GUIDE_DIR"],
           let image = NSImage(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")) { return image }
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Guide") { return NSImage(contentsOf: url) }
        return nil
    }
}

struct UsageGuideView: View {
    let pages: [UsageGuidePage]
    var close: () -> Void
    @State var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var page: UsageGuidePage { pages[index] }
    private var isLast: Bool { index == pages.count - 1 }

    var body: some View {
        HStack(spacing: 0) {
            picture
                .frame(width: 536, height: 552)
                .darvisPadding(.leading, .section).darvisPadding(.vertical, .section)
            text
                .padding(.horizontal, 36).padding(.top, 36).darvisPadding(.bottom, .section)  // design-ok:
                .frame(width: 360)
        }
        .frame(width: 920, height: 600)
        .background(DarvisTheme.canvas(for: .dark))
        .environment(\.colorScheme, .dark)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) { go(1); return .handled }
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private var picture: some View {
        ZStack {
            DarvisTheme.fieldFill
            if let image = page.image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 536, height: 552).clipped()
            } else {
                Image(systemName: page.symbol).font(.largeTitle.weight(.light)).imageScale(.large).foregroundStyle(.white.opacity(0.35))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).strokeBorder(.white.opacity(0.06)))
        .id(page.id)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
        .accessibilityHidden(true)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.title)
                .font(.largeTitle.weight(.medium))
                .accessibilityAddTraits(.isHeader)
            Text(page.body)
                .font(.title3)
                .lineSpacing(DarvisLeading.prose.value)
                .foregroundStyle(.darvisSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .darvisPadding(.top, .roomy)
            VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                ForEach(Array(page.keys.enumerated()), id: \.offset) { _, key in
                    HStack(spacing: DarvisSpace.regular.value) {
                        Keycaps(text: key.keys)
                        Text(key.label).font(.title3.weight(.medium))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .darvisPadding(.top, .section)
            Spacer(minLength: 16)
            HStack {
                HStack(spacing: DarvisSpace.compact.value) {
                    ForEach(pages.indices, id: \.self) { i in
                        Capsule().fill(i == index ? AnyShapeStyle(DarvisTheme.accent(for: .dark)) : AnyShapeStyle(.quaternary))
                            .frame(width: i == index ? 22 : 7, height: 7)
                    }
                }
                .accessibilityElement().accessibilityLabel("\(pages.count)장 중 \(index + 1)장")
                Spacer()
                if index > 0 {
                    Button("이전") { go(-1) }.buttonStyle(.plain).foregroundStyle(.darvisSecondary).darvisPadding(.trailing, .regular)
                }
                Button { isLast ? close() : go(1) } label: {
                    Text(isLast ? "시작하기" : "다음").font(.title3.weight(.medium))
                        .darvisPadding(.horizontal, .section).frame(height: 44)
                        .background(Capsule().fill(DarvisTheme.accent(for: .dark)))
                        .foregroundStyle(DarvisTheme.onAccent(for: .dark))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func go(_ step: Int) {
        let next = min(max(index + step, 0), pages.count - 1)
        guard next != index else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { index = next }
    }
}

private struct Keycaps: View {
    let text: String
    private var caps: [String] {
        var out: [String] = []
        var rest = Substring(text)
        while let first = rest.first {
            if "⌃⌥⇧⌘".contains(first) { out.append(String(first)); rest = rest.dropFirst() }
            else { out.append(String(rest)); break }
        }
        return out
    }
    var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                Text(cap).font(.title2.weight(.medium))
                    .frame(minWidth: 32, minHeight: 32).padding(.horizontal, cap.count > 1 ? DarvisSpace.tight.value : 0)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(DarvisTheme.fieldFill))
                    .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).strokeBorder(Color.white.opacity(0.16)))
            }
        }
        .accessibilityLabel(text)
    }
}

@MainActor final class UsageGuideWindowController: NSObject, NSWindowDelegate {
    static let shared = UsageGuideWindowController()
    static let willShow = Notification.Name("DarvisUsageGuideWillShow")
    private var window: NSWindow?

    func show() {
        NotificationCenter.default.post(name: Self.willShow, object: nil)
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Darvis 사용 가이드"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(DarvisTheme.canvas(for: .dark))
        window.contentView = NSHostingView(rootView: UsageGuideView(pages: UsageGuidePage.pages()) { [weak self] in self?.close() })
        window.delegate = self
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: visible.midX - 460, y: visible.midY - 300))
        } else {
            window.center()
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) { window = nil }
}

@MainActor func renderUsageGuide(to directory: URL) async {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let pages = UsageGuidePage.pages(talk: "⌃⌥", point: "⌃⇧", textGrab: "⇧⌘2", thought: "⌃⌥R")
    var count = 0
    for i in pages.indices {
        let renderer = ImageRenderer(content: UsageGuideView(pages: pages, close: {}, index: i))
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            do { try png.write(to: directory.appendingPathComponent("guide-\(i + 1).png")); count += 1 }
            catch { print("RENDER_GUIDE_FAILED: guide-\(i + 1).png: \(error.localizedDescription)") }
        }
    }
    print("RENDER_GUIDE_OK: \(count)"); fflush(stdout); exit(count == pages.count ? 0 : 1)
}
