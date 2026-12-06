import Foundation
import SwiftUI
import DarvisCore

public struct AgentChatScreen: View {
    public static let title = "Darvis 대화"
    public static let minSize = CGSize(width: 420, height: 520)
    public static let openSize = CGSize(width: 1120, height: 760)
    static let sideBySide: CGFloat = 860
    static let listWidth: CGFloat = minSize.width

    private let model: DarvisViewModel
    private let focusedTaskID: UUID?
    @Bindable private var dasks: DasksTurnsModel
    @Bindable private var room: AgentRoomStore
    @Bindable private var offers: PlateOfferDesk
    private let canvas: WorkCanvasState
    private let canvasViewMode: CanvasViewMode?
    private let pages: @MainActor () -> [LivePage]

    public init(
        model: DarvisViewModel, focusedTaskID: UUID? = nil, dasks: DasksTurnsModel = .shared, room: AgentRoomStore? = nil,
        offers: PlateOfferDesk = .shared, canvas: WorkCanvasState? = nil, canvasViewMode: CanvasViewMode? = nil,
        pages: @escaping @MainActor () -> [LivePage] = { [] }
    ) {
        self.model = model
        self.focusedTaskID = focusedTaskID
        self.dasks = dasks
        self.room = room ?? AgentRoomStore()
        self.offers = offers
        self.canvas = canvas ?? WorkCanvasState()
        self.canvasViewMode = canvasViewMode
        self.pages = pages
    }

    public var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= Self.sideBySide && dasks.enabled
            ZStack {
                sky
                HStack(alignment: .top, spacing: DarvisSpace.roomy.value) {
                    VStack(spacing: 0) {
                        notchBar(wide: wide)
                        if room.showsCanvas { canvasPane } else if room.showsRoom { roomPane } else { conversation(wide: wide).dasksCovered(dasks.listOpen) }
                    }
                    .frame(maxWidth: 760)
                }
                .padding(.horizontal, wide ? DarvisSpace.loose.value : DarvisSpace.compact.value)
                .padding(.bottom, wide ? DarvisSpace.loose.value : DarvisSpace.compact.value)
                if dasks.listOpen {
                    DasksTurnPanel(model: dasks, onBack: { dasks.listOpen = false }, onAskAll: askFromTop)
                        .dasksGlass(radius: DarvisRadius.panel.value, floating: true)
                        .frame(maxWidth: wide ? Self.listWidth : .infinity)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .darvisPadding(.horizontal, .roomy).padding(.top, 72).darvisPadding(.bottom, .roomy)  // design-ok:
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: Self.minSize.width, minHeight: Self.minSize.height)
        .dasksPolling(dasks)
    }

    private func conversation(wide: Bool) -> some View {
        VStack(spacing: DarvisSpace.regular.value) {
            if dasks.enabled, let offer = offers.current {
                PlateOfferCard(desk: offers, offer: offer, compact: true).darvisPadding(.horizontal, .loose).darvisPadding(.top, .roomy)
            }
            if let turn = dasks.focused {
                VStack(spacing: 0) {
                    DasksDecisionCard(model: dasks, turn: turn, flat: true)
                    Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
                }
                .darvisPadding(.horizontal, .loose).darvisPadding(.top, .roomy)
            }
            DarvisConversationView(model: model, showsHeader: false, presentsPrompts: false, focusedTaskID: focusedTaskID)
                .environment(\.darvisChatWindow, true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .darvisPadding(.top, .section)
        .background(.ultraThinMaterial, in: Self.shape)
        .overlay(Self.shape.strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .padding(.top, -24)  // design-ok:
    }

    private var roomPane: some View {
        AgentRoomView(model: model, room: room)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .darvisPadding(.top, .section)
            .background(.ultraThinMaterial, in: Self.shape)
            .overlay(Self.shape.strokeBorder(.white.opacity(0.15), lineWidth: 1))
            .padding(.top, -24)  // design-ok:
    }

    private var canvasPane: some View {
        #if os(macOS)
        ChatCanvasView(model: model, pages: pages(), store: canvas, viewMode: canvasViewMode)
            .clipShape(Self.shape)
            .overlay(Self.shape.strokeBorder(.white.opacity(0.15), lineWidth: 1))
            .padding(.top, -24)  // design-ok:
        #else
        EmptyView()
        #endif
    }

    private enum Mode { case chat, room, canvas }

    private var mode: Mode { room.showsCanvas ? .canvas : room.showsRoom ? .room : .chat }

    private func modeButton(_ title: String, mode target: Mode) -> some View {
        let selected = mode == target
        return Button {
            room.showsRoom = target == .room
            room.showsCanvas = target == .canvas
        } label: {
            Text(title).font(.callout.weight(selected ? .medium : .regular))
                .lineLimit(1).fixedSize()
                .foregroundStyle(selected ? .primary : .secondary)
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                .background(Capsule().fill(selected ? DarvisTheme.cardFill(for: .dark) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static let shape = UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24, style: .continuous)

    @ViewBuilder private var sky: some View {
        #if os(macOS)
        CallPalette.space.ignoresSafeArea()
        #else
        DarvisTheme.screen(for: .dark).ignoresSafeArea()
        #endif
    }

    private func notchBar(wide: Bool) -> some View {
        HStack(spacing: DarvisSpace.regular.value) {
            CallFaceIcon(diameter: 26)
            if wide { Text("Darvis").font(.title3.weight(.medium)).lineLimit(1).fixedSize() }
            HStack(spacing: DarvisSpace.hairline.value) {
                modeButton("대화", mode: .chat)
                modeButton("방", mode: .room)
                #if os(macOS)
                modeButton("캔버스", mode: .canvas)
                #endif
                Button { model.onCall?() } label: {
                    Text("통화").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.onCall == nil)
                .accessibilityLabel("통화 시작")
            }
            .darvisPadding(.tight)
            .background(Capsule().fill(.white.opacity(0.08)))
            Spacer(minLength: 8)
            if wide, running > 0 {
                HStack(spacing: DarvisSpace.tight.value) {
                    ProgressView().controlSize(.mini)
                    Text("일하는 중 \(running)").font(.callout).foregroundStyle(.secondary)
                }
            }
            if dasks.enabled && !dasks.listOpen {
                DasksTurnsChip(model: dasks) { dasks.listOpen.toggle() }
            }
            #if os(macOS)
            if !DarvisProfile.isGuest {
                Button { NotificationCenter.default.post(name: LivePages.showRequest, object: nil) } label: {
                    Label("페이지", systemImage: "doc.text").labelStyle(DarvisAdaptiveLabelStyle(iconOnly: !wide))
                        .font(.callout).foregroundStyle(.secondary).help("Darvis 페이지")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Darvis 페이지 열기")
            }
            #endif
        }
        .foregroundStyle(.white)
        .darvisPadding(.horizontal, .loose)
        .frame(height: 58)
        .background(Color.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24, style: .continuous))
        .zIndex(1)
    }

    private var running: Int { model.tasks.filter { !$0.status.isTerminal }.count }

    private func askFromTop() {
        guard let first = dasks.turns.first else { return }
        dasks.focus(first)
        dasks.listOpen = false
        model.draft = dasks.askPrompt(first)
        model.send()
    }
}

private struct DarvisAdaptiveLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly { configuration.icon } else { Label(configuration) }
    }
}
