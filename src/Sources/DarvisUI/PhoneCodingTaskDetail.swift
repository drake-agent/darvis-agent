import Foundation
import DarvisCore

extension DarvisViewModel {
    public func opensTaskDetail(_ task: TaskRecord) -> Bool {
        task.kind.isCodingAgent && task.agentConversation != true && (isDemo || supportsTaskDetail)
    }

    package func loadTaskDetail(_ id: UUID) async throws -> TaskDetail {
        if isDemo { return Self.previewTaskDetail(id) }
        guard let remoteClient else { throw DarvisError.unsupported(TaskMergeRule.Reason.unreadable) }
        return try await remoteClient.taskDetail(id)
    }

    package func mergeTaskPR(_ id: UUID, repo: String, number: Int, head: String) async -> TaskMergeOutcome {
        if isDemo { return .refused(Self.previewOnly) }
        guard let remoteClient else { return .unconfirmed }
        do { return try await remoteClient.mergePR(taskID: id, repo: repo, number: number, headSHA: head) } catch { return .unconfirmed }
    }

    static let previewOnly = "미리보기"

    static func previewTaskDetail(_ id: UUID) -> TaskDetail {
        let now = Date()
        let steps = [
            AgentStep(kind: .read, tool: "Read", detail: "SearchView.swift", startedAt: now.addingTimeInterval(-240), state: .done),
            AgentStep(kind: .edit, tool: "Edit", detail: "SearchView.swift", added: 18, removed: 6, startedAt: now.addingTimeInterval(-200), state: .done),
            AgentStep(kind: .edit, tool: "Edit", detail: "SearchModel.swift", added: 9, removed: 2, startedAt: now.addingTimeInterval(-150), state: .done),
            AgentStep(kind: .run, tool: "Bash", detail: "swift build", startedAt: now.addingTimeInterval(-90), state: .done),
        ]
        let pr = TaskPRDetail(repo: "example-org/darvis", number: 128, title: "검색 화면 정리", // copy:fixture
                              url: "https://github.com/example-org/darvis/pull/128", state: .open,
                              headSHA: "4f2a9c1e8b7d6a5f4e3d2c1b0a9f8e7d6c5b4a39", passed: 4,
                              files: [TaskPRFile(path: "src/Search/SearchView.swift", additions: 18, deletions: 6),
                                      TaskPRFile(path: "src/Search/SearchModel.swift", additions: 9, deletions: 2),
                                      TaskPRFile(path: "README.md", additions: 3, deletions: 0)],
                              fileCount: 3)
        return TaskDetail(taskID: id, steps: steps, stepSummary: AgentStepSummary(count: 4, added: 30, removed: 8), prs: [pr])
    }
}

#if os(iOS)
import SwiftUI

struct PhoneCodingTaskDetail: View {
    let model: DarvisViewModel
    let task: TaskRecord
    var confirmsOnOpen = false
    var onClose: () -> Void

    private struct Confirm: Identifiable {
        let repo: String
        let number: Int
        let head: String
        let shortHead: String
        var id: String { "\(repo)#\(number)@\(head)" }
    }

