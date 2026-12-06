import Foundation
import DarvisCore

public struct DasksChatCard: Equatable, Identifiable, Sendable {
    public enum Step: Int, CaseIterable, Sendable {
        case spec, build, pr, review
        public var word: String {
            switch self {
            case .spec: "스펙"
            case .build: "빌드"
            case .pr: "PR"
            case .review: "리뷰"
            }
        }
    }

    public let id: String
    public let title: String
    public let claimedBy: String?
    public let stage: String
    public let lit: Step?
    public let finished: Bool
    public let prNumber: Int?
    public let page: URL?

    public func isDone(_ step: Step) -> Bool {
        finished || (lit.map { step.rawValue < $0.rawValue } ?? false)
    }
}

public struct MacStatusRow: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case reading
        case connected(MacStatus)
        case noStatus
        case disconnected
    }
    public let id: UUID
    public let name: String
    public var state: State

    public var isConnected: Bool {
        switch state {
        case .connected, .noStatus: true
        case .reading, .disconnected: false
        }
    }
}

public struct MacStatusMac: Sendable {
    public let id: UUID
    public let name: String
    public let source: (any MacStatusSource)?
    public init(id: UUID, name: String, source: (any MacStatusSource)?) { self.id = id; self.name = name; self.source = source }
}

public enum PhoneChatStatusCards {
    public static let macStatusLimit: Duration = .seconds(5)

    private static let cardID = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9._-])([a-z0-9][a-z0-9-]{0,39})\.t-[a-z0-9][a-z0-9-]*"#)

    public static func dasksIDs(in text: String) -> [String] {
        guard text.contains(".t-") else { return [] }
        var seen = Set<String>(), ids: [String] = []
        for match in cardID.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            var id = String(text[range])
            while id.hasSuffix("-") { id.removeLast() }
            if seen.insert(id).inserted { ids.append(id) }
        }
        return ids
    }

    public static func dasksCards(answer: String, board cards: [String: DasksCard]?, estate: Bool, boardURL: URL) -> [DasksChatCard] {
        guard estate, let cards else { return [] }
        return dasksIDs(in: answer).compactMap { cards[$0].flatMap { dasksCard($0, board: boardURL) } }
    }

    public static func dasksCard(_ card: DasksCard, board: URL) -> DasksChatCard? {
        let lit: DasksChatCard.Step?, stage: String, finished: Bool
        switch card.status {
        case "todo":
            lit = .spec; finished = false
            stage = card.specState == "blocked" ? "막힘" : DasksChatCard.Step.spec.word
        case "doing": lit = .build; finished = false; stage = DasksChatCard.Step.build.word
        case "review":
            let ready = card.pr?.isEmpty == false && !card.prDraft
            lit = ready ? .review : .pr; finished = false; stage = (ready ? DasksChatCard.Step.review : .pr).word
        case "done": lit = nil; finished = true; stage = "끝"
        case "cancelled": lit = nil; finished = false; stage = "취소"
        default: return nil
        }
        let ko = card.titleKo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let claim = card.claimedBy?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return DasksChatCard(id: card.id, title: ko.isEmpty ? card.title : ko, claimedBy: claim.isEmpty ? nil : claim,
                             stage: stage, lit: lit, finished: finished, prNumber: prNumber(card.pr),
                             page: DasksRequests.cardPage(board, card: card.id))
    }

    public static func prNumber(_ pr: String?) -> Int? {
        guard let pr = pr?.trimmingCharacters(in: .whitespacesAndNewlines), !pr.isEmpty else { return nil }
        let tail = pr.split(separator: "/").last.map(String.init) ?? pr
        let digits = tail.hasPrefix("#") ? String(tail.dropFirst()) : tail
        guard let number = Int(digits), number > 0 else { return nil }
        return number
    }

    public static func asksMacStatus(_ question: String, macNames: [String]) -> Bool {
        let text = compact(question)
        guard text.contains("상태") || text.contains("어때") else { return false } // copy:prompt
        let words = ["맥", "mac", "studio", "원격 컴퓨터"] + macNames.map(compact).filter { !$0.isEmpty } // copy:prompt
        return words.contains(where: text.contains)
    }

    private static func compact(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    public static func readMacStatus(_ macs: [MacStatusMac], limit: Duration = macStatusLimit) async -> [MacStatusRow] {
        await withTaskGroup(of: (Int, MacStatusRow.State).self) { group in
            for (index, mac) in macs.enumerated() {
                group.addTask {
                    guard let source = mac.source else { return (index, .disconnected) }
                    let state = await withDeadline(limit, fallback: MacStatusRow.State.disconnected) {
                        do {
                            guard let status = try await source.macStatus() else { return .noStatus }
                            return status.isValid ? .connected(status) : .disconnected
                        } catch { return .disconnected }
                    }
                    return (index, state)
                }
            }
            var rows = macs.map { MacStatusRow(id: $0.id, name: $0.name, state: .reading) }
            for await (index, state) in group { rows[index].state = state }
            return rows
        }
    }

    public static func ramLine(_ status: MacStatus) -> String {
        "\(gigabytes(status.ramUsedBytes)) / \(gigabytes(status.ramTotalBytes)) GB"
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        let value = Double(bytes) / 1_000_000_000
        if value >= 100 { return String(Int(value.rounded())) }
        let tenth = (value * 10).rounded() / 10
        return tenth == tenth.rounded() ? String(Int(tenth)) : String(format: "%.1f", tenth)
    }

    public static func cpuLine(_ status: MacStatus) -> String { "\(Int(status.cpuPercent.rounded()))%" }
}

