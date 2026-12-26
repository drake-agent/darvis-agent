#if os(macOS)
import SwiftUI
import AppKit
import DarvisCore

private enum CanvasBrowserMetrics {
    static let statusDot: CGFloat = 6
    static let activeDot: CGFloat = 8
    static let iconButton: CGFloat = 24
    static let headerButton: CGFloat = 22
    static let navButton: CGFloat = 26
    static let stepIconWidth: CGFloat = 14
    static let cursorRing: CGFloat = 26
    static let hairline: CGFloat = 1
    static let urlFieldMin: CGFloat = 160
    static let urlFieldMax: CGFloat = 280
    static let launchBarMax: CGFloat = 520
    static let activityPanelWidth: CGFloat = 316
    static let activityScrollMax: CGFloat = 360
    static let activeShadowRadius: CGFloat = 18
    static let restingShadowRadius: CGFloat = 10
    static let toolbarOffset: CGFloat = 40
}

struct CanvasBrowserWorldLayer: View {
    @Bindable var workspace: CanvasBrowserWorkspace
    let scale: CGFloat
    var isStill: Bool = false

    @State private var activeNoteDrag: (id: UUID, translation: CGSize)?
    @State private var activeTileDrag: (id: UUID, translation: CGSize)?

    var body: some View {
        ZStack(alignment: .topLeading) {
            edgesLayer
            ForEach(workspace.notes) { note in
                let dragOffset = activeNoteDrag?.id == note.id ? activeNoteDrag?.translation ?? .zero : .zero
                let origin = CGPoint(x: note.origin.x + dragOffset.width, y: note.origin.y + dragOffset.height)
                CanvasBrowserNoteCard(note: note, onClose: { workspace.removeNote(note.id) })
                    .offset(x: origin.x, y: origin.y)
                    .gesture(
                        DragGesture(minimumDistance: 3)
                            .onChanged { value in
                                activeNoteDrag = (note.id, CGSize(width: value.translation.width / max(scale, 0.1),
                                                                  height: value.translation.height / max(scale, 0.1)))
                            }
                            .onEnded { value in
                                let delta = CGSize(width: value.translation.width / max(scale, 0.1),
                                                   height: value.translation.height / max(scale, 0.1))
                                workspace.moveNote(note.id, delta: delta)
                                activeNoteDrag = nil
                            }
                    )
                    .preference(key: CanvasWorldBoundsKey.self, value: CGRect(origin: origin, size: CanvasBrowserNote.size))
            }
            ForEach(workspace.tiles) { tile in
                let dragOffset = activeTileDrag?.id == tile.id ? activeTileDrag?.translation ?? .zero : .zero
                let origin = CGPoint(x: tile.origin.x + dragOffset.width, y: tile.origin.y + dragOffset.height)
                CanvasBrowserTileCard(
                    tile: tile,
                    workspace: workspace,
                    scale: scale,
                    isStill: isStill,
                    onDragChanged: { delta in activeTileDrag = (tile.id, delta) },
                    onDragEnded: { delta in
                        workspace.moveTile(tile.id, delta: delta)
                        activeTileDrag = nil
                    }
                )
                .offset(x: origin.x, y: origin.y)
                .preference(key: CanvasWorldBoundsKey.self,
                            value: CGRect(origin: origin,
                                          size: CGSize(width: tile.size.width,
                                                       height: tile.size.height + CanvasBrowserLayout.tileFooterHeight)))
            }
        }
    }

