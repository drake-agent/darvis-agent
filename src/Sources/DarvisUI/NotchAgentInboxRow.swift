import SwiftUI
import DarvisCore

package struct NotchAgentInboxRow: View {
    let summary: AgentInbox.Summary
    let onOpen: () -> Void
    @Environment(\.colorScheme) private var scheme

    package init(summary: AgentInbox.Summary, onOpen: @escaping () -> Void) {
        self.summary = summary; self.onOpen = onOpen
    }

    static let height: CGFloat = 28  // design-ok:

    package var body: some View {
        if let line = summary.line, let first = summary.waiting.first {
            Button(action: onOpen) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Text(verbatim: line)
                        .font(.system(size: DarvisTextSize.callout.value))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text("열기")
                        .font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                        .foregroundStyle(DarvisTheme.attention(for: scheme))
                }
                .padding(.horizontal, DarvisTheme.notchInset)
                .frame(height: Self.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.darvisPress)
            .accessibilityLabel("\(line) · \(first.folderName) \(first.agent.name) 열기")
            .help("\(first.folderName) · \(first.agent.name) · \(first.message ?? first.cwd)")
        }
    }
}
