import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

enum RedlineCallLayout {
    static let wing: CGFloat = 150  // design-ok:
    static let barSize = CGSize(width: 540, height: 46)  // design-ok:
    static let pillSize = barSize
    static let columnSize = CGSize(width: 260, height: 230)  // design-ok:
    static let inset: CGFloat = 16  // design-ok:

    static func barFrame(visible: CGRect) -> CGRect {
        let width = min(barSize.width, max(280, visible.width - 2 * inset))
        return CGRect(x: (visible.midX - width / 2).rounded(), y: visible.minY + inset,
                      width: width, height: barSize.height)
    }

    static func pillFrame(screen _: CGRect, visible: CGRect, notch _: CGSize?) -> CGRect {
        barFrame(visible: visible)
    }

    static func columnFrame(visible: CGRect) -> CGRect {
        CGRect(x: visible.maxX - inset - columnSize.width, y: visible.minY + inset, width: columnSize.width, height: columnSize.height)
    }
}

struct RedlinePillView: View {
    var state: RedlineState
    let controller: RedlineController

    private var activeCardSay: String? {
        guard let card = state.card, !card.isEmpty else { return nil }
        return card
    }

    private var activeCountdown: String? {
        guard let countdown = state.cardCountdown, !countdown.isEmpty else { return nil }
        return countdown
    }

    private var liveLine: String {
        if let say = activeCardSay { return say }
        if let notice = state.notice, !notice.isEmpty { return notice }
        if let last = state.column.last {
            if let detail = last.detail, !detail.isEmpty { return "\(last.words) · \(detail)" }
            return last.words
        }
        return state.mode == .pen ? "표시하면서 말하기" : "뒤 화면 클릭 가능 · 말하면 바로 전달"
    }

    private var chipText: String {
        if state.waiting > 0 { return "사진 \(state.waiting)" }
        if state.screenCaptureDenied { return "권한 없음" }
        return state.mode == .pen ? "펜" : "커서"
    }

