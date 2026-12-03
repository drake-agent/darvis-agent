import SwiftUI
import AppKit
import DarvisCore
import DarvisUI

@MainActor func renderTextGrab(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func save(_ view: NSView, _ name: String) throws {
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: view.frame.width, height: view.frame.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            window.orderFront(nil)
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw TextGrabRenderFailure.noImage }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw TextGrabRenderFailure.noImage }
            try png.write(to: directory.appendingPathComponent(name + ".png"))
            window.orderOut(nil)
        }
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let desk = NSView(frame: frame)
        desk.wantsLayer = true
        desk.layer?.backgroundColor = NSColor(white: 0.97, alpha: 1).cgColor
        let text = NSTextField(wrappingLabelWithString: "회의록 공유드립니다. 다음 주 화요일 오후 3시에 다시 봬요.\nHotel Sternenfeld · Hofmattstrasse 12, 3920 Zermatt\nhttps://staging.northwind.dev/admin?flag=new-billing")
        text.font = .systemFont(ofSize: 15)
        text.frame = NSRect(x: 60, y: 180, width: 600, height: 90)
        desk.addSubview(text)
        let selection = TextGrabSelectionView(frame: frame, screenFrame: frame, onFinish: { _ in })
        selection.preview(from: NSPoint(x: 52, y: 270), to: NSPoint(x: 470, y: 218))
        desk.addSubview(selection)
        try save(desk, "text-grab-drag")
        for (name, title, detail, symbol) in [("text-grab-copied", "복사했어요", "회의록 공유드립니다. 다음 주 화요일 오후 3시에 다시 봬요. Hotel…", "checkmark"),
                                              ("text-grab-link", "링크를 복사했어요", "https://staging.northwind.dev/admin?flag=new-billing", "checkmark"),
                                              ("text-grab-qr", "QR 코드를 복사했어요", "https://example.com/qr", "qrcode"),
                                              ("text-grab-reading", "읽는 중…", nil, "text.viewfinder")] as [(String, String, String?, String)] {
            let hosting = NSHostingView(rootView: TextGrabToastView(title: title, detail: detail, symbol: symbol).padding(12))
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
            try save(hosting, name)
        }
        let controller = TextGrabController()
        controller.history = TextGrabHistory(records: [
            TextGrabRecord(text: "Hotel Sternenfeld Hofmattstrasse 12, 3920 Zermatt", kind: .text, engine: "paddleocr-vl", app: "Safari", createdAt: Date().addingTimeInterval(-60)), // pattern-ok:
            TextGrabRecord(text: "https://example.com/qr", kind: .code, engine: "barcode", app: "Photos", createdAt: Date().addingTimeInterval(-400)), // pattern-ok:
            TextGrabRecord(text: "https://developer.apple.com/documentation/vision", kind: .link, engine: "paddleocr-vl", app: "Slack", createdAt: Date().addingTimeInterval(-900)), // pattern-ok:
            TextGrabRecord(text: "택배 송장번호 6417-2093-8865 (CJ대한통운)", kind: .text, engine: "paddleocr-vl", app: "Zoom", createdAt: Date().addingTimeInterval(-4000))]) // pattern-ok:
        for scheme in [ColorScheme.light, .dark] {
            let hosting = NSHostingView(rootView: TextGrabHistoryView(controller: controller).darvisCanvas().frame(width: 380, height: 520)
                .environment(\.colorScheme, scheme))
            hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 520)
            hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            try save(hosting, "text-grab-history-\(scheme == .dark ? "dark" : "light")")
        }
        print("RENDER_TEXT_GRAB_OK")
    } catch {
        print("RENDER_TEXT_GRAB_FAILED: \(error)")
    }
    NSApp.terminate(nil)
}

private enum TextGrabRenderFailure: Error { case noImage }

@MainActor func checkTextGrabSave(in directory: URL) async throws {
    let base = directory.appendingPathComponent("text-grab-save-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { chmod(base.path, 0o700); try? FileManager.default.removeItem(at: base) }
    let file = base.appendingPathComponent(TextGrabController.historyKey)
    let records = [TextGrabRecord(text: "택배 송장번호 6417-2093-8865", kind: .text, engine: "paddleocr-vl", app: "Safari"),
                   TextGrabRecord(text: "https://example.com/qr", kind: .link, engine: "barcode", app: "Photos")]
    try TextGrabHistory(records: records).save(to: file)
    let controller = TextGrabController()
    controller.configure(base: base)
    func require(_ ok: Bool, _ what: String) throws {
        guard ok else { throw TextGrabSaveCheckFailure.failed(what) }
        print("PASS: \(what)")
    }
    guard chmod(base.path, 0o500) == 0 else { throw TextGrabSaveCheckFailure.failed("chmod 0500") }
    controller.clearHistory()
    try require(controller.lastToast?.title == "기록 저장 실패", "a failed save after 지우기 shows a failure toast")
    try require(controller.history.records.map(\.id) == records.map(\.id), "after a failed 지우기 the list keeps the saved records")
    try require(TextGrabHistory.load(from: file).records.count == 2, "the file still holds both records")
    controller.removeFromHistory(records[0].id)
    try require(controller.history.records.count == 2 && controller.lastToast?.title == "기록 저장 실패",
                "a failed removal shows the toast and keeps the record")
    guard chmod(base.path, 0o700) == 0 else { throw TextGrabSaveCheckFailure.failed("chmod 0700") }
    controller.removeFromHistory(records[0].id)
    try require(controller.history.records.map(\.id) == [records[1].id] && TextGrabHistory.load(from: file).records.count == 1,
                "a writable folder: the removal saves")
    controller.clearHistory()
    try require(controller.history.records.isEmpty && TextGrabHistory.load(from: file).records.isEmpty, "a writable folder: 지우기 saves")
    print("DARVIS_TEXT_GRAB_SAVE_OK")
}

private enum TextGrabSaveCheckFailure: Error { case failed(String) }
