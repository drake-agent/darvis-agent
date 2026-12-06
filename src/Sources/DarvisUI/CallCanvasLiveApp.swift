#if os(macOS)
import SwiftUI
import DarvisCore

package enum CanvasLiveAppAction: Equatable, Sendable {
    case open(UUID)
    case close
    case window(UUID)
    case pick(Bool)
    case edit(String, String)
    case note(String)
    case reset
    case send
    case dismissElement
}

struct CallCanvasLiveBar: View {
    let picking: Bool
    let onAction: (CanvasLiveAppAction) -> Void
    let id: UUID

    var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            barButton(picking ? "고르는 중" : "고르기", icon: "cursorarrow.rays", on: picking) { onAction(.pick(!picking)) }
                .help("요소 고르기")
            barButton("창으로 열기", icon: "arrow.up.forward.app", on: false) { onAction(.window(id)) }
            barButton("닫기", icon: "xmark", on: false) { onAction(.close) }
                .help("라이브 끄기")
        }
    }

    private func barButton(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(on ? CallPalette.onAccent : CallPalette.star)
                .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
                .background(Capsule().fill(on ? CallPalette.corona : CallPalette.star.opacity(DarvisOpacity.edge.value)))
                .overlay(Capsule().strokeBorder(on ? .clear : CallPalette.line))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct CallCanvasElementCard: View {
    let edit: CanvasElementEdit
    let image: CGImage?
    let refused: String?
    let onAction: (CanvasLiveAppAction) -> Void
    var still = false

    static let labels: [String: String] = [
        "color": "글자색", "background-color": "배경", "font-size": "글자 크기", "font-weight": "굵기",
        "padding": "안쪽 여백", "border-radius": "둥글기",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: "cursorarrow.rays").font(.caption).foregroundStyle(CallPalette.corona)
                Text("요소 · \(edit.tag)").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star)
                Spacer(minLength: 0)
                Button { onAction(.dismissElement) } label: {
                    Image(systemName: "xmark").font(.caption).foregroundStyle(CallPalette.silver)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("요소 카드 닫기")
            }
            if let image, image.width > 0, image.height > 0 {
                let width = CallCanvasNodeMetrics.elementCardWidth - DarvisSpace.regular.value * 2
                let height = min(CallCanvasNodeMetrics.elementPicture, width * CGFloat(image.height) / CGFloat(image.width))
                Image(decorative: image, scale: 2)
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(width: width, height: height, alignment: .leading)
                    .darvisCorner(.control)
            }
            Text(edit.selector).font(.system(.caption2, design: .monospaced)).foregroundStyle(CallPalette.dim)
                .lineLimit(1).truncationMode(.head)
            if let text = edit.text {
                field("글자", key: "text", example: text)
            }
            ForEach(CanvasElementEdit.properties, id: \.self) { key in
                field(Self.labels[key] ?? key, key: key, example: edit.original[key] ?? "")
            }
            CallCanvasElementField(label: "메모", key: "note", example: "버튼 더 크게", value: edit.note, refused: false, still: still) { _, value in
                onAction(.note(value))
            }
            HStack(spacing: DarvisSpace.compact.value) {
                Text(edit.changeLines.isEmpty ? "바뀐 것 없음" : "바뀐 것 \(edit.changeLines.count)개")
                    .font(.caption).foregroundStyle(CallPalette.dim)
                Spacer(minLength: 0)
                Button { onAction(.reset) } label: {
                    Text("되돌리기").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star)
                        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .hairline)
                        .background(Capsule().fill(CallPalette.star.opacity(DarvisOpacity.edge.value)))
                        .overlay(Capsule().strokeBorder(CallPalette.line))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(edit.edits.isEmpty)
                Button { onAction(.send) } label: {
                    Text("코드에 적용").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.onAccent)
                        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .hairline)
                        .background(Capsule().fill(edit.isEmpty ? CallPalette.dim : CallPalette.corona))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(edit.isEmpty)
                .help("이 변경을 만든 작업에 맡기기")
            }
        }
        .darvisPadding(.regular)
        .frame(width: CallCanvasNodeMetrics.elementCardWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.corona.opacity(DarvisOpacity.secondary.value)))
    }

    private func field(_ label: String, key: String, example: String) -> some View {
        CallCanvasElementField(label: label, key: key, example: example, value: edit.edits[key] ?? "", refused: refused == key, still: still) { key, value in
            onAction(.edit(key, value))
        }
    }
}

