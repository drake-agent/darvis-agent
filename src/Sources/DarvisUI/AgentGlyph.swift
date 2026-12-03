import SwiftUI
import DarvisCore

package struct AgentGlyph: View {
    let letter: String
    let name: String
    var size: CGFloat = AgentGlyph.cardSize
    var font: Font = AgentGlyph.cardFont
    @Environment(\.colorScheme) private var colorScheme

    package static let cardSize: CGFloat = 20
    package static var cardFont: Font {
        #if os(macOS)
        Font.callout.weight(.medium)
        #else
        Font.caption2.weight(.medium)
        #endif
    }

    package init(kind: TaskKind, size: CGFloat = AgentGlyph.cardSize, font: Font = AgentGlyph.cardFont) {
        self.init(letter: kind.agentGlyph, name: kind.agentTitle, size: size, font: font)
    }

    package init(agent: CodingAgent, size: CGFloat = AgentGlyph.cardSize, font: Font = AgentGlyph.cardFont) {
        self.init(letter: agent.glyph, name: agent.title, size: size, font: font)
    }

    package init(letter: String, name: String, size: CGFloat = AgentGlyph.cardSize, font: Font = AgentGlyph.cardFont) {
        self.letter = letter
        self.name = name
        self.size = size
        self.font = font
    }

    package var body: some View {
        Text(verbatim: letter)
            .font(font)
            .foregroundStyle(DarvisTheme.accent(for: colorScheme))
            .frame(width: size, height: size)
            .background(DarvisTheme.accent(for: colorScheme).opacity(0.16), in: RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
            .accessibilityLabel(name)
    }
}
