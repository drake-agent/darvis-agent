import AppKit
import SwiftUI
import Observation
import DarvisCore
import DarvisUI

@MainActor @Observable
final class ResultCardController {
    private(set) var card: ResultCard.Card?
    private(set) var shown = false
    @ObservationIgnored private var isLeaving = false
    @ObservationIgnored private var window: ResultCardPanel?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var onOpen: ((UUID) -> Void)?
    @ObservationIgnored private var onAnswer: ((UUID, AttentionVerdict.Answer) -> Void)?
    @ObservationIgnored private(set) var reduceMotion = false
    @ObservationIgnored var duration: Duration = ResultCard.duration
    var visibleWindow: NSWindow? { window?.isVisible == true ? window : nil }

    func show(_ next: ResultCard.Card, on screen: NSScreen?, reduceMotion: Bool, onOpen: @escaping (UUID) -> Void,
              onAnswer: ((UUID, AttentionVerdict.Answer) -> Void)? = nil) {
        guard let screen = screen ?? NSScreen.main else { return }
        self.onOpen = onOpen
        self.onAnswer = onAnswer
        self.reduceMotion = reduceMotion
        let panel = window ?? makeWindow()
        panel.setFrame(ResultCard.windowFrame(visibleFrame: screen.visibleFrame, height: next.height), display: false)
        shown = false
        isLeaving = false
        card = next
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.card == next else { return }
            withAnimation(reduceMotion ? DarvisNotchMotion.reducedFade : .spring(duration: 0.4, bounce: 0.12)) { self.shown = true }
        }
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.duration)
            guard !Task.isCancelled, self.card?.taskID == next.taskID else { return }
            self.dismiss()
        }
    }

    func update(_ next: ResultCard.Card) {
        guard card?.taskID == next.taskID, !isLeaving else { return }
        if next.height != card?.height, let window, let screen = window.screen ?? NSScreen.main {
            window.setFrame(ResultCard.windowFrame(visibleFrame: screen.visibleFrame, height: next.height), display: true)
        }
        card = next
    }

    func stage(_ next: ResultCard.Card) { card = next; shown = true }

    func answer(_ answer: AttentionVerdict.Answer) {
        guard let card, card.asksSpot else { return }
        let id = card.taskID
        dismiss(animated: answer == .ok)
        onAnswer?(id, answer)
    }

    func open() {
        guard let card else { return }
        let id = card.taskID
        dismiss(animated: false)
        onOpen?(id)
    }

    func dismiss(animated: Bool = true) {
        hideTask?.cancel(); hideTask = nil
        guard card != nil else { return }
        let leaving = card
        guard animated else { finish(); return }
        isLeaving = true
        withAnimation(reduceMotion ? DarvisNotchMotion.reducedFade : DarvisNotchMotion.strongEaseOut(duration: 0.2)) { shown = false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, self.card == leaving, !self.shown else { return }
            self.finish()
        }
    }

    private func finish() {
        isLeaving = false
        card = nil
        shown = false
        window?.orderOut(nil)
    }

    private func makeWindow() -> ResultCardPanel {
        let panel = ResultCardPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Darvis 결과 카드"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = NotchPanelController.hidesFromCapture ? .none : .readOnly
        let host = NSHostingView(rootView: ResultCardView(controller: self))
        host.sizingOptions = []
        panel.contentView = host
        window = panel
        return panel
    }
}

