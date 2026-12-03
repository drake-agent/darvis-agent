import SwiftUI
import DarvisCore

package struct LiveDictationPill: View {
    var line: LiveDictationLine
    package static let maxWidth: CGFloat = 420

    package init(line: LiveDictationLine) { self.line = line }

    package var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: DarvisSpace.tight.value) {
            Text(attributed)
                .font(.callout)
                .lineLimit(2)
                .truncationMode(.head)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if line.phase == .live { DottedTail().frame(width: 18, height: 2).alignmentGuide(.lastTextBaseline) { $0[.bottom] + 3 } }
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
        .frame(maxWidth: Self.maxWidth)
        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.82)))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        for (index, word) in line.words.enumerated() {
            if index > 0 { result += AttributedString(" ") }
            var run = AttributedString(word.text)
            run.foregroundColor = line.phase == .locked ? Color.white.opacity(0.6) : Color.white
            if word.changed { run.backgroundColor = Color.white.opacity(0.24) }
            result += run
        }
        return result
    }
}

private struct DottedTail: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: size.height / 2))
            path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            context.stroke(path, with: .color(.white.opacity(0.55)),
                           style: StrokeStyle(lineWidth: size.height, lineCap: .round, dash: [2, 4]))
        }
    }
}
