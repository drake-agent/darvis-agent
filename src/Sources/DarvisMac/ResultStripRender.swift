import SwiftUI
import AppKit
import DarvisCore
import DarvisUI

@MainActor func renderResultStrip(to directory: URL) async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-result-strip-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let colors: [(String, NSColor, NSColor)] = [
            ("settings.png", NSColor(red: 0.16, green: 0.14, blue: 0.25, alpha: 1), NSColor(red: 0.42, green: 0.31, blue: 0.63, alpha: 1)),
            ("notch.png", NSColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1), NSColor(red: 0.23, green: 0.23, blue: 0.27, alpha: 1)),
            ("phone.png", NSColor(red: 0.11, green: 0.23, blue: 0.29, alpha: 1), NSColor(red: 0.24, green: 0.55, blue: 0.68, alpha: 1)),
            ("demo-poster.png", NSColor(red: 0.23, green: 0.16, blue: 0.10, alpha: 1), NSColor(red: 0.79, green: 0.54, blue: 0.23, alpha: 1))]
        var paths: [String] = []
        for (name, from, to) in colors {
            try resultStripPicture(from: from, to: to).write(to: folder.appendingPathComponent(name))
            paths.append(name)
        }
        let loop = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../assets/call/themes/purple-night/loop.mp4")
        if FileManager.default.fileExists(atPath: loop.path) {
            try FileManager.default.copyItem(at: loop, to: folder.appendingPathComponent("demo.mp4"))
            paths.removeLast()
            paths.append("demo.mp4")
        }
        try "struct Card {}\n".write(to: folder.appendingPathComponent("SettingsCard.swift"), atomically: true, encoding: .utf8)
        paths.append("SettingsCard.swift")
        let files = TaskOutputs.files(paths, root: folder)
        let outputs = TaskOutputs.merged(files: files, prs: TaskOutputs.prs(in: "PR 열었어요: https://github.com/alex/darvis/pull/820"))
        guard outputs.count == 6 else { throw ResultStripRenderFailure.outputs(outputs.map(\.name)) }

        var task = TaskRecord(kind: .claude, title: "설정 카드 캡처", prompt: "설정 화면 새 카드 찍어서 보여줘", target: "Mac",
                              status: .completed, result: "카드 3장과 15초 데모를 만들었어요.")
        task.outputs = outputs
        for output in outputs { await TaskOutputThumbnails.shared.load(output) }

        let model = DarvisViewModel()
        let card = TaskCard(model: model, task: task)
            .darvisPadding(.roomy)
            .frame(width: 440, height: 300, alignment: .topLeading)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        try await resultStripShot(card, size: CGSize(width: 440, height: 300), to: directory.appendingPathComponent("a-conversation.png"))

        let controller = ResultCardController()
        controller.stage(ResultCard.Card(task))
        let toast = ResultCardView(controller: controller).darvisPadding(.roomy).background(Color.black)
        try await resultStripShot(toast, size: CGSize(width: ResultCard.size.width + ResultCard.margin + 32, height: (controller.card?.height ?? 0) + 32),
                                  to: directory.appendingPathComponent("b-result-card.png"))
        print("RENDER_RESULT_STRIP_OK: 2")
    } catch {
        print("RENDER_RESULT_STRIP_FAILED: \(error)")
        exit(1)
    }
    NSApp.terminate(nil)
}

private func resultStripPicture(from: NSColor, to: NSColor) throws -> Data {
    let image = NSImage(size: NSSize(width: 640, height: 480), flipped: false) { rect in
        NSGradient(starting: from, ending: to)?.draw(in: rect, angle: -35)
        NSColor.white.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: NSRect(x: 64, y: 380, width: 352, height: 36), xRadius: 8, yRadius: 8).fill()
        NSColor.white.withAlphaComponent(0.18).setFill()
        for row in 0..<3 { NSBezierPath(roundedRect: NSRect(x: 64, y: 310 - row * 60, width: 352, height: 32), xRadius: 8, yRadius: 8).fill() }
        return true
    }
    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else { throw ResultStripRenderFailure.noImage }
    return png
}

@MainActor private func resultStripShot(_ content: some View, size: CGSize, to url: URL) async throws {
    let hosting = NSHostingView(rootView: content.frame(width: size.width, height: size.height, alignment: .topLeading))
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(800))
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw ResultStripRenderFailure.noImage }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ResultStripRenderFailure.noImage }
    try png.write(to: url)
}

private enum ResultStripRenderFailure: Error { case noImage, outputs([String]) }
