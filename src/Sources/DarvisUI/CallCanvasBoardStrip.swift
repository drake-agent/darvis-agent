#if os(macOS)
import SwiftUI
import AppKit
import DarvisCore

package struct CallCanvasBoardContent {
    package let jobs: [TaskRecord]
    package let since: Date
    package let savedFrames: [UUID: URL]
    package let orphans: [CallCanvasBoardOrphans.Picture]
    private let board: CanvasBoard?
    private let pictures: [UUID: CGImage]

    package init(board: CanvasBoard?, tasks: [TaskRecord], since: Date, pictures: [UUID: CGImage]) {
        self.board = board
        self.pictures = pictures
        guard let board else {
            jobs = tasks; self.since = since; savedFrames = [:]; orphans = []
            return
        }
        let ids = Set(board.taskIDs)
        jobs = tasks.filter { ids.contains($0.id) }
        self.since = .distantPast
        let present = Set(jobs.map(\.id))
        savedFrames = board.pictures.filter { present.contains($0.key) }.compactMapValues(URL.init(string:))
        orphans = board.taskIDs.filter { !present.contains($0) }.compactMap { id in
            pictures[id].map { CallCanvasBoardOrphans.Picture(id: id, image: $0) }
        }
    }

    package func pages(_ all: [LivePage]) -> [LivePage] {
        guard let board else { return CallCanvasPages.pages(all, since: since) }
        let ids = Set(board.pageIDs)
        return all.filter { ids.contains($0.id) }.sorted { $0.created < $1.created }
    }

    package func shots(_ live: [UUID: CallCanvasAppShot]) -> [UUID: CallCanvasAppShot] {
        var shots = live
        for (id, image) in pictures where shots[id]?.image == nil {
            shots[id] = CallCanvasAppShot(image: image, failed: shots[id]?.failed ?? false)
        }
        return shots
    }
}

package struct CallCanvasBoardOrphans: View {
    package struct Picture: Identifiable {
        package let id: UUID
        package let image: CGImage
    }
    let pictures: [Picture]
    let top: CGFloat

    static func top(_ diagram: CanvasDiagram?) -> CGFloat { diagram == nil ? CallCanvasBoardMetrics.orphanTop : CallCanvasBoardMetrics.orphanTopUnderDiagram }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            ForEach(pictures) { picture in
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    Image(decorative: picture.image, scale: 1)
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(width: CallCanvasBoardMetrics.orphanWidth)
                        .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                    Text("작업 기록 없음").font(.caption).foregroundStyle(CallPalette.dim)
                }
                .darvisPadding(.compact)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
            }
        }
        .offset(x: CallCanvasMetrics.origin.x, y: top)
    }
}

enum CallCanvasBoardMetrics {
    static let orphanWidth: CGFloat = 320
    static let orphanTop: CGFloat = 1120
    static let orphanTopUnderDiagram: CGFloat = 1320
    static let openDot: CGFloat = 6
}

package struct CallCanvasBoardStrip: View {
    @Bindable var call: CallWindowState

    package init(call: CallWindowState) { self.call = call }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            if call.frozenNow == nil {
                ScrollView(.horizontal, showsIndicators: false) { row }
            } else {
                row.frame(maxWidth: .infinity, alignment: .leading).clipped()
            }
            if let note = call.canvasBoardNote {
                Text(note).font(.caption).foregroundStyle(CallPalette.corona)
                    .darvisPadding(.horizontal, .compact)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var row: some View {
        let layout = CanvasBoardStripLayout.make(call.canvasBoards, open: call.canvasBoard?.id, expanded: call.canvasBoardExpanded)
        return HStack(spacing: DarvisSpace.compact.value) {
            if let open = call.canvasBoard { chip(open, open: true) }
            ForEach(layout.sections, id: \.folder) { section in
                separator
                Text(section.title).font(.caption2).foregroundStyle(CallPalette.dim).lineLimit(1)
                ForEach(section.boards) { chip($0, open: false) }
                if section.more > 0 {
                    action("더 보기 \(section.more)", symbol: "ellipsis") { call.canvasBoardExpanded.insert(section.folder) }
                }
            }
            separator
            action("새 캔버스", symbol: "plus") { call.onBoardMake?() }
            action("전 캔버스", symbol: "arrow.uturn.backward") { call.onBoardPrevious?() }
        }
        .fixedSize(horizontal: true, vertical: false)
        .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
    }

    private var separator: some View {
        Rectangle().fill(CallPalette.line).frame(width: 1, height: 14)
    }

    private func chip(_ board: CanvasBoard, open: Bool) -> some View {
        let tied = call.canvasBoardTies.contains(board.id)
        return Button { call.onBoardOpen?(board.id) } label: {
            HStack(spacing: DarvisSpace.tight.value) {
                if open {
                    Circle().fill(CallPalette.run).frame(width: CallCanvasBoardMetrics.openDot, height: CallCanvasBoardMetrics.openDot)
                }
                Text(board.name).font(open ? .caption.weight(.semibold) : .caption)
                    .foregroundStyle(open ? CallPalette.star : CallPalette.silver).lineLimit(1)
            }
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
            .background(Capsule().fill(open ? CallPalette.line : Color.clear))
            .overlay(Capsule().strokeBorder(tied ? CallPalette.corona : CallPalette.line, lineWidth: tied ? 2 : 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(open)
        .accessibilityLabel(open ? "\(board.name) · 열린 캔버스" : "\(board.name) 캔버스 열기")
    }

    private func action(_ title: String, symbol: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(CallPalette.silver).lineLimit(1)
                .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
#endif
