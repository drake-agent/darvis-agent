import Foundation
import DarvisCore

extension DarvisViewModel {
    public func showsPRCards(_ task: TaskRecord) -> Bool {
        guard task.kind.isCodingAgent, task.agentConversation != true else { return false }
        return isDemo ? previewPRCard?.id == task.id : supportsPRCards
    }

    static let prCardRefresh: TimeInterval = 60
    static let prCardSettledRefresh: TimeInterval = 300

    package func refreshPRCards(_ task: TaskRecord, force: Bool = false) async {
        let now = Date()
        if !force, let last = prCardReads[task.id], last.updated == task.updatedAt {
            guard Self.hasOpenPR(prCards[task.id]), now.timeIntervalSince(last.at) >= Self.prCardRefresh else { return }
        }
        if !force, let existing = prCardInFlight[task.id] {
            await existing.value
            return
        }
        prCardReads[task.id] = (now, task.updatedAt)
        if isDemo {
            prCards[task.id] = Self.previewPRCardDetail(task.id, red: previewPRCard?.red == true)
            return
        }
        guard let remoteClient else { return }
        let id = task.id
        let job = Task { @MainActor [weak self] in
            defer { self?.prCardInFlight[id] = nil }
            guard let detail = try? await remoteClient.taskDetail(id) else { return }
            self?.prCards[id] = detail
        }
        prCardInFlight[id] = job
        await job.value
    }

    static func hasOpenPR(_ detail: TaskDetail?) -> Bool {
        detail?.prs.contains { $0.state == .open || $0.state == .draft } == true
    }

    static func ciRunning(_ detail: TaskDetail?) -> Bool {
        detail?.prs.contains { pr in
            (pr.state == .open || pr.state == .draft) && (pr.running > 0 || pr.lanes?.contains { $0.state == .running } == true)
        } == true
    }

    package func rerunTaskCI(_ id: UUID, repo: String, number: Int, head: String) async -> TaskCIRerunOutcome {
        if isDemo { return .refused(Self.previewOnly) }
        guard let remoteClient else { return .unconfirmed }
        do { return try await remoteClient.rerunCI(taskID: id, repo: repo, number: number, headSHA: head) } catch { return .unconfirmed }
    }

    static func previewPRCardDetail(_ id: UUID, red: Bool) -> TaskDetail {
        var detail = previewTaskDetail(id)
        guard var pr = detail.prs.first else { return detail }
        pr.title = "darvis.t-search-tidy: 검색 화면 정리" // copy:fixture
        pr.additions = 30
        pr.deletions = 8
        pr.commitCount = 3
        pr.review = red ? nil : "리뷰 통과" // copy:fixture
        pr.lanes = TaskCILane.letters.map { letter in
            red && letter == "D" ? TaskCILane(letter: letter, state: .failed, modes: ["--inactivity"]) : TaskCILane(letter: letter, state: .passed)
        }
        pr.ciFailed = red
        if red { pr.passed = 1; pr.failed = 1 }
        detail.prs = [pr]
        return detail
    }
}

#if os(iOS)
import SwiftUI

struct PhonePRCards: View {
    let model: DarvisViewModel
    let task: TaskRecord

    @State private var rerunning: String?
    @State private var toast: String?
    @Environment(\.colorScheme) private var scheme

