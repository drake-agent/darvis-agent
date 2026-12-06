#if os(iOS)
import SwiftUI
import UIKit
import DarvisCore

public struct PhoneWidthReader<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let content: (_ regularSplit: Bool) -> Content

    public init(@ViewBuilder content: @escaping (_ regularSplit: Bool) -> Content) { self.content = content }

    public var body: some View { content(horizontalSizeClass == .regular && verticalSizeClass == .regular) }
}

public struct PhoneDuoSplit<Conversation: View>: View {
    let model: DarvisViewModel
    @Bindable var inbox: AgentInboxModel
    let showsList: Bool
    @Binding var scrollRequest: ConversationScrollRequest?
    let conversation: (ConversationScrollRequest?) -> Conversation
    @State private var selectedRow: String?
    @Environment(\.calendar) private var calendar

    private static var listWidth: CGFloat { 360 }
    private static var listShare: CGFloat { 0.42 }

    public init(model: DarvisViewModel, inbox: AgentInboxModel, showsList: Bool,
                scrollRequest: Binding<ConversationScrollRequest?>,
                @ViewBuilder conversation: @escaping (ConversationScrollRequest?) -> Conversation) {
        self.model = model; self.inbox = inbox; self.showsList = showsList
        self._scrollRequest = scrollRequest; self.conversation = conversation
    }

    private var sections: [PhoneTaskList.Section] {
        let phone = AgentInbox.PhoneView(total: inbox.summary.total, waiting: inbox.summary.waiting, asks: inbox.asks)
        return PhoneTaskList.sections(tasks: model.tasks, phone: phone, now: Date(), calendar: calendar)
    }

    public var body: some View {
        HStack(spacing: 0) {
            if showsList {
                list
                    .containerRelativeFrame(.horizontal) { width, _ in min(Self.listWidth, width * Self.listShare) }
                Rectangle().fill(DarvisTheme.fieldEdge).frame(width: 1)  // design-ok:
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
            conversation(scrollRequest)
                .frame(maxWidth: .infinity)
        }
        #if targetEnvironment(simulator)
        .task(id: firstTaskRow?.id) {
            guard showsList, ProcessInfo.processInfo.environment["DARVIS_PHONE_DUO_PICK"] == "1", selectedRow == nil,
                  let row = firstTaskRow, case .task(let task) = row else { return }
            try? await Task.sleep(for: .seconds(1))
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            select(row, task: task.id)
        }
        #endif
    }

    #if targetEnvironment(simulator)
    private var firstTaskRow: PhoneTaskList.Row? {
        sections.lazy.flatMap(\.rows).first { if case .task = $0 { true } else { false } }
    }
    #endif

    private var list: some View {
        let sections = sections
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: DarvisSpace.section.value) {
                Text("작업").font(.headline).foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                        Text(verbatim: section.group.title)
                            .font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in
                            self.row(row, waits: section.group == .continuing)
                        }
                    }
                }
            }
            .padding(.horizontal, DarvisTheme.horizontalPadding).darvisPadding(.vertical, .regular)
        }
        .overlay {
            if sections.isEmpty { ContentUnavailableView("작업 없음", systemImage: "checklist") }
        }
        .darvisCanvas()
    }

    @ViewBuilder private func row(_ row: PhoneTaskList.Row, waits: Bool) -> some View {
        let selected = selectedRow == row.id
        switch row {
        case .task(let task):
            Button { select(row, task: task.id) } label: { PhoneTaskRowView(inbox: inbox, row: row, selected: selected, waits: waits) }
                .buttonStyle(.plain).phoneTapTick()
        case .session:
            Button { select(row, task: nil) } label: { PhoneTaskRowView(inbox: inbox, row: row, selected: selected) }
                .buttonStyle(.plain)
        case .ask:
            PhoneTaskRowView(inbox: inbox, row: row, selected: selected)
                .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
                .onTapGesture { select(row, task: nil) }
        }
    }

    private func select(_ row: PhoneTaskList.Row, task: UUID?) {
        selectedRow = row.id
        guard let task, model.tasks.contains(where: { $0.id == task }) else { return }
        scrollRequest = ConversationScrollRequest(taskID: task, serial: (scrollRequest?.serial ?? 0) + 1)
    }
}
#endif
