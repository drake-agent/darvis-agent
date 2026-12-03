import AppKit
import DarvisCore
import DarvisUI
import SwiftUI
import os

@MainActor func thoughtTranscriptRenderCheck() throws {
    var record = ThoughtRecord()
    record.segments = ["timed", "untimed"]
    record.segmentTexts = [nil, " 마지막 "]
    record.segmentWords = [["é", "", "👩‍💻"].enumerated().map {
        ThoughtWord(text: $0.element, start: Double($0.offset), end: Double($0.offset + 1))
    }, nil]
    let timeline = ThoughtTimeline(record: record, durations: [3, 1])
    func transcript(_ index: Int?) -> ThoughtTimedTranscript {
        ThoughtTimedTranscript(record: record, timeline: timeline, highlighted: index, ink: .black, accent: .yellow)
    }
    _ = NSApplication.shared
    let host = NSHostingView(rootView: transcript(nil))
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 220, height: 80),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    func update(_ index: Int?) {
        host.rootView = transcript(index)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
    func mountedText(in view: NSView) -> NSTextView? {
        (view as? NSTextView) ?? view.subviews.lazy.compactMap(mountedText).first
    }
    update(0)
    guard let view = mountedText(in: host), let storage = view.textStorage, let layout = view.textLayoutManager,
          let document = layout.textContentManager else { throw CheckError.failed("transcript native view did not mount") }

    var links: [String: NSRange] = [:]
    storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
        if let link = value as? URL { links[link.absoluteString] = range }
    }
    guard storage.string.utf8.elementsEqual("é  👩‍💻 마지막 ".utf8),
          links == ["darvis-word://0": NSRange(location: 0, length: 1), "darvis-word://2": NSRange(location: 3, length: 5)] else {
        throw CheckError.failed("transcript word links lost their exact UTF-16 ranges")
    }
    func isHighlighted(at offset: Int) -> Bool {
        let point = document.location(document.documentRange.location, offsetBy: offset)!
        var highlighted = false
        layout.enumerateRenderingAttributes(from: point, reverse: false) { _, attributes, range in
            highlighted = range.contains(point) && attributes[.backgroundColor] != nil
            return false
        }
        return highlighted
    }
    guard isHighlighted(at: 0), !isHighlighted(at: 3) else { throw CheckError.failed("initial word highlight") }
    let selection = NSRange(location: 0, length: 1)
    view.setSelectedRange(selection)
    let edits = OSAllocatedUnfairLock(initialState: 0)
    let observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                          object: storage, queue: nil) { _ in edits.withLock { $0 += 1 } }
    defer { NotificationCenter.default.removeObserver(observer) }
    update(2)
    guard !isHighlighted(at: 0), isHighlighted(at: 3), !isHighlighted(at: 8),
          mountedText(in: host)?.textStorage === storage, edits.withLock({ $0 }) == 0, view.selectedRange() == selection else {
        throw CheckError.failed("changing the spoken word must move only its highlight and keep the selection")
    }
    print("DARVIS_THOUGHT_TRANSCRIPT_RENDER_OK")
}
