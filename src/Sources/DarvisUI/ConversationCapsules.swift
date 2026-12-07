import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ConnectionCapsule: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: DarvisViewModel

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle()
                .fill(dotColor)
                .frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
                .accessibilityHidden(true)
            Text(verbatim: model.connectionLabel)
                .font(.callout.weight(.medium))
                .lineLimit(1)
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
        .darvisGlass(in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        #if os(macOS)
        .help(model.isDemo ? "미리보기" : model.connectionLabel)
        #endif
    }

    private var dotColor: Color {
        if model.guideLook { return DarvisTheme.success(for: colorScheme) }
        if model.isDemo { return DarvisTheme.attention(for: colorScheme) }
        if model.isConnected { return DarvisTheme.success(for: colorScheme) }
        return Color.secondary.opacity(0.55) // design-ok:
    }

    private var accessibilityText: String {
        if model.isDemo {
            return "미리보기. 실제 Mac에 연결하지 않았습니다. \(model.connectionLabel)"
        }
        if model.isConnected {
            return "연결됨. \(model.connectionLabel)"
        }
        return "연결되지 않음. \(model.connectionLabel)"
    }
}

#if os(iOS)
struct PhoneComputerCapsule: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: DarvisViewModel
    var maxWidth: CGFloat = 220

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle().fill(dotColor).frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value).accessibilityHidden(true)
            Text(verbatim: model.connectionLabel).font(.callout.weight(.medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.darvisSecondary)
        }
        .foregroundStyle(.primary)
        .darvisPadding(.horizontal, .roomy)
        .frame(minHeight: 36) // design-ok:
        .darvisGlass(in: Capsule())
        .frame(minHeight: DarvisTarget.minimum)
        .frame(maxWidth: maxWidth)
    }

    private var dotColor: Color {
        if model.guideLook { return DarvisTheme.success(for: colorScheme) }
        if model.isDemo { return DarvisTheme.attention(for: colorScheme) }
        if model.isConnected { return DarvisTheme.success(for: colorScheme) }
        return Color.secondary.opacity(0.55) // design-ok:
    }
}
#endif

struct PreviewBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    var onClear: () -> Void

    var body: some View {
        Button(action: onClear) {
            HStack(spacing: DarvisSpace.tight.value) {
                Text("미리보기")
                    .font(.captionFloor.weight(.medium))
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(DarvisTheme.attention(for: colorScheme))
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .tight)
            .background(DarvisTheme.attention(for: colorScheme).opacity(0.10), in: Capsule()) // design-ok:
            .frame(minHeight: DarvisTarget.minimum)
        }
        .buttonStyle(.darvisPress)
        .accessibilityLabel("디자인 미리보기입니다. 실제 작업이 아닙니다.")
        .accessibilityHint("미리보기 종료")
    }
}

package struct ActivityChip: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme
    package init(text: String) { self.text = text }

    package var body: some View {
        Text(verbatim: text)
            .font(.captionFloor.weight(.medium))
            .foregroundStyle(DarvisTheme.accent(for: colorScheme))
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .tight)
            .background(DarvisTheme.accent(for: colorScheme).opacity(0.14), in: Capsule()) // design-ok:
            .fixedSize()
            .accessibilityLabel("지금 하는 일: \(text)")
    }
}

extension Font {
    static var captionFloor: Font {
        #if os(macOS)
        .callout
        #else
        .caption
        #endif
    }
}