    private var edgesLayer: some View {
        let edges = workspace.edges
        let frames = currentFrames()
        return Canvas { context, _ in
            for edge in edges {
                guard let from = frames[edge.fromNodeID], let to = frames[edge.toNodeID] else { continue }
                let start = CGPoint(x: from.maxX, y: from.midY)
                let end = CGPoint(x: to.minX, y: to.midY)
                let dx = max(abs(end.x - start.x) * 0.45, 36)
                var path = Path()
                path.move(to: start)
                path.addCurve(to: end,
                              control1: CGPoint(x: start.x + dx, y: start.y),
                              control2: CGPoint(x: end.x - dx, y: end.y))
                context.stroke(path, with: .color(CallPalette.browserCursor.opacity(DarvisOpacity.half.value)),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 4]))
            }
        }
        .allowsHitTesting(false)
    }

    private func currentFrames() -> [String: CGRect] {
        var map: [String: CGRect] = [:]
        for note in workspace.notes {
            let d = activeNoteDrag?.id == note.id ? activeNoteDrag?.translation ?? .zero : .zero
            map[note.nodeID] = CGRect(x: note.origin.x + d.width, y: note.origin.y + d.height,
                                      width: CanvasBrowserNote.size.width, height: CanvasBrowserNote.size.height)
        }
        for tile in workspace.tiles {
            let d = activeTileDrag?.id == tile.id ? activeTileDrag?.translation ?? .zero : .zero
            map[tile.nodeID] = CGRect(x: tile.origin.x + d.width, y: tile.origin.y + d.height,
                                      width: tile.size.width, height: tile.size.height)
        }
        return map
    }
}

private struct CanvasBrowserNoteCard: View {
    let note: CanvasBrowserNote
    let onClose: () -> Void
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "sparkles")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(CallPalette.stickyInk.opacity(DarvisOpacity.secondary.value))
                Text("브라우저 지시")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(CallPalette.stickyInk.opacity(DarvisOpacity.secondary.value))
                Spacer(minLength: 0)
                if hovered {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(CallPalette.stickyInk.opacity(DarvisOpacity.secondary.value))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("메모 닫기")
                }
            }
            Text(note.prompt)
                .font(.callout.weight(.medium))
                .foregroundStyle(CallPalette.stickyInk)
                .lineSpacing(DarvisLeading.tight.value)
                .lineLimit(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .darvisPadding(.regular)
        .frame(width: CanvasBrowserNote.size.width, height: CanvasBrowserNote.size.height, alignment: .topLeading)
        .background(CallPalette.stickyFill)
        .darvisCorner(.control)
        .shadow(color: Color.black.opacity(DarvisOpacity.half.value), radius: 12, x: 0, y: 6)
        .onHover { hovered = $0 }
    }
}

private struct CanvasBrowserTileCard: View {
    let tile: CanvasBrowserTile
    @Bindable var workspace: CanvasBrowserWorkspace
    let scale: CGFloat
    let isStill: Bool
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: (CGSize) -> Void

    @State private var hovered = false
    @State private var editingURL = false
    @State private var urlDraft = ""
    @State private var resizeStart: CGSize?

