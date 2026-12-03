#if os(iOS)
import SwiftUI
import CoreMotion

@MainActor @Observable
final class DarvisTiltGaze {
    static let shared = DarvisTiltGaze()
    private(set) var movedAt = Date.distantPast
    @ObservationIgnored private var look = CGPoint.zero
    @ObservationIgnored private var tilt = DarvisTilt()
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var users = 0

    func begin() {
        users += 1
        guard users == 1, motion.isDeviceMotionAvailable else { return }
        tilt = DarvisTilt()
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let attitude = data?.attitude else { return }
            MainActor.assumeIsolated { self?.update(roll: attitude.roll, pitch: attitude.pitch) }
        }
    }

    func end() {
        users = max(0, users - 1)
        if users == 0 { motion.stopDeviceMotionUpdates() }
    }

    func gaze() -> DarvisCharacterGaze? {
        guard motion.isDeviceMotionActive else { return nil }
        return DarvisCharacterGaze(offset: CGSize(width: look.x * 220, height: look.y * 220),
                                   age: Date().timeIntervalSince(movedAt))
    }

    private func update(roll: Double, pitch: Double) {
        let next = tilt.look(roll: roll, pitch: pitch, interval: 1.0 / 30)
        guard abs(next.x - look.x) > 0.02 || abs(next.y - look.y) > 0.02 else { return }
        look = next
        movedAt = Date()
    }
}

package struct DarvisTiltCharacter: View {
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String
    @Environment(\.scenePhase) private var scenePhase
    var model: DarvisViewModel
    var diameter: CGFloat

    package init(model: DarvisViewModel, diameter: CGFloat) {
        self.model = model; self.diameter = diameter
    }

    package var body: some View {
        let state = model.characterState
        let waiting = !DarvisCharacterMotion.isContinuous(state)
        DarvisCharacter(state: state, diameter: diameter, color: DarvisCharacterColor.body(colorHex),
                        animates: scenePhase == .active,
                        pointerMovedAt: waiting ? DarvisTiltGaze.shared.movedAt : nil,
                        gaze: { DarvisTiltGaze.shared.gaze() })
            .frame(width: diameter, height: diameter)
            .onAppear { if scenePhase == .active { DarvisTiltGaze.shared.begin() } }
            .onDisappear { if scenePhase == .active { DarvisTiltGaze.shared.end() } }
            .onChange(of: scenePhase) { old, new in
                if new == .active, old != .active { DarvisTiltGaze.shared.begin() }
                if old == .active, new != .active { DarvisTiltGaze.shared.end() }
            }
    }
}
#endif
