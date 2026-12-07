import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct AnnouncementsWhen: ViewModifier {
    let active: Bool
    let model: DarvisViewModel
    func body(content: Content) -> some View {
        if active { content.darvisAnnouncements(model: model) } else { content }
    }
}

struct MessageBubble: View {
    var message: ConversationMessage
    var attachments: [PointingAttachment] = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.darvisChatWindow) private var chatWindow

    private var userBubbleFill: Color {
        #if os(iOS)
        colorScheme == .dark ? DarvisTheme.cardFill(for: .dark) : DarvisTheme.fieldFill
        #else
        Color.primary.opacity(0.055)
        #endif
    }

    @ViewBuilder private var userText: some View {
        if attachments.isEmpty { Text(verbatim: message.text) }
        else { MarkedText(text: message.text, attachments: attachments) }
    }

    var body: some View {
        switch message.role {
        case .user:
            userText
                .font(.body)
                .darvisPadding(.horizontal, .roomy)
                .darvisPadding(.vertical, .regular)
                .background(
                    RoundedRectangle(cornerRadius: chatWindow ? 20 : 16, style: .continuous)
                        .fill(chatWindow ? Color.white.opacity(0.12) : userBubbleFill)
                )
                .overlay {
                    if chatWindow { RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)  // design-ok:
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("내 지시. \(message.text)")
        case .assistant:
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                if chatWindow {
                    HStack(spacing: DarvisSpace.compact.value) {
                        CallFaceIcon(diameter: 20)
                        Text("Darvis").font(.label13.weight(.medium))
                    }
                    .accessibilityHidden(true)
                }
                let cleanedAssistantText = DarvisBrowserHandoffDirective.extract(from: message.text).cleanedText
                AnswerText(cleanedAssistantText)
                    .equatable()
                    .font(.body)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 48)  // design-ok:
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Darvis. \(DarvisBrowserHandoffDirective.extract(from: message.text).cleanedText)")
        case .system:
            Text(verbatim: message.text)
                .font(.caption)
                .foregroundStyle(.darvisSecondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("시스템. \(message.text)")
        }
    }
}

fileprivate extension Font {
    static var label13: Font {
        #if os(macOS)
        .body
        #else
        .caption
        #endif
    }
}
