import SwiftUI
import DarvisCore

struct DarvisHistoryPicker: View {
    @Bindable var model: DarvisViewModel
    var inline: Bool = false
    var onDismiss: (() -> Void)? = nil
    @State private var query = ""
    @State private var showsOlder = false
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private enum Source: Hashable { case darvis, codex, claude }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            #if !os(macOS)
            HStack {
                Spacer()
                Button { model.showTaskPicker = false; onDismiss?() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                        .symbolRenderingMode(.hierarchical).foregroundStyle(.darvisSecondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("기록 닫기").help("기록 닫기")
            }
            #endif
            TextField("기록 검색", text: $query)
                .textFieldStyle(.plain).font(.body)
                .darvisPadding(.horizontal, .regular).frame(minHeight: 36)
                .darvisFieldSurface()
                .accessibilityLabel("기록 검색")
                .accessibilityHint("제목이나 프로젝트로 검색합니다")
                .focused($searchFocused)
            #if os(macOS)
            Picker("기록 출처", selection: sourceBinding) {
                Text("Darvis").tag(Source.darvis)
                Text("Codex").tag(Source.codex)
                Text("Claude").tag(Source.claude)
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(!model.canChangeFollowUpTarget && !model.isDemo)
            #endif
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    if source == .darvis { history } else { sessions }
                }
            }.frame(maxHeight: .infinity).scrollIndicators(.visible)
            Divider()
            Button {
                if model.startNewConversation() {
                    query = ""
                    onDismiss?()
                }
            } label: {
                Label("새 대화", systemImage: "plus")
                    .font(.callout.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value)).disabled(!model.canChangeFollowUpTarget)
            .accessibilityHint("현재 글은 유지하고 이전 대화와의 연결을 해제합니다")
        }

        Group {
            if inline {
                content
                    .padding(.horizontal, DarvisTheme.notchInset)
                    .darvisPadding(.bottom, .regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                content
                    .padding(DarvisTheme.horizontalPadding)
                    .frame(minWidth: 300, idealWidth: 360, maxWidth: 420)
                    .frame(minHeight: 320, idealHeight: 440, maxHeight: 520)
                    .darvisCanvas()
            }
        }
        .onAppear { query = ""; showsOlder = false; searchFocused = true }
        #if os(macOS)
        .onExitCommand {
            model.showTaskPicker = false
            onDismiss?()
        }
        #endif
    }