    private var isSelected: Bool { workspace.selectedTileID == tile.id }
    private var showToolbar: Bool { hovered || isSelected || editingURL }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            ZStack(alignment: .topLeading) {
                webSurface
                if tile.needsLogin {
                    loginBanner
                }
                if let cursor = tile.cursor, tile.isActiveByAgent {
                    CanvasBrowserCursorOverlay(cursor: cursor, size: tile.size, animates: !isStill)
                }
                resizeHandle
            }
            .frame(width: tile.size.width, height: tile.size.height)
            .background(CallPalette.panelOpaque)
            .darvisCorner(.field)
            .overlay(
                RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: tile.isActiveByAgent || tile.needsLogin ? 2 : 1)
            )
            .shadow(color: shadowColor, radius: tile.isActiveByAgent ? CanvasBrowserMetrics.activeShadowRadius : CanvasBrowserMetrics.restingShadowRadius, x: 0, y: 6)
            .overlay(alignment: .topLeading) {
                toolbar
                    .offset(y: -CanvasBrowserMetrics.toolbarOffset)
                    .opacity(showToolbar ? 1 : 0)
                    .allowsHitTesting(showToolbar)
            }
            .onTapGesture {
                workspace.selectedTileID = tile.id
            }

            footer
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            onDragChanged(CGSize(width: value.translation.width / max(scale, 0.1),
                                                 height: value.translation.height / max(scale, 0.1)))
                        }
                        .onEnded { value in
                            onDragEnded(CGSize(width: value.translation.width / max(scale, 0.1),
                                               height: value.translation.height / max(scale, 0.1)))
                        }
                )
        }
        .onHover { hovered = $0 }
    }

    private var borderColor: Color {
        if tile.needsLogin { return CallPalette.corona }
        if tile.isActiveByAgent { return CallPalette.browserCursor }
        if isSelected { return CallPalette.browserCursor.opacity(DarvisOpacity.secondary.value) }
        return CallPalette.line
    }

    private var shadowColor: Color {
        if tile.isActiveByAgent { return CallPalette.browserCursor.opacity(DarvisOpacity.line.value) }
        return Color.black.opacity(DarvisOpacity.half.value)
    }

    private var toolbar: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            tileButton("chevron.left", label: "뒤로", disabled: !tile.canGoBack) {
                workspace.onTileBack?(tile.id)
            }
            tileButton("chevron.right", label: "앞으로", disabled: !tile.canGoForward) {
                workspace.onTileForward?(tile.id)
            }
            tileButton("arrow.clockwise", label: "새로고침", disabled: false) {
                workspace.onTileReload?(tile.id)
            }

            if editingURL {
                TextField("주소", text: $urlDraft)
                    .textFieldStyle(.plain)
                    .font(.caption.monospaced())
                    .foregroundStyle(CallPalette.star)
                    .frame(minWidth: CanvasBrowserMetrics.urlFieldMin, maxWidth: CanvasBrowserMetrics.urlFieldMax)
                    .onSubmit {
                        let target = urlDraft
                        editingURL = false
                        workspace.onTileNavigate?(tile.id, target)
                    }
            } else {
                Button {
                    urlDraft = tile.url.absoluteString
                    editingURL = true
                } label: {
                    Text(tile.host)
                        .font(.caption.monospaced())
                        .foregroundStyle(CallPalette.silver)
                        .lineLimit(1)
                        .darvisPadding(.horizontal, .compact)
                }
                .buttonStyle(.plain)
            }

            tileButton("arrow.up.left.and.arrow.down.right", label: "크게 보기", disabled: false) {
                workspace.focusedTileID = tile.id
            }
            tileButton("arrow.up.right.square", label: "브라우저에서 열기", disabled: false) {
                workspace.onTileOpenExternal?(tile.id)
            }
            tileButton("xmark", label: "타일 닫기", disabled: false) {
                workspace.onTileClose?(tile.id)
            }
        }
        .darvisPadding(.horizontal, .compact)
        .darvisPadding(.vertical, .tight)
        .background(Capsule().fill(CallPalette.panelOpaque))
        .overlay(Capsule().strokeBorder(CallPalette.line))
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    onDragChanged(CGSize(width: value.translation.width / max(scale, 0.1),
                                         height: value.translation.height / max(scale, 0.1)))
                }
                .onEnded { value in
                    onDragEnded(CGSize(width: value.translation.width / max(scale, 0.1),
                                       height: value.translation.height / max(scale, 0.1)))
                }
        )
    }

    @ViewBuilder
    private var webSurface: some View {
        if let preview = workspace.previewImages[tile.id] {
            Image(decorative: preview, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: tile.size.width, height: tile.size.height)
                .clipped()
        } else if let view = workspace.webViewProvider?(tile.id) {
            view
                .frame(width: tile.size.width, height: tile.size.height)
        } else {
            VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Circle().fill(CallPalette.browserCursor).frame(width: CanvasBrowserMetrics.activeDot, height: CanvasBrowserMetrics.activeDot)
                    Text(tile.title).font(.callout.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(tile.host).font(.caption.monospaced()).foregroundStyle(CallPalette.dim)
                }
                if let summary = tile.lastSummary {
                    Text(summary).font(.caption).foregroundStyle(CallPalette.silver)
                }
                Spacer(minLength: 0)
            }
            .darvisPadding(.roomy)
            .frame(width: tile.size.width, height: tile.size.height, alignment: .topLeading)
        }
    }

    private var loginBanner: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Image(systemName: "lock.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(CallPalette.corona)
            Text("로그인 필요 · 타일에서 로그인")
                .font(.caption.weight(.semibold))
                .foregroundStyle(CallPalette.star)
            Spacer(minLength: 0)
            Button {
                workspace.onResumeLogin?()
            } label: {
                Text("계속하기")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(CallPalette.onAccent)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(CallPalette.corona))
                    .contentShape(Capsule())
            }
            .buttonStyle(.darvisPress)
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
        .background(CallPalette.panelOpaque)
        .overlay(Rectangle().fill(CallPalette.corona.opacity(DarvisOpacity.half.value)).frame(height: CanvasBrowserMetrics.hairline), alignment: .bottom)
    }

    private var resizeHandle: some View {
        VStack {
            Spacer(minLength: 0)
            HStack {
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption2)
                    .foregroundStyle(CallPalette.dim)
                    .darvisPadding(.tight)
                    .background(Circle().fill(CallPalette.panelOpaque.opacity(DarvisOpacity.secondary.value)))
                    .opacity(showToolbar ? 1 : 0)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                let base = resizeStart ?? tile.size
                                resizeStart = base
                                let next = CGSize(
                                    width: base.width + value.translation.width / max(scale, 0.1),
                                    height: base.height + value.translation.height / max(scale, 0.1)
                                )
                                workspace.resizeTile(tile.id, to: next)
                            }
                            .onEnded { _ in resizeStart = nil }
                    )
            }
        }
        .darvisPadding(.tight)
    }

    private var footer: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Image(systemName: tile.isLoading ? "globe.badge.chevron.backward" : "globe")
                .font(.caption)
                .foregroundStyle(tile.isActiveByAgent ? CallPalette.browserCursor : CallPalette.dim)
            Text(tile.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(CallPalette.star)
                .lineLimit(1)
            Text("· \(tile.host)")
                .font(.caption)
                .foregroundStyle(CallPalette.dim)
                .lineLimit(1)
            Spacer(minLength: 0)
            if tile.isActiveByAgent {
                HStack(spacing: DarvisSpace.tight.value) {
                    Circle().fill(CallPalette.browserCursor).frame(width: CanvasBrowserMetrics.statusDot, height: CanvasBrowserMetrics.statusDot)
                    Text("에이전트 작업 중")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(CallPalette.browserCursor)
                }
            }
        }
        .frame(width: tile.size.width, height: CanvasBrowserLayout.tileFooterHeight, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            workspace.focusedTileID = tile.id
        }
    }

    private func tileButton(_ symbol: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(disabled ? CallPalette.dim.opacity(DarvisOpacity.disabled.value) : CallPalette.star)
                .frame(width: CanvasBrowserMetrics.iconButton, height: CanvasBrowserMetrics.iconButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct CanvasBrowserCursorOverlay: View {
    let cursor: CanvasBrowserCursorState
    let size: CGSize
    let animates: Bool

    var body: some View {
        let px = CGFloat(cursor.normalizedX) * size.width
        let py = CGFloat(cursor.normalizedY) * size.height
        ZStack(alignment: .topLeading) {
            if cursor.kind == .clicking || cursor.kind == .typing {
                Circle()
                    .stroke(CallPalette.browserCursor.opacity(DarvisOpacity.secondary.value), lineWidth: 2)
                    .frame(width: CanvasBrowserMetrics.cursorRing, height: CanvasBrowserMetrics.cursorRing)
                    .offset(x: px - CanvasBrowserMetrics.cursorRing / 2, y: py - CanvasBrowserMetrics.cursorRing / 2)
            }
            HStack(alignment: .top, spacing: DarvisSpace.tight.value) {
                CanvasBrowserPointerShape()
                    .fill(CallPalette.browserCursor)
                    .overlay(CanvasBrowserPointerShape().stroke(CallPalette.star, lineWidth: 1.4))
                    .frame(width: 18, height: 18) // design-ok:
                    .shadow(color: Color.black.opacity(DarvisOpacity.half.value), radius: 4, x: 0, y: 2)
                if let label = cursor.label, !label.isEmpty {
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(CallPalette.star)
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .hairline)
                        .background(Capsule().fill(CallPalette.panelOpaque))
                        .overlay(Capsule().strokeBorder(CallPalette.browserCursor.opacity(DarvisOpacity.half.value)))
                }
            }
            .offset(x: px, y: py)
        }
        .animation(animates ? .smooth(duration: 0.3) : nil, value: cursor.pulseID)
        .allowsHitTesting(false)
    }
}

private struct CanvasBrowserPointerShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        path.move(to: CGPoint(x: w * 0.14, y: h * 0.10))
        path.addLine(to: CGPoint(x: w * 0.88, y: h * 0.44))
        path.addLine(to: CGPoint(x: w * 0.54, y: h * 0.56))
        path.addLine(to: CGPoint(x: w * 0.42, y: h * 0.90))
        path.closeSubpath()
        return path
    }
}

