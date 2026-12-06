import SwiftUI

package struct DarvisDeskFaceCanvas: View {
    package static let reference = CGSize(width: 932, height: 430)
    let pose: DarvisCharacterPose
    let color: DarvisRGB
    let time: Double
    let lowered: Bool
    let reduceMotion: Bool

    package init(pose: DarvisCharacterPose, color: DarvisRGB, time: Double, lowered: Bool = false, reduceMotion: Bool = false) {
        self.pose = pose; self.color = color; self.time = time; self.lowered = lowered; self.reduceMotion = reduceMotion
    }

    package var body: some View {
        Canvas { context, size in draw(in: context, size: size) }
            .background(DarvisCharacterPalette.black.color())
            .accessibilityHidden(true)
    }

    private static let stars: [(x: Double, y: Double, r: Double)] = [
        (-0.57, -0.65, 1.4), (-0.39, -0.79, 1.8), (-0.18, -0.89, 1.5), (0.08, -0.90, 1.7),
        (0.32, -0.82, 1.4), (0.50, -0.70, 1.7), (0.04, -0.69, 1.2)
    ]

    private func draw(in context: GraphicsContext, size: CGSize) {
        let s = min(size.width / Self.reference.width, size.height / Self.reference.height)
        var context = context
        context.translateBy(x: (size.width - Self.reference.width * s) / 2, y: (size.height - Self.reference.height * s) / 2)
        context.scaleBy(x: s, y: s)
        let drop = lowered ? 32.0 : 0
        let center = CGPoint(x: 466, y: 472 + drop)
        let r = 440.0
        let light = color.isLight
        let body = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))

        if pose.ring > 0.02, !reduceMotion {
            for index in 0..<2 {
                let phase = (time / 1.5 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                let lift = 4 + 10 * phase
                let alpha = (index == 0 ? 0.34 : 0.17) * (1 - phase) * pose.ring * (0.4 + 0.6 * pose.voice)
                let ringRadius = r + 9 + Double(index) * 9
                context.stroke(Path(ellipseIn: CGRect(x: center.x - ringRadius, y: center.y - lift - ringRadius,
                                                      width: 2 * ringRadius, height: 2 * ringRadius)),
                               with: .color(pose.glow.color(alpha)), lineWidth: 1.5)
            }
        }

        var inside = context
        inside.clip(to: body)
        let shades = light
            ? [color.mixed(with: DarvisCharacterPalette.white, 0.35), color, color.mixed(with: DarvisCharacterPalette.black, 0.18)]
            : [color.mixed(with: DarvisCharacterPalette.black, 0.8), color.mixed(with: DarvisCharacterPalette.black, 0.5),
               color.mixed(with: DarvisCharacterPalette.white, 0.07)]
        inside.withCGContext { cg in
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                            colors: shades.map(\.cgColor) as CFArray, locations: [0, 0.62, 1]) else { return }
            cg.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: r,
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        let lightCenter = CGPoint(x: 466, y: 390 + drop)
        let speakingLift = 0.06 * pose.voice
        let glowAlpha = light ? 0.09 : min(1, 0.2 + 0.6 * pose.glowAlpha + speakingLift)
        inside.fill(Path(CGRect(x: 0, y: 0, width: 932, height: 430 + drop)),
                    with: .radialGradient(Gradient(colors: [pose.glow.color(glowAlpha), pose.glow.color(0)]),
                                          center: lightCenter, startRadius: 0, endRadius: 490))
        let layers = light ? nil : DarvisSphereLayers.loaded
        if let layers {
            inside.draw(layers.body, in: CGRect(x: center.x - 1.25 * r, y: center.y - 1.25 * r, width: 2.5 * r, height: 2.5 * r))
            inside.fill(Path(CGRect(x: 0, y: 0, width: 932, height: 430 + drop)),
                        with: .radialGradient(Gradient(colors: [pose.glow.color(0.5 * glowAlpha), pose.glow.color(0)]),
                                              center: lightCenter, startRadius: 0, endRadius: 490))
        } else if light {
            var crater = Path(ellipseIn: CGRect(x: center.x + 0.62 * r - 0.2 * r, y: center.y - 0.3 * r - 0.2 * r, width: 0.4 * r, height: 0.4 * r))
            crater.addEllipse(in: CGRect(x: center.x + 0.3 * r - 0.12 * r, y: center.y + 0.62 * r - 0.12 * r, width: 0.24 * r, height: 0.24 * r))
            inside.fill(crater, with: .color(DarvisCharacterPalette.ink.color(0.07)))
        } else {
            for star in Self.stars {
                let point = CGPoint(x: center.x + star.x * r, y: center.y + star.y * r)
                inside.fill(Path(ellipseIn: CGRect(x: point.x - star.r, y: point.y - star.r, width: 2 * star.r, height: 2 * star.r)),
                            with: .color(DarvisCharacterPalette.starlight.color(0.27)))
            }
            for index in 0..<90 {
                let i = Double(index)
                let x = center.x + (DarvisCharacterMotion.hash(i, 11) * 2 - 1) * r * 0.95
                let y = center.y - r * (0.3 + 0.68 * DarvisCharacterMotion.hash(i, 13))
                guard hypot(x - center.x, y - center.y) < r * 0.97 else { continue }
                let size = 0.6 + 1.4 * DarvisCharacterMotion.hash(i, 17)
                inside.fill(Path(ellipseIn: CGRect(x: x - size, y: y - size, width: 2 * size, height: 2 * size)),
                            with: .color(DarvisCharacterPalette.starlight.color(0.2 + 0.5 * DarvisCharacterMotion.hash(i, 19))))
            }
        }
        drawEyes(in: inside, drop: drop, light: light)

        let rimShading: GraphicsContext.Shading = light
            ? .linearGradient(Gradient(stops: [.init(color: .white.opacity(0.9), location: 0),
                                                .init(color: color.mixed(with: DarvisCharacterPalette.black, 0.5).color(0.5), location: 1)]),
                              startPoint: CGPoint(x: center.x - 0.7 * r, y: center.y - r), endPoint: CGPoint(x: center.x + 0.7 * r, y: center.y + r))
            : .linearGradient(Gradient(stops: [.init(color: .white.opacity(0.85), location: 0),
                                                .init(color: color.mixed(with: DarvisCharacterPalette.white, 0.7).color(0.3), location: 0.3),
                                                .init(color: .white.opacity(0.08), location: 0.6),
                                                .init(color: pose.glow.color(0.7), location: 1)]),
                              startPoint: CGPoint(x: center.x - 0.7 * r, y: center.y - r), endPoint: CGPoint(x: center.x + 0.7 * r, y: center.y + r))
        if let layers {
            context.draw(layers.glass, in: CGRect(x: center.x - 1.25 * r, y: center.y - 1.25 * r, width: 2.5 * r, height: 2.5 * r))
            let tint = pose.glow.mixed(with: DarvisCharacterPalette.white, 0.35)
            context.stroke(Path(ellipseIn: CGRect(x: center.x - r * 0.985, y: center.y - r * 0.985, width: 1.97 * r, height: 1.97 * r)),
                           with: .color(tint.color(0.7 * min(1, pose.glowAlpha))), lineWidth: 4)
            drawBadge(in: context)
            return
        }
        let rimRadius = r - 3
        context.stroke(Path(ellipseIn: CGRect(x: center.x - rimRadius, y: center.y - rimRadius, width: 2 * rimRadius, height: 2 * rimRadius)),
                       with: rimShading, lineWidth: 6)
        var specular = Path()
        specular.addArc(center: center, radius: r * 0.9, startAngle: .degrees(205), endAngle: .degrees(250), clockwise: false)
        inside.stroke(specular, with: .color(.white.opacity(light ? 0.4 : 0.55)), style: StrokeStyle(lineWidth: 14, lineCap: .round))
        drawBadge(in: context)
    }

    private func drawEyes(in context: GraphicsContext, drop: Double, light: Bool) {
        let width = 64 * pose.eyeWidth
        let height = max(0.42 * width, 160 * pose.eyeHeight * pose.eyeOpen * pose.blink)
        let gazeX = reduceMotion ? 0 : 26 * min(1, max(-1, pose.gazeX))
        let gazeY = reduceMotion ? 0 : 14 * min(1, max(-1, pose.gazeY))
        let anchor = CGPoint(x: 466 + gazeX, y: 248 + drop + 320 * min(0.04, max(-0.08, pose.eyeY)) + gazeY)
        let ink = (light ? DarvisCharacterPalette.ink : DarvisCharacterPalette.eyeGlow).color()
        var eyes = context
        eyes.translateBy(x: anchor.x, y: anchor.y)
        eyes.rotate(by: .radians(reduceMotion ? 0 : min(0.05, max(-0.05, 0.35 * pose.tilt))))
        for side in [-1.0, 1.0] {
            var eye = eyes
            eye.translateBy(x: side * 99.2, y: 0)
            eye.rotate(by: .radians(side * pose.brow))
            if pose.smile < 0.98 {
                eye.opacity = 1 - pose.smile
                eye.fill(Path(roundedRect: CGRect(x: -width / 2, y: -height / 2, width: width, height: height),
                              cornerRadius: min(width, height) / 2), with: .color(ink))
            }
            if pose.smile > 0.02 {
                var arc = Path()
                arc.addArc(center: CGPoint(x: 0, y: 32), radius: 0.95 * width,
                           startAngle: .radians(.pi * 1.1), endAngle: .radians(.pi * 1.9), clockwise: false)
                eye.opacity = pose.smile
                eye.stroke(arc, with: .color(ink), style: StrokeStyle(lineWidth: 0.78 * width, lineCap: .round))
            }
        }
    }

    private func drawBadge(in context: GraphicsContext) {
        guard pose.badge > 0.02 else { return }
        var badge = context
        badge.opacity = min(1, pose.badge)
        badge.translateBy(x: 126, y: 86)
        badge.fill(Path(ellipseIn: CGRect(x: -27, y: -27, width: 54, height: 54)), with: .color(DarvisCharacterPalette.ink.color()))
        badge.fill(Path(ellipseIn: CGRect(x: -23, y: -23, width: 46, height: 46)), with: .color(pose.badgeState.light.color()))
        let mark = DarvisCharacterPalette.ink.color()
        let style = StrokeStyle(lineWidth: 4.3, lineCap: .round, lineJoin: .round)
        var path = Path()
        switch pose.badgeState {
        case .thinking:
            for index in -1...1 {
                var dot = badge
                dot.opacity = reduceMotion ? 0.8 : 0.45 + 0.55 * max(0, sin(time * 5.2 - Double(index + 1) * 0.9))
                dot.fill(Path(ellipseIn: CGRect(x: Double(index) * 9 - 3, y: -3, width: 6, height: 6)), with: .color(mark))
            }
        case .needsYou:
            path.move(to: CGPoint(x: 0, y: -11)); path.addLine(to: CGPoint(x: 0, y: 2))
            badge.fill(Path(ellipseIn: CGRect(x: -2.5, y: 8.5, width: 5, height: 5)), with: .color(mark))
        case .error:
            path.move(to: CGPoint(x: -8, y: -8)); path.addLine(to: CGPoint(x: 8, y: 8))
            path.move(to: CGPoint(x: 8, y: -8)); path.addLine(to: CGPoint(x: -8, y: 8))
        case .done:
            path.move(to: CGPoint(x: -11, y: 0)); path.addLine(to: CGPoint(x: -3, y: 8)); path.addLine(to: CGPoint(x: 11, y: -8))
        case .idle, .listening, .speaking: break
        }
        badge.stroke(path, with: .color(mark), style: style)
    }
}