    @ViewBuilder private var history: some View {
        let groups = TaskHistory(records: model.tasks.filter(matches), all: model.tasks)
        let searching = !trimmedQuery.isEmpty
        if groups.isEmpty {
            Text(searching ? "검색 결과 없음" : "기록 없음")
                .font(.callout).foregroundStyle(.darvisSecondary).darvisPadding(.vertical, .roomy)
        }
        section("이어 하기", groups.continuing, style: .time)
        section("확인 필요", groups.attention, style: .time)
        section("오늘", groups.today, style: .time)
        section("이번 주", groups.week, style: .weekday)
        if !groups.older.isEmpty {
            if searching || showsOlder {
                section("지난 기록", groups.older, style: .date)
            } else {
                Button { showsOlder = true } label: {
                    Label("지난 기록 \(groups.older.count)개", systemImage: "archivebox")
                        .font(.callout).foregroundStyle(.darvisSecondary)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .darvisPadding(.horizontal, .compact).contentShape(Rectangle())
                }.buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value))
                    .accessibilityHint("7일이 지난 기록을 펼칩니다")
            }
        }
    }

    private enum TimeStyle { case time, weekday, date }

    @ViewBuilder private func section(_ title: String, _ entries: [TaskHistoryEntry], style: TimeStyle) -> some View {
        if !entries.isEmpty {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.darvisSecondary)
                .darvisPadding(.horizontal, .compact).darvisPadding(.top, .compact).darvisPadding(.bottom, .hairline)
                .accessibilityAddTraits(.isHeader)
            ForEach(entries) { row($0, style: style) }
        }
    }

    private func row(_ entry: TaskHistoryEntry, style: TimeStyle) -> some View {
        let task = entry.latest
        let selected = model.composerContextTask?.id == task.id
        let waiting = TaskHistory.needsUser(task)
        return Button { open(task) } label: {
            HStack(spacing: DarvisSpace.regular.value) {
                Group {
                    if waiting {
                        Circle().fill(DarvisTheme.attention(for: colorScheme)).frame(width: 7, height: 7)
                    } else {
                        Image(systemName: DarvisTheme.kindSymbol(task.kind)).font(.caption)
                            .foregroundStyle(selected ? DarvisTheme.accent(for: colorScheme) : .secondary)
                    }
                }.frame(width: 18)
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(verbatim: task.title)
                        .font(.callout).lineLimit(1)
                    if let detail = detail(task) {
                        Text(verbatim: detail).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(verbatim: time(task.updatedAt, style: style)).font(.caption).foregroundStyle(.darvisSecondary).fixedSize()
            }
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .compact)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(selected ? DarvisTheme.accent(for: colorScheme).opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value, selected: selected))
        .accessibilityLabel("\(task.title)\(entry.count > 1 ? ", \(entry.count)번 주고받음" : ""). \(DarvisTheme.kindTitle(task.kind)). \(detail(task) ?? task.status.title)")
        .accessibilityValue(selected ? "이어서 보낼 대상" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func open(_ task: TaskRecord) {
        if model.canChangeFollowUpTarget, model.followUpUnavailableReason(task.id) == nil {
            _ = model.selectFollowUpTask(task.id)
        }
        model.viewTask(task.id)
        query = ""
        onDismiss?()
    }

    private func detail(_ task: TaskRecord) -> String? {
        if model.waitsToContinue(task) { return AutoContinue.line(task) }
        if TaskHistory.needsUser(task) { return task.status == .awaitingApproval ? nil : "답 기다리는 중" }
        if task.status != .completed { return task.statusTitle }
        if task.kind.isCodingAgent, let project = task.projectPath { return URL(fileURLWithPath: project).lastPathComponent }
        return nil
    }

    private func time(_ date: Date, style: TimeStyle) -> String {
        switch style {
        case .time: return date.formatted(date: .omitted, time: .shortened)
        case .weekday: return date.formatted(.dateTime.weekday(.abbreviated))
        case .date: return date.formatted(.dateTime.month(.defaultDigits).day())
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func matches(_ task: TaskRecord) -> Bool {
        let text = trimmedQuery
        return text.isEmpty || task.title.localizedStandardContains(text) || (task.projectPath ?? "").localizedStandardContains(text)
            || DarvisTheme.kindTitle(task.kind).localizedStandardContains(text)
    }

    private var source: Source {
        guard model.showExternalAgentSessions else { return .darvis }
        return model.agentSessionKind == .claude ? .claude : .codex
    }

    private var sourceBinding: Binding<Source> {
        Binding(get: { source }, set: { value in
            query = ""
            switch value {
            case .darvis: model.showExternalAgentSessions = false
            case .codex, .claude:
                model.agentSessionKind = value == .claude ? .claude : .codex
                model.showExternalAgentSessions = true
                model.loadAgentSessions()
            }
        })
    }

    @ViewBuilder private var sessions: some View {
        if model.isLoadingAgentSessions || model.isConnectingAgentSession {
            ProgressView(model.isConnectingAgentSession ? "확인하는 중" : "불러오는 중")
                .frame(maxWidth: .infinity).darvisPadding(.vertical, .roomy)
        }
        if let error = model.agentSessionError { Text(error).font(.callout).foregroundStyle(.darvisSecondary) }
        let text = trimmedQuery
        let filtered = model.agentSessions.filter {
            text.isEmpty || $0.title.localizedStandardContains(text) || $0.directory.localizedStandardContains(text)
        }
        ForEach(filtered) { sessionRow($0) }
        if filtered.isEmpty && !model.isLoadingAgentSessions && model.agentSessionError == nil {
            Text(text.isEmpty ? "이어받을 대화 없음" : "검색 결과 없음")
                .font(.callout).foregroundStyle(.darvisSecondary).darvisPadding(.vertical, .roomy)
        }
    }

    private func sessionRow(_ session: AgentSession) -> some View {
        Button {
            model.selectAgentSession(session)
            onDismiss?()
        } label: {
            HStack(spacing: DarvisSpace.regular.value) {
                Image(systemName: DarvisTheme.kindSymbol(session.kind)).font(.caption).foregroundStyle(.darvisSecondary).frame(width: 18)
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(verbatim: session.title).font(.callout).lineLimit(1)
                    Text(verbatim: session.unavailableReason ?? URL(fileURLWithPath: session.directory).lastPathComponent)
                        .font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(verbatim: session.updatedAt.formatted(.dateTime.month(.defaultDigits).day()))
                    .font(.caption).foregroundStyle(.darvisSecondary).fixedSize()
            }
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .compact)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value))
            .disabled(session.unavailableReason != nil || !model.canChangeFollowUpTarget)
            .accessibilityLabel("\(session.title). \(session.kind.agentTitle). \(session.unavailableReason ?? "이어받기")")
    }

}
