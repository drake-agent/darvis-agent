#if os(macOS)
import SwiftUI
import DarvisCore

struct CallCanvasSinceChip: View {
    let since: CanvasSinceLook
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle().fill(CallPalette.corona).frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
            Text(since.headline).font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1)
            ForEach(since.counts, id: \.word) { count in
                Text("\(count.word) \(count.count)").font(.caption.monospacedDigit()).foregroundStyle(CallPalette.silver).lineLimit(1)
            }
            Button(action: onNext) {
                Text("다음 ›").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.corona).lineLimit(1)
                    .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
                    .background(Capsule().fill(CallPalette.corona.opacity(0.14)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("다음 바뀐 칸")
        }
        .fixedSize()
        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
        .background(Capsule().fill(CallPalette.panelOpaque))
        .overlay(Capsule().strokeBorder(CallPalette.corona.opacity(0.5)))
        .help("마지막으로 본 때 · \(since.since.formatted(date: .omitted, time: .shortened))")
        .accessibilityElement(children: .contain)
    }
}
#endif