package struct DarvisDeskFace: View {
    let state: DarvisCharacterState
    let color: DarvisRGB
    let lowered: Bool
    let dimmed: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var origin = Date()
    @State private var previous: DarvisCharacterPose
    @State private var changedAt = Date.distantPast

    package init(state: DarvisCharacterState, color: DarvisRGB, lowered: Bool = false, dimmed: Double = 1) {
        self.state = state; self.color = color; self.lowered = lowered; self.dimmed = dimmed
        _previous = State(initialValue: .resting(state))
    }

    package var body: some View {
        let fast = state == .listening || state == .speaking
        TimelineView(.animation(minimumInterval: fast ? 1.0 / 30 : 1.0 / 15, paused: reduceMotion)) { timeline in
            DarvisDeskFaceCanvas(pose: pose(at: timeline.date), color: color, time: timeline.date.timeIntervalSince(origin),
                                 lowered: lowered, reduceMotion: reduceMotion)
                .opacity(dimmed)
        }
        .animation(.easeInOut(duration: 0.2), value: lowered)
        .animation(.easeInOut(duration: 0.2), value: dimmed)
        .onChange(of: state) { old, _ in
            let now = Date()
            previous = DarvisCharacterMotion.frame(from: previous, to: old, elapsed: now.timeIntervalSince(changedAt),
                                                   time: now.timeIntervalSince(origin), reduceMotion: reduceMotion)
            changedAt = now
        }
    }

    private func pose(at date: Date) -> DarvisCharacterPose {
        var pose = DarvisCharacterMotion.frame(from: previous, to: state, elapsed: date.timeIntervalSince(changedAt),
                                               time: date.timeIntervalSince(origin), reduceMotion: reduceMotion)
        pose.scale = 1; pose.hop = 0; pose.shake = 0; pose.squashX = 1; pose.squashY = 1; pose.burst = nil
        return pose
    }
}

