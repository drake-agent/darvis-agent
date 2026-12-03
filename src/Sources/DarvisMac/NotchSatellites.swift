import SwiftUI
import DarvisCore
import DarvisUI

struct NotchSatellites: View {
    static let storageKey = "darvis.notch.satellites"
    static let setting = Setting(storageKey, default: true)
    @AppStorage(NotchSatellites.setting) private var enabled: Bool
    var model: DarvisViewModel
    var controller: NotchPanelController
    var reduceMotion: Bool
    @State private var shownLeft: Satellite?
    @State private var shownRight: Satellite?
    @State private var leftProgress = 0.0
    @State private var rightProgress = 0.0

    struct Satellite: Equatable {
        var taskID: UUID
        var count: Int
        var label: String
    }

    private var active: Bool { enabled && controller.isVisible && !controller.isExpanded && controller.strip == nil && controller.bar == nil
        && !controller.showsSpeakRow }

    private var wantedLeft: Satellite? {
        guard active else { return nil }
        let waiting = model.tasks(where: { !$0.isDisjoint(with: [.awaitingApproval, .awaitingInput]) })
        guard let last = waiting.last else { return nil }
        return Satellite(taskID: last.id, count: waiting.count,
                         label: last.status == .awaitingApproval ? "\(last.title) \(StatusWord.awaitingApproval)" : "\(last.title) \(StatusWord.awaitingAnswer)")
    }

    private var wantedRight: Satellite? {
        guard active, !controller.showsLiveLine else { return nil }
        let running = model.tasks(where: { $0.contains(.codingAgent) && !$0.isDisjoint(with: [.queued, .running, .cancelling]) })
        guard let last = running.last else { return nil }
        let following = model.prFollows[last.id]?.targets.isEmpty == false ? " · 구독" : ""
        return Satellite(taskID: last.id, count: running.count, label: "\(last.kind.agentTitle) \(StatusWord.working): \(last.title)\(following)")
    }

    private var idle: Bool { shownLeft == nil && shownRight == nil && leftProgress == 0 && rightProgress == 0 }