    var body: some View {
        let penOn = state.mode == .pen
        HStack(spacing: DarvisSpace.compact.value) {
            CallFaceIcon(diameter: 26) // design-ok:
                .accessibilityHidden(true)

            HStack(spacing: DarvisSpace.tight.value) {
                Circle()
                    .fill(state.screenCaptureDenied && state.waiting == 0
                          ? DarvisTheme.attention(for: .dark)
                          : (penOn ? DarvisTheme.redline : Color.white.opacity(DarvisOpacity.secondary.value)))
                    .frame(width: 6, height: 6) // design-ok:
                Text(verbatim: chipText)
                    .darvisFont(.caption, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(state.screenCaptureDenied && state.waiting == 0
                                     ? DarvisTheme.attention(for: .dark)
                                     : (penOn ? DarvisTheme.redlineSoft : .white))
            }
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .tight)
            .background(Capsule().fill(penOn ? DarvisTheme.redline.opacity(DarvisOpacity.line.value) : .white.opacity(DarvisOpacity.edge.value)))
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel(state.waiting > 0 ? "다음 말에 갈 사진 \(state.waiting)장"
                                : (state.screenCaptureDenied ? "화면 기록 권한 없음 · 말만 전달" : chipText))

            HStack(spacing: DarvisSpace.compact.value) {
                Text(verbatim: liveLine)
                    .darvisFont(.callout)
                    .foregroundStyle(activeCardSay != nil ? .white : .white.opacity(DarvisOpacity.secondary.value))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if activeCardSay != nil {
                    Text(verbatim: activeCountdown.map { "\($0) · 취소" } ?? "취소")
                        .darvisFont(.caption, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(DarvisTheme.redlineSoft)
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .hairline)
                        .background(Capsule().fill(DarvisTheme.redline.opacity(DarvisOpacity.line.value)))
                        .fixedSize()
                        .layoutPriority(1)
                        .accessibilityLabel(activeCountdown.map { "\($0) · 취소라고 하면 멈춤" } ?? "취소라고 하면 멈춤")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: DarvisSpace.hairline.value) {
                modeSegment(.pen, symbol: "pencil", label: "펜 · 그리기")
                modeSegment(.cursor, symbol: "cursorarrow", label: "커서 · 뒤 화면 클릭")
            }
            .darvisPadding(.hairline)
            .background(Capsule().fill(.white.opacity(DarvisOpacity.wash.value)))
            .fixedSize()

            Button("통화로") { controller.endCall(notice: nil) }
                .buttonStyle(.plain)
                .darvisFont(.caption, weight: .medium)
                .foregroundStyle(.white)
                .darvisPadding(.horizontal, .compact)
                .frame(height: 28) // design-ok:
                .background(Capsule().fill(.white.opacity(DarvisOpacity.wash.value)))
                .overlay(Capsule().strokeBorder(.white.opacity(DarvisOpacity.edge.value), lineWidth: 1))
                .fixedSize()
                .help("리드라인 끝내고 통화로 돌아가기 · ⌃⌥L")
                .accessibilityLabel("리드라인 끝내고 통화로 돌아가기")

            Button { CallWindowController.shared.close() } label: {
                Image(systemName: "phone.down.fill")
                    .darvisFont(.caption, weight: .semibold)
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28) // design-ok:
                    .background(Circle().fill(DarvisTheme.redline))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("통화 끝내기")
            .accessibilityLabel("통화 끝내기")
        }
        .darvisPadding(.horizontal, .compact)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DarvisTheme.notchCanvas, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                penOn ? DarvisTheme.redline.opacity(DarvisOpacity.half.value) : .white.opacity(DarvisOpacity.edge.value),
                lineWidth: 1
            )
        )
    }

    private func modeSegment(_ mode: RedlineController.Mode, symbol: String, label: String) -> some View {
        let active = state.mode == mode
        let fill: Color = active
            ? (mode == .pen ? DarvisTheme.redline.opacity(DarvisOpacity.disabled.value) : .white.opacity(DarvisOpacity.line.value * 2))
            : .clear
        let ink: Color = active
            ? (mode == .pen ? DarvisTheme.redlineSoft : .white)
            : .white.opacity(DarvisOpacity.half.value)
        return Button { controller.setMode(mode) } label: {
            Image(systemName: symbol)
                .darvisFont(.caption, weight: .medium)
                .foregroundStyle(ink)
                .frame(width: 26, height: 24) // design-ok:
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct RedlineColumnView: View {
    var state: RedlineState

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if let notice = state.notice {
                Text(verbatim: notice).font(.caption).foregroundStyle(.white.opacity(0.7))
            }
            if let card = state.card {
                Text(verbatim: "\(card) · 취소라고 하면 멈춤").font(.caption.weight(.medium)).foregroundStyle(DarvisTheme.redlineSoft)
                    .lineLimit(2)
            }
            ForEach(state.column, id: \.id) { (line: RedlineCallLine) in
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(verbatim: line.words).font(.callout).foregroundStyle(.white).lineLimit(2)
                    if let detail = line.detail {
                        Text(verbatim: detail).font(.caption)
                            .foregroundStyle(isSent(line) ? DarvisTheme.success(for: .dark) : Color.white.opacity(0.6))
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if state.column.isEmpty {
                Text("말하면서 표시").font(.caption).foregroundStyle(.white.opacity(0.6))
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("리드라인 기록")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func isSent(_ line: RedlineCallLine) -> Bool {
        if case .sent = line.outcome { return true }
        return false
    }
}

@MainActor
func renderRedlineCall(to directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let state = RedlineState()
    state.reset(target: nil)
    state.inCall = true
    state.waiting = 1
    state.notch = CGSize(width: 185, height: 32)  // design-ok:
    var column = RedlineCallColumn()
    column.add("이 탭들 좀 더 크게 해 줘", outcome: .sent(job: "2", pictures: [1]))
    column.add("지금 몇 시야", outcome: .kept(pictures: [2]))
    column.add("여기 줄 간격 너무 넓어", outcome: .sent(job: "2", pictures: [2, 3]))
    state.column = column.lines
    state.card = "2번 작업(UI 정리)에 보낼게요"  // copy:voice
    state.cardCountdown = "2초 뒤 보내요"  // copy:voice
    let screen = CGRect(x: 0, y: 0, width: 1100, height: 640)
    let visible = CGRect(x: 0, y: 0, width: 1100, height: 608)
    let bar = RedlineCallLayout.barFrame(visible: visible)
    let scene = ZStack(alignment: .topLeading) {
        Color(white: 0.82)  // design-ok:
        RoundedRectangle(cornerRadius: DarvisRadius.control.value).fill(Color.white)
            .frame(width: 640, height: 400).offset(x: 120, y: 100)  // design-ok:
        RedlinePillView(state: state, controller: RedlineController.shared)
            .frame(width: bar.width, height: bar.height)
            .offset(x: bar.minX, y: screen.maxY - bar.maxY)
    }
    .frame(width: screen.width, height: screen.height)
    .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: scene)
    renderer.scale = 2
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw PanelCheckError.failed("redline call did not render")
    }
    let url = directory.appendingPathComponent("redline-call.png")
    try png.write(to: url)
    print("DARVIS_REDLINE_CALL_RENDER_OK: \(url.lastPathComponent) \(image.width)×\(image.height)")
}
