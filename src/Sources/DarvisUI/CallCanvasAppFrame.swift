#if os(macOS)
import SwiftUI
import DarvisCore

package struct CallCanvasAppFrame: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let url: URL
    package let agent: CodingAgent
    package let status: TaskStatus
    package let note: String?
    package let review: String?
    package let reviewFindings: Bool

    package static var bar: CGFloat { CallCanvasNodeMetrics.grab + 1 }

    package static func frames(in tasks: [TaskRecord], since: Date, seen: [UUID: URL] = [:]) -> [CallCanvasAppFrame] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return CallCanvasAgent.agents(in: tasks, since: since).compactMap { agent in
            guard let task = byID[agent.id], let url = task.previewURL ?? seen[task.id] else { return nil }
            return CallCanvasAppFrame(id: task.id, url: url, agent: task.kind.agent, status: task.status, note: AppPreview.note(task),
                                      review: task.crossReview == nil ? nil : CrossReview.shownLine(task),
                                      reviewFindings: task.crossReview?.state == .findings)
        }
    }

    package static func places(_ frames: [CallCanvasAppFrame], tops: [UUID: CGFloat], column: CGFloat, pagesShown: Bool) -> [UUID: CGPoint] {
        let metrics = CallCanvasNodeMetrics.self
        let x = column + metrics.agentSize.width + metrics.columnGap + (pagesShown ? metrics.pageSize.width + metrics.columnGap : 0)
        var places: [UUID: CGPoint] = [:]
        var bottom = -CGFloat.infinity
        for frame in frames {
            let row = tops[frame.id] ?? CallCanvasMetrics.origin.y
            let y = max(row, bottom + metrics.rowGap)
            places[frame.id] = CGPoint(x: x, y: y)
            bottom = y + metrics.appSize.height
        }
        return places
    }
}

extension CallCanvasAppFrame {
    package static func address(_ url: URL) -> String { CallCanvasAppFrameNode.address(url) }

    package static func seenPreviews(_ seen: [UUID: URL], tasks: [TaskRecord], since: Date) -> [UUID: URL] {
        var seen = seen
        for task in tasks where task.kind.isCodingAgent && task.createdAt >= since {
            if let url = task.previewURL { seen[task.id] = url }
        }
        return seen
    }
}

package struct CallCanvasAppShot {
    package var image: CGImage?
    package var failed: Bool
    package init(image: CGImage?, failed: Bool) { self.image = image; self.failed = failed }
}

struct CallCanvasAppFrameNode: View {
    let frame: CallCanvasAppFrame
    let shot: CallCanvasAppShot?
    let onOpen: (() -> Void)?
    var liveOn = false
    var live: AnyView? = nil
    var picking = false
    var onLive: ((CanvasLiveAppAction) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(CallPalette.line).frame(height: 1)
            if liveOn {
                Group {
                    if let live { live } else { screen.overlay { Text("불러오는 중").font(.callout).foregroundStyle(CallPalette.dim) } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                screen
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .contentShape(Rectangle())
                    .onTapGesture { onOpen?() }
                    .help("앱 실행")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("앱 실행 · \(frame.url.absoluteString)")
                    .accessibilityAction { onOpen?() }
            }
        }
        .frame(width: CallCanvasNodeMetrics.appSize.width, height: CallCanvasNodeMetrics.appSize.height, alignment: .topLeading)
        .background(CallPalette.panelOpaque)
        .darvisCorner(.field)
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
            .strokeBorder(liveOn ? CallPalette.corona.opacity(picking ? 1 : DarvisOpacity.secondary.value)
                          : frame.status.isTerminal ? CallPalette.line : frame.agent.canvasTint.opacity(0.6), lineWidth: liveOn ? 2 : 1))
        .overlay(alignment: .topTrailing) { if !liveOn { bubble } }
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle().fill(frame.agent.canvasTint).frame(width: 8, height: 8)
            Text(frame.agent.title).font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star)
            Text(Self.address(frame.url)).font(.system(.caption, design: .monospaced)).foregroundStyle(CallPalette.dim)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if liveOn, let onLive {
                CallCanvasLiveBar(picking: picking, onAction: onLive, id: frame.id)
            } else {
                Image(systemName: "play.rectangle").font(.caption).foregroundStyle(CallPalette.silver)
            }
        }
        .darvisPadding(.horizontal, .regular)
        .frame(height: CallCanvasNodeMetrics.grab)
        .background(CallPalette.star.opacity(0.05))
    }

    static func address(_ url: URL) -> String {
        url.isFileURL ? url.lastPathComponent : url.absoluteString.replacingOccurrences(of: "http://", with: "")
    }

    @ViewBuilder private var screen: some View {
        if let image = shot?.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .bottomLeading) { if shot?.failed == true { failedLabel.darvisPadding(.regular) } }
        } else if shot?.failed == true {
            failedLabel
        } else {
            Text("불러오는 중").font(.callout).foregroundStyle(CallPalette.dim)
        }
    }

    private var failedLabel: some View {
        Text("화면 불러오기 실패")
            .font(.callout).foregroundStyle(CallPalette.star)
            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
            .background(Capsule().fill(CallPalette.panelOpaque))
    }

    @ViewBuilder private var bubble: some View {
        if frame.note != nil || frame.review != nil {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                if let note = frame.note {
                    Text(note).font(.caption).foregroundStyle(CallPalette.star)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                if let review = frame.review {
                    Text(review).font(.caption.weight(.semibold))
                        .foregroundStyle(frame.reviewFindings ? CallPalette.corona : CallPalette.silver)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: CallCanvasNodeMetrics.noteWidth, alignment: .leading)
            .darvisPadding(.regular)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                .strokeBorder(frame.reviewFindings ? CallPalette.corona.opacity(0.7) : CallPalette.line))
            .darvisPadding(.trailing, .regular)
            .offset(y: CallCanvasNodeMetrics.grab + DarvisSpace.regular.value)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        }
    }
}
#endif
