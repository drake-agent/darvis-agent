#if os(macOS)
import SwiftUI
import DarvisCore

extension DarvisViewModel {
    package func startCodeTrace(_ request: CodeTraceRequest) async throws -> TaskRecord {
        guard let client else { throw DarvisError.unsupported("Mac 연결 없음") }
        let record = try await client.startCodeTrace(request)
        replaceTask(record)
        return record
    }
}

package struct CallCanvasCodeCard: Identifiable, Equatable, Sendable {
    package let app: UUID
    package let trace: UUID
    package let status: TaskStatus
    package let snippets: [CodeTraceSnippet]?
    package let error: String?
    package var id: UUID { app }

    package static func cards(in tasks: [TaskRecord], apps: [CallCanvasAppFrame]) -> [CallCanvasCodeCard] {
        let shown = Set(apps.map(\.id))
        var newest: [UUID: TaskRecord] = [:]
        for task in tasks {
            guard let app = task.traceOf, shown.contains(app) else { continue }
            if let current = newest[app], current.createdAt >= task.createdAt { continue }
            newest[app] = task
        }
        return apps.compactMap { app in
            newest[app.id].map { CallCanvasCodeCard(app: app.id, trace: $0.id, status: $0.status, snippets: $0.codeTrace, error: $0.error) }
        }
    }

    package static func place(frame: CGPoint) -> CGPoint {
        CGPoint(x: frame.x + CallCanvasNodeMetrics.appSize.width + CallCanvasNodeMetrics.columnGap, y: frame.y)
    }
}

struct CallCanvasCodeCardView: View {
    let card: CallCanvasCodeCard

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.caption).foregroundStyle(CallPalette.silver)
                Text("코드").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star)
                Spacer(minLength: 0)
                Text(card.status.title).font(.caption).foregroundStyle(CallCanvasTurnCard.tint(card.status))
            }
            content
        }
        .darvisPadding(.regular)
        .frame(width: CallCanvasNodeMetrics.codeCardWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        if card.status == .failed || card.status == .cancelled || card.status == .unknown {
            Text(card.error ?? card.status.title).font(.caption).foregroundStyle(CallPalette.red).lineLimit(3)
        } else if !card.status.isTerminal {
            Text("코드 찾는 중").font(.caption).foregroundStyle(CallPalette.dim)
        } else if let snippets = card.snippets, !snippets.isEmpty {
            ForEach(Array(snippets.enumerated()), id: \.offset) { _, snippet in entry(snippet) }
        } else {
            Text(CodeTrace.notFound).font(.caption).foregroundStyle(CallPalette.dim)
        }
    }

    private func entry(_ snippet: CodeTraceSnippet) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text("\(snippet.path):\(snippet.line)").font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(CallPalette.star).lineLimit(1).truncationMode(.middle)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(snippet.snippet.components(separatedBy: "\n").enumerated()), id: \.offset) { offset, line in
                    let number = snippet.start + offset
                    let target = number == snippet.line
                    HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                        Text(target ? "▸" : " ").foregroundStyle(CallPalette.corona)
                        Text("\(number)").foregroundStyle(CallPalette.dim)
                        Text(line).foregroundStyle(target ? CallPalette.star : CallPalette.silver).lineLimit(1)
                    }
                    .background(target ? CallPalette.corona.opacity(0.12) : .clear)
                }
            }
            .font(.system(.caption2, design: .monospaced))
            if !snippet.why.isEmpty {
                Text(snippet.why).font(.caption).foregroundStyle(CallPalette.corona).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