package struct DarvisDeskCaption: View {
    let text: String

    private var captionText: some View {
        Text(text)
            .font(.title3.weight(.medium))
            .foregroundStyle(DarvisTheme.accentDark)
            .lineLimit(nil)
            .lineSpacing(DarvisLeading.prose.value)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
    }

    package var body: some View {
        ViewThatFits(in: .vertical) {
            captionText.allowsHitTesting(false)
            ScrollView(.vertical) {
                captionText
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(text)
        }
        .frame(maxWidth: .infinity, maxHeight: 120, alignment: .top)
    }
}

#if os(iOS)
import UIKit

public struct DarvisDeskMode: View {
    var model: DarvisViewModel
    var onExit: () -> Void
    var onCall: (() -> Void)?
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String
    @State private var controlsUntil = Date.distantPast
    @State private var caption: String?
    @State private var captionAt = Date.distantPast
    @State private var activeAt = Date()
    @State private var now = Date()

    public init(model: DarvisViewModel, onExit: @escaping () -> Void, onCall: (() -> Void)? = nil) {
        self.model = model; self.onExit = onExit; self.onCall = onCall
    }

    public var body: some View {
        let state = model.characterState
        let showControls = now < controlsUntil || model.isListening
        let line = model.isListening || state == .thinking ? model.voiceStatus : (model.isSpeaking || now.timeIntervalSince(captionAt) < 6 ? caption : nil)
        let idleFor = now.timeIntervalSince(activeAt)
        let revealControls = {
            controlsUntil = Date().addingTimeInterval(4)
            activeAt = Date()
            now = Date()
        }
        ZStack(alignment: .top) {
            HoldToTalkButton(model: model, onPress: revealControls, tapToToggle: true) {
                DarvisDeskFace(state: state, color: DarvisCharacterColor.body(colorHex), lowered: showControls || line != nil,
                               dimmed: idleFor > 300 ? 0.4 : idleFor > 60 ? 0.65 : 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea()
            HStack(alignment: .top, spacing: DarvisSpace.regular.value) {
                Button(action: onExit) {
                    Image(systemName: "chevron.backward").font(.system(size: DarvisTextSize.heading.value, weight: .medium))
                        .foregroundStyle(DarvisTheme.accentDark).frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                        .background(Circle().fill(Color.white.opacity(DarvisOpacity.edge.value)))
                }
                .buttonStyle(.darvisPress)
                .accessibilityLabel("돌아가기")
                .opacity(showControls ? 1 : DarvisOpacity.secondary.value)
                DarvisDeskCaption(text: line ?? "")
                    .opacity(line == nil ? 0 : 1)
                if let onCall {
                    PhoneCallButton {
                        if model.isListening || model.isPreparingSpeech { model.stopListening(reason: "desk call") }
                        onCall()
                    }
                    .foregroundStyle(DarvisTheme.accentDark)
                    .disabled(model.isDemo || model.remoteClient == nil)
                    .opacity(showControls ? 1 : DarvisOpacity.secondary.value)
                }
                HoldToTalkButton(model: model, onPress: revealControls, tapToToggle: true) {
                    Image(systemName: model.isListening ? "waveform" : "mic").font(.system(size: 22, weight: .medium))  // design-ok:
                        .foregroundStyle(DarvisTheme.accentDark).frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                        .background(Circle().fill(model.isListening ? DarvisTheme.accentDark.opacity(DarvisOpacity.line.value * 2) : Color.white.opacity(DarvisOpacity.edge.value)))
                }
                .opacity(showControls ? 1 : DarvisOpacity.secondary.value)
            }
            .darvisPadding(.horizontal, .regular)
            .darvisPadding(.top, .regular)
            .animation(.easeInOut(duration: 0.2), value: showControls)
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            model.spokenSentences.listen("desk-face") { sentence in Task { @MainActor in caption = sentence; captionAt = Date(); activeAt = Date() } }
        }
        .onDisappear { model.spokenSentences.stopListening("desk-face") }
        .onChange(of: state) { _, _ in activeAt = Date() }
        .onChange(of: model.isSpeaking) { _, speaking in
            if !speaking { captionAt = Date() }
        }
        .task {
            while !Task.isCancelled {
                now = Date()
                do { try await Task.sleep(for: .seconds(0.5)) } catch { return }
            }
        }
    }
}
#endif
