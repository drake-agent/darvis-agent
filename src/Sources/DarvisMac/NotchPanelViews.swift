import AppKit
import SwiftUI
import Observation
import DarvisCore
import DarvisUI

struct NotchCharacter: View {
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String
    @State private var colorChangedAt: Date?
    var model: DarvisViewModel
    var controller: NotchPanelController
    var pressedAt: Date?
    var shellWidth: CGFloat

    var body: some View {
        let center = self.center
        let state = controller.isMinimal ? controller.heldCharacterState ?? model.characterState : model.characterState
        DarvisCharacter(state: state, diameter: diameter, color: DarvisCharacterColor.body(colorHex),
                        animates: controller.characterAnimates, pokedAt: [pressedAt, colorChangedAt].compactMap { $0 }.max(),
                        pointerMovedAt: DarvisCharacterMotion.isContinuous(state) ? nil : controller.pointerMovedAt,
                        gaze: { controller.gaze(fromShellPoint: center) }, canvasDiameter: Self.openDiameter)
            .position(center)
            .opacity(controller.isPulling || (controller.isMinimal && controller.isBreathing) ? 0 : 1)
            .animation(.easeOut(duration: 0.1), value: controller.isBreathing)
            .allowsHitTesting(false)
            .onChange(of: colorHex) { _, _ in colorChangedAt = Date() }
    }

    private var center: CGPoint {
        guard controller.isMinimal else {
            return CGPoint(x: DarvisPanelHeader.characterCenter.x, y: controller.headerTop + controller.headerRowHeight / 2)
        }
        let top = controller.minimalTopClearance
        let lined = controller.showsFoldedLine
        let x = controller.hardwareNotchWidth > 0 ? NotchPanelController.cameraFaceCenter
            : (lined ? NotchPanelController.stripFaceCenter : shellWidth / 2)
        return CGPoint(x: x, y: top + (controller.foldedHeight - top) / 2)
    }

    private static let openDiameter: CGFloat = 40
    private var diameter: CGFloat { controller.isMinimal ? min(24, controller.foldedHeight - 8) : Self.openDiameter }
}

struct NotchActivityTrack: View {
    var model: DarvisViewModel
    var topInset: CGFloat
    private var attention: Bool { model.tasks.contains { $0.status == .awaitingInput || $0.status == .awaitingApproval } }

    var body: some View {
        if attention {
            DarvisNotchTrack(topInset: topInset)
                .stroke(DarvisTheme.attention(for: .dark),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct NotchLiveLine: View {
    let line: AgentLiveLine.Line
    let width: CGFloat
    let hardwareWidth: CGFloat
    let reduceMotion: Bool

    var body: some View {
        if hardwareWidth > 0 { wings } else { row }
    }

    private var row: some View {
        HStack(spacing: NotchPanelController.liveSpacing) {
            glyph
            step.layoutPriority(1)
            Spacer(minLength: NotchPanelController.liveTimerGap)
            timer
        }
        .frame(width: width, alignment: .leading)
        .accessibilityHidden(true)
    }

    private var wings: some View {
        HStack(spacing: 0) {
            HStack(spacing: NotchPanelController.liveSpacing) { glyph; step }
                .padding(.trailing, NotchPanelController.wingGap)
                .frame(width: width, alignment: .trailing)
            Color.clear.frame(width: hardwareWidth)
            timer
                .padding(.leading, NotchPanelController.wingGap)
                .frame(width: width, alignment: .leading)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var glyph: some View {
        if line.recording {
            Circle().fill(DarvisTheme.error(for: .dark)).frame(width: 9, height: 9)
                .frame(width: NotchPanelController.liveGlyphSize, height: NotchPanelController.liveGlyphSize)
        } else if let mark = line.thought {
            Image(systemName: mark == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                .foregroundStyle(mark == .done ? DarvisTheme.success(for: .dark) : DarvisTheme.attention(for: .dark))
                .frame(width: NotchPanelController.liveGlyphSize, height: NotchPanelController.liveGlyphSize)
        } else {
            AgentGlyph(letter: line.glyph, name: line.glyph, size: NotchPanelController.liveGlyphSize,
                       font: .system(size: DarvisTextSize.caption.value, weight: .medium))
                .environment(\.colorScheme, .dark)
        }
    }

    private var step: some View {
        ZStack(alignment: .leading) {
            stepContent
                .id(line.stepID)
                .transition(DarvisNotchMotion.swap(reduceMotion: reduceMotion))
        }
        .animation(reduceMotion ? DarvisNotchMotion.reducedFade : DarvisNotchMotion.swapTiming, value: line.stepID)
    }

    private var stepContent: some View {
        HStack(spacing: NotchPanelController.liveSpacing) {
            Text(verbatim: stepText)
                .font(Font(NotchPanelController.stripFont))
                .foregroundStyle(.white)
                .lineLimit(1).truncationMode(.tail)
                .frame(width: stepTextWidth, alignment: .leading)
            if hardwareWidth == 0, let added = line.added, let removed = line.removed {
                HStack(spacing: DarvisSpace.tight.value) {
                    Text(verbatim: "+\(added)").foregroundStyle(DarvisTheme.success(for: .dark))
                    Text(verbatim: "−\(removed)").foregroundStyle(DarvisTheme.error(for: .dark))
                }
                .font(Font(NotchPanelController.liveTimerFont))
                .fixedSize()
            }
        }
    }

    private var stepText: String { hardwareWidth > 0 ? line.verb : line.text }
    private var stepTextWidth: CGFloat {
        hardwareWidth > 0 ? NotchPanelController.textWidth(line.verb) : NotchPanelController.stripMeasure(line.text)
    }

    @ViewBuilder private var timer: some View {
        if line.thought == .done || line.thought == .failed { Color.clear.frame(width: 1, height: 1) } else { clock }
    }

    private var clock: some View {
        TimelineView(.periodic(from: line.startedAt, by: 1)) { context in
            let seconds = Int(context.date.timeIntervalSince(line.startedAt))
            Text(verbatim: AgentLiveCard.elapsed(TimeInterval(seconds)))
                .font(Font(NotchPanelController.liveTimerFont))
                .monospacedDigit()
                .foregroundStyle(DarvisNotchStyle.tertiaryText)
                .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: seconds)
        }
        .fixedSize()
    }
}