extension DarvisViewModel {
    static func chatQuestion(_ task: TaskRecord) -> String {
        task.messages.last(where: { $0.role == .user })?.text ?? task.prompt
    }

    static func chatAnswer(_ task: TaskRecord) -> String {
        if let result = task.result, !result.isEmpty { return result }
        return task.messages.last(where: { $0.role == .assistant })?.text ?? ""
    }

    public func showsMacStatusCard(_ task: TaskRecord) -> Bool {
        task.kind == .conversation && asksMacStatus(Self.chatQuestion(task))
    }

    public func asksMacStatus(_ question: String) -> Bool {
        guard question.contains("상") || question.contains("어") else { return false } // copy:prompt
        let macs = macStatusMacs()
        return !macs.isEmpty && PhoneChatStatusCards.asksMacStatus(question, macNames: macs.map(\.name))
    }

    package func readMacStatusCard(_ key: UUID) async {
        guard macStatusCards[key] == nil else { return }
        let macs = macStatusMacs()
        macStatusCards[key] = macs.map { MacStatusRow(id: $0.id, name: $0.name, state: .reading) }
        macStatusCards[key] = await PhoneChatStatusCards.readMacStatus(macs)
    }
}

#if os(iOS)
import SwiftUI

struct PhoneDasksChatCards: View {
    let answer: String
    let finishedTurn: UUID?
    @State private var live = DasksLiveModel.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    private var cards: [DasksChatCard] {
        PhoneChatStatusCards.dasksCards(answer: answer, board: live.boardCards, estate: live.enabled, boardURL: live.board)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(cards) { card($0) }
        }
        .task(id: [answer, finishedTurn?.uuidString ?? ""]) {
            await live.readBoardCards(naming: PhoneChatStatusCards.dasksIDs(in: answer), answer: finishedTurn, text: answer)
        }
    }

    private func card(_ card: DasksChatCard) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Text(verbatim: card.id).font(.caption.monospaced()).foregroundStyle(.darvisSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(verbatim: card.stage).font(.caption.weight(.semibold)).foregroundStyle(stageColor(card)).fixedSize()
            }
            Text(verbatim: card.title).font(.callout.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if let holder = card.claimedBy {
                Text(verbatim: holder).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1)
            }
            HStack(spacing: DarvisSpace.tight.value) {
                ForEach(DasksChatCard.Step.allCases, id: \.self) { step in stepCell(step, card: card) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("단계 \(card.stage)")
            HStack(spacing: DarvisSpace.compact.value) {
                if let number = card.prNumber {
                    Text(verbatim: "PR #\(number)").font(.caption.monospacedDigit()).foregroundStyle(.darvisSecondary)
                }
                Spacer(minLength: 0)
                if let page = card.page {
                    Button { openURL(page) } label: {
                        Text("보드 열기").font(.callout.weight(.semibold)).darvisPadding(.horizontal, .regular).frame(minHeight: DarvisTarget.minimum)
                    }
                    .buttonStyle(.darvisGlass(Capsule()))
                    .accessibilityLabel("\(card.id) 보드 열기")
                }
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
    }

    private func stepCell(_ step: DasksChatCard.Step, card: DasksChatCard) -> some View {
        let lit = card.lit == step, done = card.isDone(step)
        return VStack(spacing: DarvisSpace.tight.value) {
            Capsule()
                .fill(lit ? AnyShapeStyle(DarvisTheme.accent(for: scheme))
                      : done ? AnyShapeStyle(DarvisTheme.success(for: scheme)) : AnyShapeStyle(.quaternary))
                .frame(height: DarvisSpace.tight.value)
            Text(verbatim: step.word).font(.caption2.weight(lit ? .bold : .regular))
                .foregroundStyle(lit ? AnyShapeStyle(.primary) : AnyShapeStyle(.darvisSecondary))
        }
        .frame(maxWidth: .infinity)
    }

    private func stageColor(_ card: DasksChatCard) -> Color {
        if card.finished { return DarvisTheme.success(for: scheme) }
        if card.stage == "막힘" { return DarvisTheme.attention(for: scheme) }
        return card.lit == nil ? .secondary : DarvisTheme.accent(for: scheme)
    }
}

struct PhoneMacStatusCards: View {
    let model: DarvisViewModel
    let key: UUID
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(model.macStatusCards[key] ?? []) { card($0) }
        }
        .task(id: key) { await model.readMacStatusCard(key) }
    }

    private func card(_ row: MacStatusRow) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Image(systemName: "desktopcomputer").foregroundStyle(.darvisSecondary).accessibilityHidden(true)
                Text(verbatim: row.name).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                stateBadge(row)
            }
            switch row.state {
            case .connected(let status):
                meter("CPU", value: PhoneChatStatusCards.cpuLine(status), fraction: status.cpuPercent / 100)
                meter("RAM", value: PhoneChatStatusCards.ramLine(status),
                      fraction: Double(status.ramUsedBytes) / Double(max(status.ramTotalBytes, 1)))
            case .noStatus:
                Text("Mac 상태 미지원 · Darvis 업데이트 필요").font(.caption).foregroundStyle(.darvisSecondary)
            case .reading, .disconnected:
                EmptyView()
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func stateBadge(_ row: MacStatusRow) -> some View {
        switch row.state {
        case .reading:
            HStack(spacing: DarvisSpace.tight.value) {
                ProgressView().controlSize(.mini)
                Text("상태 읽는 중").font(.caption).foregroundStyle(.darvisSecondary)
            }
        case .connected, .noStatus, .disconnected:
            let on = row.isConnected
            HStack(spacing: DarvisSpace.tight.value) {
                Circle().fill(on ? DarvisTheme.success(for: scheme) : DarvisTheme.error(for: scheme))
                    .frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value).accessibilityHidden(true)
                Text(on ? "연결됨" : "끊김").font(.caption.weight(.semibold))
                    .foregroundStyle(on ? DarvisTheme.success(for: scheme) : DarvisTheme.error(for: scheme))
            }
            .fixedSize()
        }
    }

    private func meter(_ label: String, value: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(verbatim: label).font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
                Spacer(minLength: 0)
                Text(verbatim: value).font(.caption.monospacedDigit())
            }
            ProgressView(value: min(1, max(0, fraction))).tint(DarvisTheme.accent(for: scheme)).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