    var body: some View {
        let notch = idle ? .zero : controller.satelliteNotchRect
        let diameter = controller.satelliteDiameter
        ZStack(alignment: .topLeading) {
            if !reduceMotion {
                SatelliteBlobs(notch: notch, diameter: diameter, foldedHeight: controller.foldedHeight, left: leftProgress, right: rightProgress)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            bubble(shownLeft, progress: leftProgress, side: -1, notch: notch, diameter: diameter) {
                Image(systemName: "exclamationmark")
                    .font(.system(size: diameter * 0.46, weight: .medium))
                    .foregroundStyle(DarvisTheme.attention(for: .dark))
            }
            bubble(shownRight, progress: rightProgress, side: 1, notch: notch, diameter: diameter) {
                ZStack {
                    RunningRing(diameter: diameter * 0.72, turns: !reduceMotion && shownRight != nil)
                    if let count = shownRight?.count, count > 1 {
                        Text(verbatim: "\(count)")
                            .font(.system(size: diameter * 0.36, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { sync(animated: false) }
        .onDisappear { controller.setSatellitesFollowShell(false) }
        .onChange(of: wantedLeft) { _, _ in sync(animated: true) }
        .onChange(of: wantedRight) { _, _ in sync(animated: true) }
    }

    private func bubble<Content: View>(_ satellite: Satellite?, progress: Double, side: CGFloat, notch: CGRect, diameter: CGFloat,
                                       @ViewBuilder content: () -> Content) -> some View {
        Button {
            if let satellite { controller.bubbleClicked(satellite.taskID, side: side) }
        } label: {
            content()
                .frame(width: diameter, height: diameter)
                .background { if reduceMotion { Circle().fill(.black) } }
                .contentShape(Circle())
        }
        .buttonStyle(.darvisPress)
        .modifier(SatellitePlacement(notch: notch, diameter: diameter, foldedHeight: controller.foldedHeight, side: side,
                                     reduceMotion: reduceMotion, progress: progress,
                                     onFrame: { [controller] in controller.setSatelliteFrame($0, side: side) }))
        .allowsHitTesting(satellite != nil)
        .accessibilityHidden(satellite == nil)
        .accessibilityLabel(satellite?.label ?? "")
        .accessibilityHint(BubbleBar.enabled ? "노치에서 이 작업을 바로 처리합니다" : "패널을 펼쳐 이 작업을 봅니다")
        .help(satellite?.label ?? "")
    }

    private func sync(animated: Bool) {
        let left = wantedLeft, right = wantedRight
        if let left { shownLeft = left }
        if let right { shownRight = right }
        let appearing = (left != nil && leftProgress == 0) || (right != nil && rightProgress == 0)
        let spring = Animation.spring(duration: 0.45, bounce: 0.18).delay(appearing ? 0.3 : 0)
        let animation: Animation? = !animated ? nil : (reduceMotion ? DarvisNotchMotion.reducedFade : spring)
        withAnimation(animation) {
            leftProgress = left == nil ? 0 : 1
            rightProgress = right == nil ? 0 : 1
        } completion: {
            if wantedLeft == nil { shownLeft = nil }
            if wantedRight == nil { shownRight = nil }
            followShell()
        }
        followShell()
    }

    private func followShell() { controller.setSatellitesFollowShell(!idle) }
}

private struct SatellitePlacement: ViewModifier, Animatable {
    var notch: CGRect
    var diameter: CGFloat
    var foldedHeight: CGFloat
    var side: CGFloat
    var reduceMotion: Bool
    var progress: Double
    var onFrame: (CGRect?) -> Void
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let travel = reduceMotion ? 1 : progress
        let center = NotchPanelController.satelliteCenter(notch: notch, diameter: diameter, side: side, progress: travel,
                                                          foldedHeight: foldedHeight)
        let size = diameter * (0.5 + 0.5 * travel)
        let visible = progress > 0.3
        content
            .scaleEffect(0.5 + 0.5 * travel)
            .opacity(min(1, progress * 1.6))
            .frame(width: size, height: size)
            .onGeometryChange(for: CGRect?.self) { proxy in visible ? proxy.frame(in: .named("notch-host")) : nil } action: { onFrame($0) }
            .position(center)
    }
}

private struct SatelliteBlobs: View, Animatable {
    var notch: CGRect
    var diameter: CGFloat
    var foldedHeight: CGFloat
    var left: Double
    var right: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(left, right) }
        set { left = newValue.first; right = newValue.second }
    }

    var body: some View {
        Canvas { context, _ in
            guard notch.width > 0, left > 0.001 || right > 0.001 else { return }
            let notchPath = DarvisNotchShape().path(in: notch)
            context.drawLayer { layer in
                layer.addFilter(.alphaThreshold(min: 0.5, color: .black))
                layer.addFilter(.blur(radius: diameter * 0.22))
                layer.drawLayer { mass in
                    mass.fill(notchPath, with: .color(.black))
                    for (progress, side) in [(left, CGFloat(-1)), (right, CGFloat(1))] where progress > 0.001 {
                        let center = NotchPanelController.satelliteCenter(notch: notch, diameter: diameter, side: side, progress: progress,
                                                                          foldedHeight: foldedHeight)
                        let size = diameter * (0.5 + 0.5 * progress)
                        mass.fill(Path(ellipseIn: CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)),
                                  with: .color(.black))
                    }
                }
            }
            context.blendMode = .destinationOut
            context.fill(notchPath, with: .color(.black))
        }
    }
}

private struct RunningRing: View {
    let diameter: CGFloat
    let turns: Bool
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.18), lineWidth: 2)
            if turns {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    arc.rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                }
            } else {
                arc
            }
        }
        .frame(width: diameter, height: diameter)
    }

    private var arc: some View {
        Circle().trim(from: 0, to: 0.28)
            .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}