struct CanvasBrowserLaunchBar: View {
    @Bindable var workspace: CanvasBrowserWorkspace
    var isStill: Bool = false
    @FocusState private var focused: Bool

    private var trimmed: String {
        workspace.barInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Image(systemName: "globe")
                .font(.callout)
                .foregroundStyle(focused ? CallPalette.browserCursor : CallPalette.dim)
            if isStill {
                Text(trimmed.isEmpty ? "주소 · 검색 · 브라우저 지시" : trimmed)
                    .font(.callout)
                    .foregroundStyle(trimmed.isEmpty ? CallPalette.dim : CallPalette.star)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("주소 · 검색 · 브라우저 지시", text: $workspace.barInput)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(CallPalette.star)
                    .focused($focused)
                    .onSubmit { submitDefault() }
            }
            if !trimmed.isEmpty || isStill {
                Button {
                    let input = trimmed
                    workspace.barInput = ""
                    workspace.onExplore?(input)
                } label: {
                    Label("열기", systemImage: "safari")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CallPalette.star)
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(CallPalette.line))
                }
                .buttonStyle(.plain)
                .help("캔버스에 브라우저 타일 열기")

                Button {
                    let input = trimmed
                    workspace.barInput = ""
                    workspace.onDo?(input)
                } label: {
                    Label("실행", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CallPalette.onAccent)
                        .darvisPadding(.horizontal, .regular)
                        .darvisPadding(.vertical, .tight)
                        .background(Capsule().fill(CallPalette.browserCursor))
                }
                .buttonStyle(.plain)
                .help("브라우저 에이전트 실행")
            }
            if workspace.hasContent {
                Button {
                    workspace.onClearAll?()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(CallPalette.dim)
                        .frame(width: CanvasBrowserMetrics.iconButton, height: CanvasBrowserMetrics.iconButton)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("브라우저 타일 비우기")
                .help("브라우저 타일 비우기")
            }
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
        .frame(maxWidth: CanvasBrowserMetrics.launchBarMax)
        .background(Capsule().fill(CallPalette.panelOpaque))
        .overlay(
            Capsule().strokeBorder(focused ? CallPalette.browserCursor : CallPalette.line,
                                   lineWidth: focused ? 1.5 : 1)
        )
        .shadow(color: Color.black.opacity(DarvisOpacity.half.value), radius: 14, x: 0, y: 6)
    }

    private func submitDefault() {
        let input = trimmed
        guard !input.isEmpty else { return }
        workspace.barInput = ""
        if CanvasBrowserURL.resolveAgentURL(input) != nil {
            workspace.onExplore?(input)
        } else {
            workspace.onDo?(input)
        }
    }
}