    private var prs: [TaskPRDetail] { (model.prCards[task.id]?.prs ?? []).filter { !$0.unavailable } }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(prs) { pr in
                prCard(pr)
                if pr.showsCICard { ciCard(pr) }
            }
            if let toast {
                Text(verbatim: toast)
                    .font(.callout.weight(.medium))
                    .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .compact)
                    .darvisGlass(in: Capsule())
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .task(id: task.updatedAt) {
            await model.refreshPRCards(task)
            while !Task.isCancelled, DarvisViewModel.hasOpenPR(model.prCards[task.id]) {
                let running = DarvisViewModel.ciRunning(model.prCards[task.id])
                try? await Task.sleep(for: .seconds(running ? DarvisViewModel.prCardRefresh : DarvisViewModel.prCardSettledRefresh))
                guard !Task.isCancelled else { return }
                await model.refreshPRCards(task)
            }
        }
    }

    private func prCard(_ pr: TaskPRDetail) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Text(verbatim: "#\(pr.number)").font(.callout.weight(.semibold).monospacedDigit())
                if let scope = pr.scope {
                    Text(verbatim: scope).font(.caption.monospaced()).foregroundStyle(.darvisSecondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if let state = pr.state { stateBadge(state) }
            }
            if let title = pr.shortTitle {
                Text(verbatim: title).font(.callout.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DarvisSpace.compact.value) { counts(pr) }
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) { counts(pr) }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.darvisSecondary)
            if let lanes = pr.lanes, lanes.count == TaskCILane.letters.count {
                HStack(spacing: DarvisSpace.tight.value) {
                    ForEach(lanes) { lane in laneSquare(lane, labeled: true) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.lanesLabel(lanes))
            } else {
                checksLine(pr)
            }
            if let review = pr.review {
                Text(verbatim: review).font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func counts(_ pr: TaskPRDetail) -> some View {
        if let added = pr.additions, let removed = pr.deletions { LineCounts(added: added, removed: removed) }
        Text("파일 \(pr.fileCount)")
        if let commits = pr.commitCount { Text("커밋 \(commits)") }
        if !pr.shortHead.isEmpty { Text(verbatim: pr.shortHead).font(.caption.monospaced()) }
    }

    private func stateBadge(_ state: TaskPRDetail.State) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Circle().fill(state.color(for: scheme)).frame(width: DarvisSpace.compact.value, height: DarvisSpace.compact.value)
                .accessibilityHidden(true)
            Text(verbatim: state.word).font(.caption.weight(.semibold)).foregroundStyle(state.color(for: scheme))
        }
        .fixedSize()
    }

    private func checksLine(_ pr: TaskPRDetail) -> some View {
        Group {
            if pr.passed + pr.failed + pr.running == 0 {
                Text("CI 없음")
            } else {
                Text("CI 통과 \(pr.passed) · 실패 \(pr.failed) · 도는 중 \(pr.running)")
            }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(pr.failed > 0 ? AnyShapeStyle(DarvisTheme.error(for: scheme)) : AnyShapeStyle(.darvisSecondary))
    }

    private func laneColor(_ state: TaskCILane.State) -> AnyShapeStyle {
        switch state {
        case .passed: AnyShapeStyle(DarvisTheme.success(for: scheme))
        case .failed: AnyShapeStyle(DarvisTheme.error(for: scheme))
        case .running: AnyShapeStyle(DarvisTheme.attention(for: scheme))
        case .unknown: AnyShapeStyle(.quaternary)
        }
    }

    private func laneSquare(_ lane: TaskCILane, labeled: Bool) -> some View {
        RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous)
            .fill(laneColor(lane.state))
            .frame(width: DarvisSpace.loose.value, height: DarvisSpace.loose.value)
            .overlay {
                if labeled {
                    Text(verbatim: lane.letter).font(.caption2.weight(.bold).monospaced())
                        .foregroundStyle(lane.state == .unknown ? AnyShapeStyle(.secondary) : AnyShapeStyle(DarvisTheme.onAccent(for: scheme)))
                }
            }
    }

    static func stateWord(_ state: TaskCILane.State) -> String {
        switch state {
        case .passed: "통과"
        case .failed: "실패"
        case .running: "도는 중"
        case .unknown: "모름"
        }
    }

    static func lanesLabel(_ lanes: [TaskCILane]) -> String {
        "CI " + lanes.map { "\($0.letter) \(stateWord($0.state))" }.joined(separator: ", ")
    }

    private func ciCard(_ pr: TaskPRDetail) -> some View {
        let lanes = pr.lanes ?? []
        let beforeLanes = lanes.allSatisfy { $0.state == .unknown }
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text("CI 레인").font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary).accessibilityAddTraits(.isHeader)
                Text(verbatim: "#\(pr.number) · \(pr.shortHead)").font(.caption.monospaced()).foregroundStyle(.darvisSecondary)
                Spacer(minLength: 0)
            }
            ForEach(lanes) { lane in
                HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                    laneSquare(lane, labeled: false).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + DarvisSpace.tight.value }
                    Text(verbatim: lane.letter).font(.callout.weight(.semibold).monospaced())
                    VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                        Text(verbatim: TaskCILane.name(lane.letter)).font(.callout)
                        if lane.state == .failed, !lane.modes.isEmpty {
                            Text(verbatim: lane.modes.joined(separator: " ")).font(.caption.monospaced())
                                .foregroundStyle(DarvisTheme.error(for: scheme)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    if lane.state == .failed { rerunButton(pr) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(lane.letter) \(TaskCILane.name(lane.letter)) \(Self.stateWord(lane.state)) \(lane.modes.joined(separator: " "))")
            }
            if beforeLanes {
                HStack(spacing: DarvisSpace.compact.value) {
                    Text("레인 전 단계 실패").font(.caption).foregroundStyle(DarvisTheme.error(for: scheme))
                    Spacer(minLength: 0)
                    rerunButton(pr)
                }
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
    }

    @ViewBuilder private func rerunButton(_ pr: TaskPRDetail) -> some View {
        if pr.offersRerun, let head = pr.headSHA {
            let key = "\(pr.repo)#\(pr.number)@\(head)"
            if rerunning == key {
                ProgressView().controlSize(.small).frame(minHeight: 44).accessibilityLabel("다시 돌리는 중")
            } else {
                Button { rerun(pr, head: head, key: key) } label: {
                    Text("다시 돌리기").font(.callout.weight(.semibold)).darvisPadding(.horizontal, .regular).frame(minHeight: 44)
                }
                .buttonStyle(.darvisGlass(Capsule()))
                .disabled(rerunning != nil || !(model.isDemo || model.reachesMac))
                .accessibilityLabel("PR \(pr.number) CI 다시 돌리기")
            }
        }
    }

    private func rerun(_ pr: TaskPRDetail, head: String, key: String) {
        rerunning = key
        Task {
            let outcome = await model.rerunTaskCI(task.id, repo: pr.repo, number: pr.number, head: head)
            show(outcome.line)
            if outcome == .started { try? await Task.sleep(for: .seconds(3)) }
            await model.refreshPRCards(task, force: true)
            rerunning = nil
        }
    }

    private func show(_ line: String) {
        withAnimation(PhoneMotion.fade) { toast = line }
        Task {
            try? await Task.sleep(for: .seconds(4))
            if toast == line { withAnimation(PhoneMotion.fade) { toast = nil } }
        }
    }
}
#endif