private final class ResultCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct ResultCardView: View {
    var controller: ResultCardController

    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
            if let card = controller.card {
                content(card)
                    .offset(x: controller.shown || controller.reduceMotion ? 0 : ResultCard.size.width + ResultCard.margin + 8)
                    .opacity(controller.shown || !controller.reduceMotion ? 1 : 0)
            }
        }
        .frame(width: ResultCard.size.width + ResultCard.margin, height: controller.card?.height ?? ResultCard.size.height, alignment: .leading)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(_ card: ResultCard.Card) -> some View {
        if card.isSummary { summary(card) } else { single(card) }
    }

    private func summary(_ card: ResultCard.Card) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DarvisSpace.compact.value) {
                heading(card)
                close
            }
            .frame(height: ResultCard.summaryHeading)
            Button { controller.open() } label: {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(card.rows, id: \.taskID) { row in
                        HStack(spacing: DarvisSpace.compact.value) {
                            if let agent = row.agent { AgentGlyph(agent: agent) }
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: row.title)
                                    .foregroundStyle(.white)
                                    .lineLimit(1).truncationMode(.tail)
                                Text(verbatim: row.detail)
                                    .font(.caption)
                                    .foregroundStyle(row.outcome == .failed ? DarvisTheme.error(for: .dark) : .white.opacity(DarvisOpacity.secondary.value))
                                    .lineLimit(2).truncationMode(.tail)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(height: ResultCard.rowHeight)
                        .accessibilityElement(children: .combine)
                    }
                    if let synthesis = card.synthesis {
                        Text(verbatim: synthesis)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(4).truncationMode(.tail)
                            .frame(maxWidth: .infinity, minHeight: ResultCard.synthesisHeight, maxHeight: ResultCard.synthesisHeight, alignment: .topLeading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .font(.body.weight(.medium))
        .darvisPadding(.leading, .roomy).darvisPadding(.trailing, .compact)
        .frame(width: ResultCard.size.width, height: card.height)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(DarvisTheme.notchSurface))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
    }

    private func heading(_ card: ResultCard.Card) -> some View {
        Button { controller.open() } label: {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: card.success ? "checkmark" : "xmark")
                    .font(.body.weight(.medium))
                    .foregroundStyle(card.success ? DarvisTheme.success(for: .dark) : DarvisTheme.error(for: .dark))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Text(verbatim: card.title)
                            .foregroundStyle(.white)
                            .lineLimit(1).truncationMode(.tail)
                        Text(verbatim: "· \(card.action)")
                            .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                            .fixedSize()
                    }
                    if let counts = card.reviewLine {
                        Text(verbatim: counts)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(card.title), \(card.reviewLine ?? "") 결과 보기")
    }

    private var close: some View {
        Button { controller.dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(DarvisOpacity.line.value)))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("결과 카드 닫기")
    }

    private func single(_ card: ResultCard.Card) -> some View {
        VStack(spacing: 0) {
            singleLine(card).frame(height: ResultCard.size.height)
            if card.showsStrip { strip(card) }
            if card.asksSpot { spotButtons }
        }
        .font(.body.weight(.medium))
        .darvisPadding(.leading, .roomy).darvisPadding(.trailing, .compact)
        .frame(width: ResultCard.size.width, height: card.height)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(DarvisTheme.notchSurface))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
    }

    private func strip(_ card: ResultCard.Card) -> some View {
        let strip = card.strip
        return HStack(spacing: DarvisSpace.compact.value) {
            ForEach(strip.pictures) { output in
                Button { TaskOutputThumbnails.open(output) } label: {
                    TaskOutputThumbnail(output: output, large: false)
                        .frame(width: ResultCard.stripThumb.width, height: ResultCard.stripThumb.height)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(output.kindWord) \(output.name) 열기")
            }
            if strip.more > 0 {
                Button { controller.open() } label: {
                    Text(verbatim: "+\(strip.more)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                        .frame(width: ResultCard.stripThumb.width, height: ResultCard.stripThumb.height)
                        .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(.white.opacity(DarvisOpacity.edge.value)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("결과 \(strip.more)개 더 보기")
            }
            Spacer(minLength: 0)
        }
        .frame(height: ResultCard.stripHeight, alignment: .top)
    }

    private var spotButtons: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            spotButton(Attention.okWord, answer: .ok)
            spotButton(Attention.problemWord, answer: .problem)
            Spacer(minLength: 0)
        }
        .frame(height: ResultCard.spotButtonsHeight, alignment: .top)
    }

    private func spotButton(_ title: String, answer: AttentionVerdict.Answer) -> some View {
        Button { controller.answer(answer) } label: {
            Text(verbatim: title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .darvisPadding(.horizontal, .regular)
                .frame(height: 26)
                .background(Capsule().fill(.white.opacity(answer == .ok ? 0.16 : 0.10)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func singleLine(_ card: ResultCard.Card) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Button { controller.open() } label: {
                HStack(spacing: DarvisSpace.compact.value) {
                    if let agent = card.agent { AgentGlyph(agent: agent) }
                    Image(systemName: card.success ? "checkmark" : "xmark")
                        .font(.body.weight(.medium))
                        .foregroundStyle(card.success ? DarvisTheme.success(for: .dark) : DarvisTheme.error(for: .dark))
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: DarvisSpace.compact.value) {
                            Text(verbatim: card.title)
                                .foregroundStyle(.white)
                                .lineLimit(1).truncationMode(.tail)
                            Text(verbatim: "· \(card.action)")
                                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                                .fixedSize()
                        }
                        if let review = card.reviewLine {
                            Text(verbatim: review)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((card.lookReason != nil || card.asksSpot ? "\(card.title), \(card.action)"
                                : card.success ? "\(card.title) 결과 보기" : "\(card.title) 실패, 확인") + (card.reviewLine.map { ", " + $0 } ?? ""))
            close
        }
    }
}