struct CanvasBrowserActivityPanel: View {
    @Bindable var workspace: CanvasBrowserWorkspace
    var frozenNow: Date?
    var isStill: Bool = false
    let onFocusTile: (UUID) -> Void

    var body: some View {
        if workspace.runState != .idle || !workspace.activity.isEmpty {
            if isStill {
                panel(now: frozenNow ?? Date())
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let now = frozenNow ?? context.date
                    panel(now: now)
                }
            }
        }
    }

    private func panel(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(now: now)
            if workspace.activityExpanded {
                Divider().overlay(CallPalette.line)
                if case .waitingForLogin(let tileID, let host, _) = workspace.runState {
                    loginStrip(tileID: tileID, host: host)
                    Divider().overlay(CallPalette.line)
                }
                activityBody
            }
        }
        .frame(width: CanvasBrowserMetrics.activityPanelWidth, alignment: .leading)
        .background(CallPalette.panel)
        .darvisCorner(.field)
        .overlay(
            RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                .strokeBorder(headerAccent.opacity(workspace.runState.isActive ? DarvisOpacity.half.value : DarvisOpacity.line.value))
        )
        .shadow(color: Color.black.opacity(DarvisOpacity.half.value), radius: 16, x: 0, y: 8)
    }

    private var headerAccent: Color {
        switch workspace.runState {
        case .idle: return CallPalette.dim
        case .running: return CallPalette.browserCursor
        case .waitingForLogin: return CallPalette.corona
        case .completed: return CallPalette.ok
        case .failed: return CallPalette.red
        case .cancelled: return CallPalette.dim
        }
    }

    private func header(now: Date) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            statusGlyph
            Text(workspace.runState.headline.isEmpty ? "브라우저 에이전트" : workspace.runState.headline)
                .font(.caption.weight(.semibold))
                .foregroundStyle(CallPalette.star)
                .lineLimit(1)
            let secs = workspace.runState.elapsedSeconds(now: now)
            if secs > 0 || workspace.runState.isActive {
                Text("\(secs)s")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(CallPalette.dim)
            }
            Spacer(minLength: 0)
            if workspace.runState.isActive && !workspace.autoFollow {
                Button {
                    workspace.autoFollow = true
                    if let active = workspace.tiles.first(where: \.isActiveByAgent)?.id ?? workspace.tiles.last?.id {
                        onFocusTile(active)
                    }
                } label: {
                    Text("따라가기")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(CallPalette.browserCursor)
                        .darvisPadding(.horizontal, .compact)
                        .darvisPadding(.vertical, .hairline)
                        .background(Capsule().fill(CallPalette.line))
                        .contentShape(Capsule())
                }
                .buttonStyle(.darvisPress)
            }
            if workspace.runState.isActive {
                Button {
                    workspace.onStop?()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption2)
                        .foregroundStyle(CallPalette.red)
                }
                .buttonStyle(.darvisIcon(size: CanvasBrowserMetrics.headerButton, hitWidth: CanvasBrowserMetrics.headerButton, hitHeight: CanvasBrowserMetrics.headerButton))
                .accessibilityLabel("멈춤")
                .help("브라우저 에이전트 멈춤")
            } else {
                Button {
                    workspace.clearActivity()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(CallPalette.dim)
                }
                .buttonStyle(.darvisIcon(size: CanvasBrowserMetrics.headerButton, hitWidth: CanvasBrowserMetrics.headerButton, hitHeight: CanvasBrowserMetrics.headerButton))
                .accessibilityLabel("활동 닫기")
            }
            Button {
                workspace.activityExpanded.toggle()
            } label: {
                Image(systemName: workspace.activityExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(CallPalette.dim)
            }
            .buttonStyle(.darvisIcon(size: CanvasBrowserMetrics.headerButton, hitWidth: CanvasBrowserMetrics.headerButton, hitHeight: CanvasBrowserMetrics.headerButton))
            .accessibilityLabel(workspace.activityExpanded ? "접기" : "펼치기")
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch workspace.runState {
        case .running:
            Circle().fill(CallPalette.browserCursor).frame(width: CanvasBrowserMetrics.activeDot, height: CanvasBrowserMetrics.activeDot)
        case .waitingForLogin:
            Image(systemName: "lock.fill").font(.caption2).foregroundStyle(CallPalette.corona)
        case .completed:
            Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(CallPalette.ok)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").font(.caption).foregroundStyle(CallPalette.red)
        case .cancelled, .idle:
            Circle().fill(CallPalette.dim).frame(width: CanvasBrowserMetrics.activeDot, height: CanvasBrowserMetrics.activeDot)
        }
    }

    private func loginStrip(tileID: UUID, host: String) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text("\(host) 로그인 후 계속")
                .font(.caption)
                .foregroundStyle(CallPalette.star)
            Spacer(minLength: 0)
            Button("타일 보기") { onFocusTile(tileID) }
                .buttonStyle(.darvisLink(small: true, tint: CallPalette.silver))
            Button { workspace.onResumeLogin?() } label: {
                Text("계속하기")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(CallPalette.onAccent)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(CallPalette.corona))
                    .contentShape(Capsule())
            }
            .buttonStyle(.darvisPress)
        }
        .darvisPadding(.horizontal, .regular)
        .darvisPadding(.vertical, .compact)
        .background(CallPalette.corona.opacity(DarvisOpacity.wash.value))
    }

    @ViewBuilder
    private var activityBody: some View {
        let rows = VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(workspace.activity) { entry in
                entryRow(entry).id(entry.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .darvisPadding(.regular)

        if isStill || workspace.activity.count <= 8 {
            rows
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    rows
                }
                .frame(maxHeight: CanvasBrowserMetrics.activityScrollMax)
                .onChange(of: workspace.activity.count) { _, _ in
                    if let last = workspace.activity.last?.id {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: CanvasBrowserActivityEntry) -> some View {
        switch entry {
        case .narration(_, let text, _):
            Text(text)
                .font(.caption)
                .foregroundStyle(CallPalette.silver)
                .lineSpacing(DarvisLeading.tight.value)
                .fixedSize(horizontal: false, vertical: true)
        case .step(_, _, let title, let detail, let status, let tileID, _):
            Button {
                if let tileID { onFocusTile(tileID) }
            } label: {
                HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                    stepIcon(status)
                        .frame(width: CanvasBrowserMetrics.stepIconWidth, alignment: .center)
                    VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                        Text(title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(CallPalette.star)
                            .lineLimit(2)
                        if let detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption2)
                                .foregroundStyle(CallPalette.dim)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(tileID == nil)
        }
    }

    @ViewBuilder
    private func stepIcon(_ status: CanvasBrowserActivityEntry.StepStatus) -> some View {
        switch status {
        case .running:
            if isStill {
                Circle().fill(CallPalette.browserCursor).frame(width: CanvasBrowserMetrics.statusDot, height: CanvasBrowserMetrics.statusDot)
            } else {
                ProgressView().controlSize(.mini)
            }
        case .done:
            Image(systemName: "checkmark")
                .font(.caption2.weight(.bold))
                .foregroundStyle(CallPalette.ok)
        case .failed:
            Image(systemName: "xmark")
                .font(.caption2.weight(.bold))
                .foregroundStyle(CallPalette.red)
        }
    }
}

struct CanvasBrowserFocusOverlay: View {
    @Bindable var workspace: CanvasBrowserWorkspace
    let tile: CanvasBrowserTile
    @State private var urlDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DarvisSpace.compact.value) {
                Button {
                    workspace.focusedTileID = nil
                } label: {
                    HStack(spacing: DarvisSpace.tight.value) {
                        Image(systemName: "chevron.left").font(.caption.weight(.semibold))
                        Text("캔버스로").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(CallPalette.star)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(CallPalette.line))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])

                navButton("chevron.left", label: "뒤로", disabled: !tile.canGoBack) { workspace.onTileBack?(tile.id) }
                navButton("chevron.right", label: "앞으로", disabled: !tile.canGoForward) { workspace.onTileForward?(tile.id) }
                navButton("arrow.clockwise", label: "새로고침", disabled: false) { workspace.onTileReload?(tile.id) }

                TextField("주소", text: $urlDraft)
                    .textFieldStyle(.plain)
                    .font(.caption.monospaced())
                    .foregroundStyle(CallPalette.star)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .background(Capsule().fill(CallPalette.line))
                    .onSubmit { workspace.onTileNavigate?(tile.id, urlDraft) }

                navButton("arrow.up.right.square", label: "브라우저에서 열기", disabled: false) { workspace.onTileOpenExternal?(tile.id) }
            }
            .darvisPadding(.horizontal, .regular)
            .darvisPadding(.vertical, .compact)
            .background(CallPalette.panelOpaque)
            .overlay(Rectangle().fill(CallPalette.line).frame(height: CanvasBrowserMetrics.hairline), alignment: .bottom)

            ZStack {
                if let view = workspace.webViewProvider?(tile.id) {
                    view
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CallPalette.space)
        }
        .onAppear { urlDraft = tile.url.absoluteString }
        .onChange(of: tile.url) { _, newURL in urlDraft = newURL.absoluteString }
    }

    private func navButton(_ symbol: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(disabled ? CallPalette.dim.opacity(DarvisOpacity.disabled.value) : CallPalette.star)
                .frame(width: CanvasBrowserMetrics.navButton, height: CanvasBrowserMetrics.navButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }
}
#endif
