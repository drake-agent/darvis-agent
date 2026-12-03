#if os(iOS)
import SwiftUI

public struct PhoneDuoRail: View {
    let model: DarvisViewModel
    var waiting: Int
    var onCall: (() -> Void)?
    var onTasks: (() -> Void)?
    var onThoughts: (() -> Void)?
    var onPages: (() -> Void)?
    var onSettings: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(model: DarvisViewModel, waiting: Int, onCall: (() -> Void)?, onTasks: (() -> Void)?,
                onThoughts: (() -> Void)?, onPages: (() -> Void)?, onSettings: @escaping () -> Void) {
        self.model = model; self.waiting = waiting; self.onCall = onCall; self.onTasks = onTasks
        self.onThoughts = onThoughts; self.onPages = onPages; self.onSettings = onSettings
    }

    public var body: some View {
        VStack(spacing: DarvisSpace.roomy.value) {
            connection
            VStack(spacing: DarvisSpace.compact.value) {
                if let onCall { round("통화", "waveform", action: onCall) }
                if let onTasks { round("작업", "checklist", badge: waiting, action: onTasks) }
                if let onThoughts { round("생각 녹음", "record.circle", action: onThoughts) }
                if let onPages { round("페이지", "doc.text", action: onPages) }
            }
            .darvisPadding(.tight)
            .background(Capsule().fill(DarvisTheme.cardFill(for: scheme)))
            Spacer(minLength: 0)
            round("설정", "gearshape", action: onSettings)
        }
        .darvisPadding(.vertical, .regular)
        .frame(width: DarvisTarget.minimum + DarvisSpace.section.value)
    }

    private var connection: some View {
        VStack(spacing: DarvisSpace.tight.value) {
            Image(systemName: model.isConnected ? "laptopcomputer" : "laptopcomputer.slash")
                .font(.title3)
                .foregroundStyle(model.isConnected ? DarvisTheme.success(for: scheme) : Color.secondary)
            Text(verbatim: model.connectionLabel)
                .font(.caption2).foregroundStyle(.darvisSecondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: model.connectionLabel))
        .accessibilityValue(model.isConnected ? "연결됨" : "끊김")
    }

    private func round(_ label: String, _ symbol: String, badge: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3)
                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                .contentShape(Circle())
        }
        .buttonStyle(.plain).foregroundStyle(.primary)
        .overlay(alignment: .topTrailing) {
            if badge > 0 {
                Text(verbatim: "\(badge)").font(.caption2.weight(.bold)).foregroundStyle(.black)
                    .darvisPadding(.horizontal, .tight)
                    .background(Capsule().fill(DarvisTheme.attention(for: scheme)))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(badge > 0 ? Text(verbatim: "\(badge)") : Text(verbatim: ""))
        .phoneTapTick()
    }
}
#endif
