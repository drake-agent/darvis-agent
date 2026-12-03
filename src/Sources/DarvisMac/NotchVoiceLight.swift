import SwiftUI
import DarvisUI

struct NotchVoiceLight: View {
    var listening: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    @State private var smoother = VoiceLightSmoother()

    init(listening: Bool) {
        self.listening = listening
    }

    var body: some View {
        ZStack {
            if listening {
                Group {
                    if reduceMotion || forcedReduceMotion {
                        face(level: 0.45)
                    } else {
                        TimelineView(.animation) { context in
                            face(level: smoother.next(MicLevel.shared.value, at: context.date))
                        }
                    }
                }
                .transition(.opacity)
                .onDisappear { smoother.reset() }
            }
        }
        .animation(.easeOut(duration: 0.3), value: listening)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func face(level: Double) -> some View {
        let l = min(1, max(0, level))
        return DarvisNotchShape()
            .stroke(DarvisTheme.accentDark.opacity(0.18 + 0.62 * l), lineWidth: 2)
            .mask(DarvisNotchShape())
    }
}

final class VoiceLightSmoother {
    private var value: Double?
    private var last: Date?

    func next(_ target: Double, at date: Date) -> Double {
        let target = target.isFinite ? min(1, max(0, target)) : 0
        guard let value, let last else {
            self.value = target
            self.last = date
            return target
        }
        let dt = min(0.25, max(0, date.timeIntervalSince(last)))
        let rate = target > value ? 22.0 : 4.0
        let next = value + (target - value) * (1 - exp(-rate * dt))
        self.value = next
        self.last = date
        return next
    }

    func reset() {
        value = nil
        last = nil
    }
}
