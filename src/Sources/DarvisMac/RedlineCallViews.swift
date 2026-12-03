import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

enum RedlineCallLayout {
    static let wing: CGFloat = 150  // design-ok:
    static let pillSize = CGSize(width: 340, height: 30)  // design-ok:
    static let columnSize = CGSize(width: 260, height: 230)  // design-ok:
    static let inset: CGFloat = 16  // design-ok:

    static func pillFrame(screen: CGRect, visible: CGRect, notch: CGSize?) -> CGRect {
        if let notch {
            let width = notch.width + 2 * wing
            return CGRect(x: (screen.midX - width / 2).rounded(), y: screen.maxY - notch.height, width: width, height: notch.height)
        }
        let menuBar = max(24, screen.maxY - visible.maxY)
        return CGRect(x: (screen.midX - pillSize.width / 2).rounded(), y: screen.maxY - menuBar - 6 - pillSize.height,
                      width: pillSize.width, height: pillSize.height)
    }

    static func columnFrame(visible: CGRect) -> CGRect {
        CGRect(x: visible.maxX - inset - columnSize.width, y: visible.minY + inset, width: columnSize.width, height: columnSize.height)
    }
}

struct RedlinePillView: View {
    var state: RedlineState
    let controller: RedlineController

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Circle().fill(DarvisTheme.redline).frame(width: 8, height: 8)  // design-ok:
                Text("리드라인").font(.callout.weight(.medium)).foregroundStyle(.white)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: state.notch.map { $0.width + DarvisSpace.regular.value } ?? DarvisSpace.compact.value)
            if state.waiting > 0 {
                Text(verbatim: "사진 \(state.waiting)").font(.caption).monospacedDigit().foregroundStyle(DarvisTheme.redlineSoft)
                    .accessibilityLabel("다음 말에 갈 사진 \(state.waiting)장")
            }
            button(state.mode == .pen ? "pencil" : "cursorarrow", label: state.mode == .pen ? "펜 · 누르면 커서" : "커서 · 누르면 펜") {
                controller.setMode(state.mode == .pen ? .cursor : .pen)
            }
            button("xmark", label: "리드라인 끝내기") { controller.endCall(notice: nil) }
        }
        .darvisPadding(.horizontal, .regular)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black, in: UnevenRoundedRectangle(bottomLeadingRadius: DarvisRadius.field.value,
                                                        bottomTrailingRadius: DarvisRadius.field.value, style: .continuous))
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.callout.weight(.medium)).foregroundStyle(.white)
                .frame(width: 24, height: 22)  // design-ok:
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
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
    let screen = CGRect(x: 0, y: 0, width: 1100, height: 640)
    let visible = CGRect(x: 0, y: 0, width: 1100, height: 608)
    let pill = RedlineCallLayout.pillFrame(screen: screen, visible: visible, notch: state.notch)
    let columnFrame = RedlineCallLayout.columnFrame(visible: visible)
    let scene = ZStack(alignment: .topLeading) {
        Color(white: 0.82)  // design-ok:
        RoundedRectangle(cornerRadius: DarvisRadius.control.value).fill(Color.white)
            .frame(width: 640, height: 400).offset(x: 120, y: 120)  // design-ok:
        RedlinePillView(state: state, controller: RedlineController.shared)
            .frame(width: pill.width, height: pill.height)
            .offset(x: pill.minX, y: screen.maxY - pill.maxY)
        RedlineColumnView(state: state)
            .frame(width: columnFrame.width, height: columnFrame.height)
            .offset(x: columnFrame.minX, y: screen.maxY - columnFrame.maxY)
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
