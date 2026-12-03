import SwiftUI
import DarvisCore

#if os(iOS)
public struct PhoneTaskListSheet: View {
    let model: DarvisViewModel
    @Bindable var inbox: AgentInboxModel
    var onClose: () -> Void
    var showsClose = true
    var onOpenTask: ((UUID) -> Void)?
    @State private var path: [UUID] = []
    @Environment(\.colorScheme) private var scheme
    @Environment(\.calendar) private var calendar

    public init(model: DarvisViewModel, inbox: AgentInboxModel, onClose: @escaping () -> Void, showsClose: Bool = true,
                onOpenTask: ((UUID) -> Void)? = nil) {
        self.model = model; self.inbox = inbox; self.onClose = onClose
        self.showsClose = showsClose; self.onOpenTask = onOpenTask
    }

    private var sections: [PhoneTaskList.Section] {
        let phone = AgentInbox.PhoneView(total: inbox.summary.total, waiting: inbox.summary.waiting, asks: inbox.asks)
        return PhoneTaskList.sections(tasks: model.tasks, phone: phone, now: Date(), calendar: calendar)
    }

    public var body: some View {
        NavigationStack(path: $path) {
            let sections = sections
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DarvisSpace.section.value) {
                    ForEach(sections) { section in
                        PhoneTaskSectionView(section: section) { row in
                            self.row(row, waits: section.group == .continuing)
                        }
                    }
                }
                .padding(.horizontal, DarvisTheme.horizontalPadding).darvisPadding(.vertical, .regular)
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .overlay {
                if sections.isEmpty { ContentUnavailableView("작업 없음", systemImage: "checklist") }
            }
            .darvisCanvas()
            .navigationTitle("작업")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsClose { ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { onClose() }
                        .labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
                        .accessibilityLabel("작업 닫기")
                } }
            }
            .navigationDestination(for: UUID.self) { id in
                if let task = model.tasks.first(where: { $0.id == id }) {
                    DarvisConversationView(model: model, showsHeader: false, presentsPrompts: false, focusedTaskID: id)
                        .navigationTitle(Text(verbatim: task.title))
                        .navigationBarTitleDisplayMode(.inline)
                } else {
                    ContentUnavailableView("작업 없음", systemImage: "checklist").darvisCanvas()
                }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
    }

    @ViewBuilder private func row(_ row: PhoneTaskList.Row, waits: Bool) -> some View {
        switch row {
        case .task(let task):
            if let onOpenTask {
                Button { onOpenTask(task.id) } label: { PhoneTaskRowView(inbox: inbox, row: row, opens: true, waits: waits) }
                    .buttonStyle(.plain).phoneTapTick()
            } else {
                NavigationLink(value: task.id) { PhoneTaskRowView(inbox: inbox, row: row, opens: true, waits: waits) }
                    .buttonStyle(.plain).phoneTapTick()
            }
        case .ask, .session:
            PhoneTaskRowView(inbox: inbox, row: row, opens: false)
        }
    }
}

#endif

package struct PhoneTaskSectionView<Row: View>: View {
    let section: PhoneTaskList.Section
    @ViewBuilder let row: (PhoneTaskList.Row) -> Row

    package init(section: PhoneTaskList.Section, @ViewBuilder row: @escaping (PhoneTaskList.Row) -> Row) {
        self.section = section; self.row = row
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(verbatim: section.group.title)
                .font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(section.rows) { row in
                self.row(row)
            }
        }
    }
}

package struct PhoneTaskRowView: View {
    @Bindable var inbox: AgentInboxModel
    let row: PhoneTaskList.Row
    var opens = false
    var selected = false
    var waits = false
    @Environment(\.colorScheme) private var scheme

    package init(inbox: AgentInboxModel, row: PhoneTaskList.Row, opens: Bool = false, selected: Bool = false,
                 waits: Bool = false) {
        self.inbox = inbox; self.row = row; self.opens = opens; self.selected = selected; self.waits = waits
    }

    package var body: some View {
        content
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                        .strokeBorder(DarvisTheme.accent(for: scheme), lineWidth: 2)  // design-ok:
                        .accessibilityHidden(true)
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var content: some View {
        switch row {
        case .ask(let ask):
            AgentAskRow(inbox: inbox, ask: ask, insetsHorizontally: false)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisNotchStyle.canvas))
        case .task(let task):
            line(color: DarvisTheme.statusColor(task.status, for: scheme), kind: DarvisTheme.kindTitle(task.kind),
                 title: task.title, state: waits ? AutoContinue.line(task) : task.status.title)
        case .session(let session):
            line(color: DarvisTheme.attention(for: scheme), kind: session.agent.name, title: session.folderName,
                 state: session.state == .blocked ? StatusWord.awaitingApproval : StatusWord.awaitingAnswer)
        }
    }

    private func line(color: Color, kind: String, title: String, state: String) -> some View {
        HStack(spacing: DarvisSpace.regular.value) {
            Circle().fill(color).frame(width: 8, height: 8)  // design-ok:
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text(verbatim: kind).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(1)
                Text(verbatim: title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
            }
            Spacer(minLength: DarvisSpace.compact.value)
            Text(verbatim: state).font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary).lineLimit(1)
            if opens {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
                    .accessibilityHidden(true)
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
