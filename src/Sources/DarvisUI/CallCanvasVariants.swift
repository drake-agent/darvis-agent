#if os(macOS)
import SwiftUI
import DarvisCore

package struct CallCanvasVariantRow: Identifiable, Equatable, Sendable {
    package struct Version: Identifiable, Equatable, Sendable {
        package let agent: CallCanvasAgent
        package let letter: String
        package let angle: String?
        package let state: CodingVariant.State
        package let app: CallCanvasAppFrame?
        package let result: String?
        package var id: UUID { agent.id }
    }
    package let id: UUID
    package let versions: [Version]

    package static func rows(in tasks: [TaskRecord], since: Date, seen: [UUID: URL] = [:]) -> [CallCanvasVariantRow] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let agents = CallCanvasAgent.agents(in: tasks, since: since).filter { byID[$0.id]?.codingVariant != nil }
        let apps = Dictionary(CallCanvasAppFrame.frames(in: tasks, since: since, seen: seen).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [UUID] = [], members: [UUID: [Version]] = [:]
        for agent in agents {
            guard let task = byID[agent.id], let variant = task.codingVariant, task.reviewOf == nil else { continue }
            if members[variant.group] == nil { order.append(variant.group) }
            let result = apps[task.id] == nil ? firstLine(task.result) : nil
            members[variant.group, default: []].append(Version(agent: agent, letter: variant.letter, angle: CodingVariant.angle(of: task),
                                                               state: variant.state, app: apps[task.id], result: result))
        }
        return order.map { CallCanvasVariantRow(id: $0, versions: (members[$0] ?? []).sorted { $0.letter < $1.letter }) }
    }

    package static func shown(_ rows: [CallCanvasVariantRow]) -> Set<UUID> { Set(rows.flatMap { $0.versions.map(\.id) }) }

    static func firstLine(_ text: String?) -> String? {
        let line = AppPreview.stripped(text)?.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { $0.count > AppPreview.noteLimit ? String($0.prefix(AppPreview.noteLimit - 1)) + "…" : $0 }
    }

    package static func scale(_ rows: [CallCanvasVariantRow], available: CGFloat) -> CGFloat {
        let metrics = CallCanvasNodeMetrics.self
        let widest = CGFloat(rows.map(\.versions.count).max() ?? 0)
        guard widest > 0, available > 0 else { return metrics.variantScale }
        let fit = (available - (widest - 1) * metrics.columnGap) / widest / metrics.agentSize.width
        return min(metrics.variantScale, max(metrics.variantScaleFloor, fit))
    }

    func height(_ scale: CGFloat) -> CGFloat {
        let metrics = CallCanvasNodeMetrics.self
        let below: CGFloat = versions.contains { $0.app != nil && $0.state != .folded } ? metrics.appSize.height * metrics.variantFrameScale
            : versions.contains { $0.result != nil && $0.state != .folded } ? metrics.variantResult : 0
        let node = versions.filter { $0.state != .folded }.map { metrics.agentHeight($0.agent) }.max() ?? metrics.agentIdle
        return (metrics.variantLabel + node + (below > 0 ? metrics.rowGap + below : 0)) * scale
    }

    package static func places(_ rows: [CallCanvasVariantRow], column: CGFloat, top: CGFloat,
                               scale: CGFloat = CallCanvasNodeMetrics.variantScale) -> [UUID: CGPoint] {
        let metrics = CallCanvasNodeMetrics.self
        var places: [UUID: CGPoint] = [:], y = top
        for row in rows {
            for (index, version) in row.versions.enumerated() {
                places[version.id] = CGPoint(x: column + CGFloat(index) * (metrics.agentSize.width * scale + metrics.columnGap), y: y)
            }
            y += row.height(scale) + metrics.section
        }
        return places
    }
}

struct CallCanvasVariantNode: View {
    let version: CallCanvasVariantRow.Version
    let shot: CallCanvasAppShot?
    let onOpen: (() -> Void)?
    var scale: CGFloat = CallCanvasNodeMetrics.variantScale

    var body: some View {
        if version.state == .folded {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(version.letter).font(.caption.weight(.bold)).foregroundStyle(CallPalette.dim)
                Text("접음").font(.caption).foregroundStyle(CallPalette.dim)
                if let angle = version.angle { Text(angle).font(.caption).foregroundStyle(CallPalette.dim).lineLimit(1) }
            }
            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
            .background(Capsule().fill(CallPalette.panelOpaque))
            .overlay(Capsule().strokeBorder(CallPalette.line))
            .accessibilityElement(children: .combine)
        } else {
            cell
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: CallCanvasNodeMetrics.agentSize.width * scale, alignment: .topLeading)
        }
    }

    private var cell: some View {
        let shrink = CallCanvasNodeMetrics.variantFrameScale
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                label
                CallCanvasAgentNode(agent: version.agent)
                if let app = version.app {
                    CallCanvasAppFrameNode(frame: app, shot: shot, onOpen: onOpen)
                        .scaleEffect(shrink, anchor: .topLeading)
                        .frame(width: CallCanvasNodeMetrics.appSize.width * shrink, height: CallCanvasNodeMetrics.appSize.height * shrink,
                               alignment: .topLeading)
                        .darvisPadding(.top, .compact)
                } else if let result = version.result {
                    Text(result).font(.caption).foregroundStyle(CallPalette.silver)
                        .lineLimit(2).frame(width: CallCanvasNodeMetrics.agentSize.width, alignment: .leading)
                }
        }
    }

    private var label: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(version.letter)
                .font(.callout.weight(.bold)).foregroundStyle(version.state == .picked ? CallPalette.onAccent : CallPalette.star)
                .frame(width: CallCanvasNodeMetrics.letterBadge, height: CallCanvasNodeMetrics.letterBadge)
                .background(Circle().fill(version.state == .picked ? CallPalette.ok : CallPalette.graphite))
            if let angle = version.angle { Text(angle).font(.caption).foregroundStyle(CallPalette.silver).lineLimit(1) }
            if version.state == .picked { Text("고름").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.ok) }
            if !version.agent.status.isTerminal {
                Text("\(version.agent.agent.title) · \(version.agent.now)").font(.caption2.weight(.semibold))
                    .foregroundStyle(version.agent.agent.canvasTint).lineLimit(1)
            }
        }
        .frame(height: CallCanvasNodeMetrics.variantLabel - DarvisSpace.compact.value, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
#endif