    @State private var detail: TaskDetail?
    @State private var loadFailed = false
    @State private var loading = false
    @State private var confirming: Confirm?
    @State private var merging: String?
    @State private var toast: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.section.value) {
                    if let detail {
                        stepsSection(detail)
                        filesSection(detail)
                        prSection(detail)
                    } else if loadFailed {
                        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                            Text("상세 읽기 실패").font(.callout).foregroundStyle(.darvisSecondary)
                            Button("다시 읽기") { Task { await reload() } }.buttonStyle(.darvisPress).frame(minHeight: 44)
                        }
                    }
                }
                .padding(.horizontal, DarvisTheme.horizontalPadding).darvisPadding(.vertical, .regular)
                .frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity)
            }
            .overlay { if detail == nil && loading { ProgressView("PR 읽는 중") } }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(verbatim: toast)
                        .font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
                        .darvisGlass(in: Capsule())
                        .darvisPadding(.bottom, .roomy)
                        .transition(.opacity)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .refreshable { await reload() }
            .darvisCanvas()
            .navigationTitle(Text(verbatim: task.kind.agentTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { onClose() }
                        .labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
                        .accessibilityLabel("상세 닫기")
                }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
        .task {
            if detail == nil, let cached = model.prCards[task.id] {
                detail = cached
            }
            await reload()
            if confirmsOnOpen, let pr = detail?.prs.first(where: \.offersMerge) { confirm(pr) }
        }
        .sheet(item: $confirming) { item in
            confirmSheet(item)
                .presentationDetents([.medium])
                .phoneTheme()
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            detail = try await model.loadTaskDetail(task.id)
            loadFailed = false
        } catch {
            detail = nil
            loadFailed = true
        }
    }

    private func confirm(_ pr: TaskPRDetail) {
        guard pr.offersMerge, let head = pr.headSHA else { return }
        confirming = Confirm(repo: pr.repo, number: pr.number, head: head, shortHead: pr.shortHead)
    }

    private func land(_ item: Confirm) {
        confirming = nil
        merging = item.id
        Task {
            let outcome = await model.mergeTaskPR(task.id, repo: item.repo, number: item.number, head: item.head)
            merging = nil
            show(outcome.line)
            await reload()
        }
    }

    private func show(_ line: String) {
        withAnimation(PhoneMotion.fade) { toast = line }
        Task {
            try? await Task.sleep(for: .seconds(4))
            if toast == line { withAnimation(PhoneMotion.fade) { toast = nil } }
        }
    }

    private func header(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) { content() }
            .darvisPadding(.regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
    }

    private func stepsSection(_ detail: TaskDetail) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            header("단계")
            card {
                if let summary = detail.stepSummary, summary.count > 0 {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Text("\(summary.count)단계").font(.callout.weight(.medium))
                        if summary.added + summary.removed > 0 { LineCounts(added: summary.added, removed: summary.removed) }
                        Spacer(minLength: 0)
                    }
                }
                if let plan = detail.agentPlan, !plan.isEmpty {
                    ForEach(Array(plan.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                            Image(systemName: item.status == .completed ? "checkmark.circle.fill" : item.status == .inProgress ? "circle.dotted" : "circle")
                                .font(.caption).foregroundStyle(item.status == .completed ? DarvisTheme.success(for: scheme) : .secondary)
                                .accessibilityHidden(true)
                            Text(verbatim: item.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                ForEach(detail.steps.suffix(12)) { step in
                    HStack(spacing: DarvisSpace.compact.value) {
                        Image(systemName: step.state == .failed ? "xmark" : step.state == .running ? "arrowtriangle.right.fill" : "checkmark")
                            .font(.caption2).imageScale(.small)
                            .foregroundStyle(step.state == .failed ? DarvisTheme.error(for: scheme) : .secondary)
                            .accessibilityHidden(true)
                        Text(verbatim: AgentLiveCard.label(step))
                            .font(.caption).foregroundStyle(.darvisSecondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let added = step.added, let removed = step.removed, added + removed > 0 { LineCounts(added: added, removed: removed) }
                    }
                }
                if detail.steps.isEmpty && (detail.agentPlan ?? []).isEmpty && (detail.stepSummary?.count ?? 0) == 0 {
                    Text("단계 없음").font(.callout).foregroundStyle(.darvisSecondary)
                }
            }
        }
    }

    private func filesSection(_ detail: TaskDetail) -> some View {
        let read = detail.prs.filter { !$0.unavailable }
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            header("바뀐 파일")
            card {
                if read.isEmpty {
                    Text(detail.prs.isEmpty && detail.branchUnavailable != true ? "PR 없음" : "Mac에서 확인")
                        .font(.callout).foregroundStyle(.darvisSecondary)
                }
                ForEach(read) { pr in
                    if read.count > 1 { Text(verbatim: "#\(pr.number)").font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary) }
                    ForEach(pr.files) { file in
                        HStack(spacing: DarvisSpace.compact.value) {
                            Text(verbatim: file.path)
                                .font(.caption.monospaced())
                                .lineLimit(1).truncationMode(.head)
                            Spacer(minLength: DarvisSpace.compact.value)
                            LineCounts(added: file.additions, removed: file.deletions)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if pr.fileCount > pr.files.count {
                        Text("파일 \(pr.fileCount - pr.files.count)개 더").font(.caption).foregroundStyle(.darvisSecondary)
                    } else if pr.files.isEmpty {
                        Text("바뀐 파일 없음").font(.caption).foregroundStyle(.darvisSecondary)
                    }
                }
            }
        }
    }

    private func prSection(_ detail: TaskDetail) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            header("PR")
            if detail.prs.isEmpty && detail.branchUnavailable != true {
                card { Text("PR 없음").font(.callout).foregroundStyle(.darvisSecondary) }
            }
            ForEach(detail.prs) { pr in card { prCard(pr) } }
            if detail.branchUnavailable == true {
                card { Text("브랜치 PR · Mac에서 확인").font(.callout).foregroundStyle(.darvisSecondary) }
            }
        }
    }

    @ViewBuilder private func prCard(_ pr: TaskPRDetail) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            Text(verbatim: "#\(pr.number)").font(.callout.weight(.semibold).monospacedDigit())
            Text(verbatim: pr.title ?? pr.repo).font(.callout.weight(.medium)).lineLimit(2)
            Spacer(minLength: 0)
            if let state = pr.state {
                Text(verbatim: state.word).font(.caption.weight(.semibold)).foregroundStyle(state.color(for: scheme)).fixedSize()
            }
        }
        Text(verbatim: pr.repo).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1)
        if pr.unavailable {
            Text("Mac에서 확인").font(.callout).foregroundStyle(.darvisSecondary)
        } else {
            checksLine(pr)
            HStack(spacing: DarvisSpace.regular.value) {
                if let link = Self.diffURL(pr) {
                    Button { openURL(link) } label: {
                        Label("diff 보기", systemImage: "arrow.up.right").fixedSize().frame(minHeight: 44)
                    }
                    .buttonStyle(.darvisPress).foregroundStyle(.darvisSecondary)
                    .accessibilityLabel("PR \(pr.number) diff 보기")
                }
                Spacer(minLength: 0)
                if merging == "\(pr.repo)#\(pr.number)@\(pr.headSHA ?? "")" {
                    ProgressView("머지하는 중").controlSize(.small)
                } else if pr.offersMerge {
                    Button { confirm(pr) } label: {
                        Text("머지").font(.callout.weight(.semibold)).darvisPadding(.horizontal, .roomy).frame(minHeight: 44)
                    }
                    .darvisPrimaryAction()
                    .disabled(merging != nil || !(model.isDemo || model.reachesMac))
                    .accessibilityLabel("PR \(pr.number) 머지")
                } else if let block = pr.mergeBlock, pr.state == .open || pr.state == .draft {
                    Text(verbatim: block).font(.caption).foregroundStyle(.darvisSecondary)
                }
            }
        }
    }

    private func checksLine(_ pr: TaskPRDetail) -> some View {
        HStack(spacing: DarvisSpace.regular.value) {
            if pr.passed + pr.failed + pr.running == 0 {
                Text("CI 없음").foregroundStyle(.darvisSecondary)
            } else {
                Label("\(pr.passed)", systemImage: "checkmark.circle.fill").foregroundStyle(DarvisTheme.success(for: scheme))
                    .accessibilityLabel("CI 통과 \(pr.passed)")
                Label("\(pr.failed)", systemImage: "xmark.circle.fill")
                    .foregroundStyle(pr.failed > 0 ? AnyShapeStyle(DarvisTheme.error(for: scheme)) : AnyShapeStyle(.darvisSecondary))
                    .accessibilityLabel("CI 실패 \(pr.failed)")
                Label("\(pr.running)", systemImage: "clock")
                    .foregroundStyle(pr.running > 0 ? AnyShapeStyle(DarvisTheme.attention(for: scheme)) : AnyShapeStyle(.darvisSecondary))
                    .accessibilityLabel("CI 도는 중 \(pr.running)")
            }
            Spacer(minLength: 0)
        }
        .font(.caption.monospacedDigit().weight(.medium))
    }

    private func confirmSheet(_ item: Confirm) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            Text("PR #\(item.number)을 머지할까요?").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                confirmRow("저장소", item.repo)
                confirmRow("PR", "#\(item.number)")
                confirmRow("헤드", item.shortHead)
            }
            Spacer(minLength: 0)
            HStack(spacing: DarvisSpace.regular.value) {
                Button { confirming = nil } label: { Text("취소").frame(maxWidth: .infinity, minHeight: 48) }
                    .buttonStyle(.darvisGlass(Capsule()))
                Button { land(item) } label: { Text("머지").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 48) }
                    .darvisPrimaryAction()
                    .accessibilityHint("Mac이 CI와 헤드 다시 확인 후 머지")
            }
        }
        .darvisPadding(.section)
        .frame(maxWidth: .infinity, alignment: .leading)
        .darvisCanvas()
    }

    private func confirmRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Text(verbatim: label).font(.callout).foregroundStyle(.darvisSecondary)
            Spacer(minLength: 0)
            Text(verbatim: value).font(.callout.monospaced().weight(.medium)).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    static func diffURL(_ pr: TaskPRDetail) -> URL? {
        guard let text = pr.url, let url = URL(string: text), url.scheme == "https", url.host?.lowercased() == "github.com",
              url.path.hasSuffix("/pull/\(pr.number)") else { return nil }
        return url.appendingPathComponent("files")
    }
}

extension TaskPRDetail.State {
    func color(for scheme: ColorScheme) -> Color {
        switch self {
        case .open: DarvisTheme.success(for: scheme)
        case .merged: DarvisTheme.accent(for: scheme)
        case .draft, .closed: .secondary
        }
    }
}
#endif