struct CallCanvasElementField: View {
    let label: String
    let key: String
    let example: String
    let value: String
    let refused: Bool
    var still = false
    let onCommit: (String, String) -> Void
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(label).font(.caption).foregroundStyle(CallPalette.dim)
                .frame(width: CallCanvasNodeMetrics.elementLabel, alignment: .leading)
            Group {
                if still {
                    Text(value.isEmpty ? example : value).foregroundStyle(value.isEmpty ? CallPalette.dim : CallPalette.star)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(example, text: $text).textFieldStyle(.plain).foregroundStyle(CallPalette.star)
                }
            }
                .font(.system(.caption, design: .monospaced))
                .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(CallPalette.star.opacity(DarvisOpacity.wash.value)))
                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous)
                    .strokeBorder(refused ? CallPalette.red : CallPalette.line))
                .onSubmit { onCommit(key, text) }
                .accessibilityLabel(label)
        }
        .onAppear { if !loaded { text = value; loaded = true } }
        .onChange(of: value) { _, new in if new != text { text = new } }
        .onChange(of: text) { _, new in if new != value { onCommit(key, new) } }
    }
}
#endif

#if os(macOS)
struct CanvasLiveApp {
    var id: UUID?
    var view: AnyView?
    var picking = false
    var element: CanvasElementEdit?
    var image: CGImage?
    var refused: String?
    var onAction: ((CanvasLiveAppAction) -> Void)?
    var still = false

    @MainActor init(_ call: CallWindowState) {
        still = call.isStill
        id = call.liveApp
        view = call.liveApp.flatMap { id in call.liveAppReady ? call.liveAppView?(id) : nil }
        picking = call.liveAppPicking
        element = call.canvasElement
        image = call.canvasElementImage
        refused = call.canvasElementRefused
        onAction = call.onLiveApp
    }

    init() {}
}

@MainActor
package struct CallLiveAppState {
    package var appPreviewsSeen: [UUID: URL] = [:]
    package var onOpenApp: ((UUID) -> Void)?
    package var liveApp: UUID?
    package var liveAppReady = false
    package var liveAppPicking = false
    package var liveAppView: ((UUID) -> AnyView?)?
    package var onLiveApp: ((CanvasLiveAppAction) -> Void)?
    package var canvasElement: CanvasElementEdit?
    package var canvasElementImage: CGImage?
    package var canvasElementRefused: String?
    package var canvasBrowser = CanvasBrowserWorkspace()
}

extension CallWindowState {
    package var appPreviewsSeen: [UUID: URL] { get { liveAppState.appPreviewsSeen } set { liveAppState.appPreviewsSeen = newValue } }
    package var onOpenApp: ((UUID) -> Void)? { get { liveAppState.onOpenApp } set { liveAppState.onOpenApp = newValue } }
    package var liveApp: UUID? { get { liveAppState.liveApp } set { liveAppState.liveApp = newValue } }
    package var liveAppReady: Bool { get { liveAppState.liveAppReady } set { liveAppState.liveAppReady = newValue } }
    package var liveAppPicking: Bool { get { liveAppState.liveAppPicking } set { liveAppState.liveAppPicking = newValue } }
    package var liveAppView: ((UUID) -> AnyView?)? { get { liveAppState.liveAppView } set { liveAppState.liveAppView = newValue } }
    package var onLiveApp: ((CanvasLiveAppAction) -> Void)? { get { liveAppState.onLiveApp } set { liveAppState.onLiveApp = newValue } }
    package var canvasElement: CanvasElementEdit? { get { liveAppState.canvasElement } set { liveAppState.canvasElement = newValue } }
    package var canvasElementImage: CGImage? { get { liveAppState.canvasElementImage } set { liveAppState.canvasElementImage = newValue } }
    package var canvasElementRefused: String? { get { liveAppState.canvasElementRefused } set { liveAppState.canvasElementRefused = newValue } }
    package var canvasBrowser: CanvasBrowserWorkspace { liveAppState.canvasBrowser }
}
#endif
