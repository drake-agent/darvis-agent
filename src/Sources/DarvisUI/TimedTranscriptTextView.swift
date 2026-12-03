import SwiftUI
import DarvisCore

#if os(macOS)
import AppKit
private typealias TranscriptFont = NSFont
private typealias TranscriptColor = NSColor
#else
import UIKit
private typealias TranscriptFont = UIFont
private typealias TranscriptColor = UIColor
#endif

struct TimedTranscriptTextView {
    let transcript: ThoughtTimedTranscript

    @MainActor final class Coordinator: NSObject {
        var openURL: OpenURLAction?
        private var content: ThoughtTimedTranscript.Content?
        private var font: TranscriptFont?
        private var ink: Color.Resolved?
        private var accent: Color.Resolved?
        private var wordRanges: [NSRange] = []
        private var highlighted: Int?
        private var fitted: CGSize?

        fileprivate func update(_ model: ThoughtTimedTranscript, storage: NSTextStorage, layout: NSTextLayoutManager,
                                font: TranscriptFont, environment: EnvironmentValues) {
            openURL = environment.openURL
            let nextInk = model.ink.resolve(in: environment)
            let nextAccent = model.accent.resolve(in: environment)
            let changed = content != model.content || self.font != font || ink != nextInk
            guard changed || highlighted != model.highlighted || accent != nextAccent else { return }

            if let previous = range(for: highlighted, in: layout) {
                layout.removeRenderingAttribute(.backgroundColor, for: previous)
                layout.removeRenderingAttribute(.foregroundColor, for: previous)
            }
            if changed {
                content = model.content
                self.font = font
                ink = nextInk
                fitted = nil
                let base = NSMutableAttributedString()
                var ranges: [NSRange] = []
                let words = model.timeline.words
                var cursor = 0
                for piece in model.record.segments.indices {
                    let first = cursor
                    while cursor < words.count, words[cursor].piece == piece {
                        let word = words[cursor].text
                        let range = NSRange(location: base.length, length: word.utf16.count)
                        base.mutableString.append(word + " ")
                        if range.length > 0 {
                            let link = URL(string: "\(ThoughtTimedTranscript.scheme)://\(cursor)")!
                            base.addAttribute(.link, value: link, range: range)
                        }
                        ranges.append(range)
                        cursor += 1
                    }
                    if first == cursor, model.record.segmentTexts.indices.contains(piece),
                       let plain = model.record.segmentTexts[piece]?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
                        base.mutableString.append(plain + " ")
                    }
                }
                if base.length > 0 {
                    base.addAttributes([.font: font, .foregroundColor: Self.color(nextInk)],
                                       range: NSRange(location: 0, length: base.length))
                }
                wordRanges = ranges
                storage.setAttributedString(base)
            }
            highlighted = model.highlighted
            accent = nextAccent
            if let next = range(for: highlighted, in: layout) {
                layout.addRenderingAttribute(.backgroundColor, value: Self.color(nextAccent), for: next)
                layout.addRenderingAttribute(.foregroundColor, value: TranscriptColor.black, for: next)
            }
        }

        private func range(for index: Int?, in layout: NSTextLayoutManager) -> NSTextRange? {
            guard let index, wordRanges.indices.contains(index), let manager = layout.textContentManager else { return nil }
            let range = wordRanges[index]
            guard range.length > 0, let start = manager.location(manager.documentRange.location, offsetBy: range.location),
                  let end = manager.location(start, offsetBy: range.length) else { return nil }
            return NSTextRange(location: start, end: end)
        }

        fileprivate static func color(_ resolved: Color.Resolved) -> TranscriptColor {
            #if os(macOS)
            NSColor(cgColor: resolved.cgColor)!
            #else
            UIColor(cgColor: resolved.cgColor)
            #endif
        }

        fileprivate func size(width: CGFloat?, container: NSTextContainer, layout: NSTextLayoutManager) -> CGSize? {
            guard let width, width.isFinite, width > 0 else { return nil }
            if let fitted, fitted.width == width { return fitted }
            guard let document = layout.textContentManager?.documentRange else { return nil }
            container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: document)
            let answer = CGSize(width: width, height: ceil(layout.usageBoundsForTextContainer.maxY))
            fitted = answer
            return answer
        }
    }

    @MainActor func makeCoordinator() -> Coordinator { Coordinator() }
}

#if os(macOS)
extension TimedTranscriptTextView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.delegate = context.coordinator
        view.linkTextAttributes = [:]
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        guard let storage = view.textStorage, let layout = view.textLayoutManager else { return }
        context.coordinator.update(transcript, storage: storage, layout: layout,
                                   font: .preferredFont(forTextStyle: .callout), environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let container = nsView.textContainer, let layout = nsView.textLayoutManager else { return nil }
        return context.coordinator.size(width: proposal.width, container: container, layout: layout)
    }
}

extension TimedTranscriptTextView.Coordinator: NSTextViewDelegate {
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL else { return false }
        openURL?(url)
        return true
    }
}
#else
extension TimedTranscriptTextView: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        view.linkTextAttributes = [:]
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard let layout = view.textLayoutManager else { return }
        context.coordinator.update(transcript, storage: view.textStorage, layout: layout,
                                   font: .preferredFont(forTextStyle: .callout, compatibleWith: view.traitCollection),
                                   environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let layout = uiView.textLayoutManager else { return nil }
        return context.coordinator.size(width: proposal.width, container: uiView.textContainer, layout: layout)
    }
}

extension TimedTranscriptTextView.Coordinator: UITextViewDelegate {
    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content else { return defaultAction }
        return UIAction { [weak self] _ in self?.openURL?(url) }
    }
}
#endif
