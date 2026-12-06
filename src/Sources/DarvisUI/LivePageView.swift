import SwiftUI
import DarvisCore

public struct LivePageBlocksView: View {
    let page: LivePage
    let onEdit: ((String, LiveBlockContent) -> Void)?

    public init(page: LivePage, onEdit: ((String, LiveBlockContent) -> Void)? = nil) { self.page = page; self.onEdit = onEdit }

    public var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            ForEach(page.blocks) { block in
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    content(block)
                    marks(block)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func marks(_ block: LiveBlock) -> some View {
        let words = (block.orphan ? [LivePage.orphanMark] : []) + (block.edited && !block.added ? ["고침"] : []) + (block.personal ? ["개인 기억 포함 · 저장 안 됨"] : [])
        if !words.isEmpty {
            Text(words.joined(separator: " · ")).font(.caption).foregroundStyle(block.orphan || block.personal ? Color.orange : Color.secondary)
        }
    }

    @ViewBuilder private func content(_ block: LiveBlock) -> some View {
        switch block.content {
        case .markdown(let text):
            if let onEdit { LivePageTextEditor(text: text) { onEdit(block.key, .markdown($0)) } }
            else { LivePageMarkdown(text: text) }
        case .status(let label, let value):
            HStack(spacing: DarvisSpace.compact.value) {
                Text(label).font(.callout.weight(.semibold))
                Text(value).font(.callout).darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline).background(Capsule().fill(.secondary.opacity(0.18)))
            }
        case .checklist(let items):
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Button {
                        guard let onEdit else { return }
                        var next = items
                        next[index].checked.toggle()
                        onEdit(block.key, .checklist(next))
                    } label: {
                        Label(item.text, systemImage: item.checked ? "checkmark.square.fill" : "square")
                    }
                    .buttonStyle(.plain)
                    .disabled(onEdit == nil)
                    .accessibilityValue(item.checked ? "완료" : "안 함")
                }
            }
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow { ForEach(Array(header.enumerated()), id: \.offset) { Text($0.element).font(.callout.weight(.semibold)) } }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { c, cell in
                            if let onEdit {
                                LivePageCellField(text: cell) { value in
                                    var next = rows
                                    next[r][c] = value
                                    onEdit(block.key, .table(header: header, rows: next))
                                }
                            } else {
                                Text(cell).font(.callout)
                            }
                        }
                    }
                }
            }
        }
    }

    static func attributed(_ text: String) -> AttributedString {
        AnswerText.attributed(text)
    }
}

struct LivePageMarkdown: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {  // design-ok:
            ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                let heading = line.prefix { $0 == "#" }.count
                if heading > 0, line.dropFirst(heading).hasPrefix(" ") {
                    Text(LivePageBlocksView.attributed(String(line.dropFirst(heading + 1)))).font(heading <= 2 ? .title3.weight(.semibold) : .headline)
                } else {
                    Text(LivePageBlocksView.attributed(String(line)))
                }
            }
        }
        .textSelection(.enabled)
    }
}

struct LivePageTextEditor: View {
    let text: String
    let commit: (String) -> Void
    @State private var draft = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    private func apply() {
        guard editing else { return }
        editing = false
        if draft != text { commit(draft) }
    }

    var body: some View {
        if editing {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                TextEditor(text: $draft).font(.body.monospaced()).frame(minHeight: 80).focused($focused)
                    .onAppear { focused = true }
                    .onChange(of: focused) { _, now in if !now { apply() } }
                    .onDisappear { apply() }
                HStack {
                    Button("적용") { apply() }.keyboardShortcut(.defaultAction)
                    Button("취소") { editing = false }
                }
            }
        } else {
            LivePageMarkdown(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { draft = text; editing = true }
                .contextMenu { Button("고치기") { draft = text; editing = true } }
                .accessibilityAction(named: "고치기") { draft = text; editing = true }
        }
    }
}

struct LivePageCellField: View {
    let text: String
    let commit: (String) -> Void
    @State private var draft: String
    @FocusState private var focused: Bool

    init(text: String, commit: @escaping (String) -> Void) { self.text = text; self.commit = commit; _draft = State(initialValue: text) }

    var body: some View {
        TextField("", text: $draft).textFieldStyle(.plain).font(.callout).focused($focused)
            .onSubmit { if draft != text { commit(draft) } }
            .onChange(of: focused) { _, now in if !now, draft != text { commit(draft) } }
            .onChange(of: text) { _, new in if !focused { draft = new } }
    }
}

public enum LivePageLines {
    private static let timeLock = NSLock()
    nonisolated(unsafe) private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "M월 d일 HH:mm"
        return f
    }()

    public static func time(_ date: Date) -> String {
        timeLock.withLock { timeFormatter.string(from: date) }
    }

    public static func status(_ page: LivePage) -> [String] {
        var lines: [String] = []
        if page.kind.isDasks { lines.append(page.refreshedAt.map { "새로 고침 \(time($0))" } ?? "아직 새로 고치지 않음") }
        if let error = page.refreshError { lines.append("새로 고침 실패 \(page.refreshErrorAt.map(time) ?? ""): \(error)") }
        if let note = page.saveNote { lines.append(note) }
        else if let saved = page.saved { lines.append("one-memory 저장 \(time(saved.at)) · \(saved.record)") }
        return lines
    }
}

#if os(macOS)
import AppKit

@MainActor @Observable public final class LivePagesModel {
    public private(set) var pages: [LivePage] = []
    public var selectedID: String? { didSet { if visible { service.setOnScreen(selectedID) } } }
    @ObservationIgnored private var visible = false
    public var line: String?
    public var busy = false
    @ObservationIgnored let service: any LivePageService
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var timer: Timer?

    public init(service: any LivePageService) {
        self.service = service
        reload()
        observer = NotificationCenter.default.addObserver(forName: LivePages.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    public var selected: LivePage? { pages.first { $0.id == selectedID } }

    public func reload() {
        pages = service.pages().sorted { $0.updated > $1.updated }
        if selectedID.map({ id in !pages.contains { $0.id == id } }) ?? true { selectedID = pages.first?.id }
    }

    public func appeared() {
        visible = true
        service.setOnScreen(selectedID)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSelected(quiet: true) }
        }
        refreshSelected(quiet: true)
    }

    public var refreshes: Bool { timer != nil }

    public func disappeared() { visible = false; timer?.invalidate(); timer = nil; service.setOnScreen(nil) }

    public func select(_ id: String?) { selectedID = id; line = nil; refreshSelected(quiet: true) }

    public func refreshSelected(quiet: Bool = false) {
        guard let page = selected, page.kind.isDasks else { return }
        Task { do { _ = try await service.refresh(page.id) } catch { if !quiet { line = error.localizedDescription } } }
    }

    public func edit(_ id: String, _ key: String, _ content: LiveBlockContent) {
        do { _ = try service.edit(id, key: key, content: content); line = nil } catch { line = error.localizedDescription }
    }

    public func addChecklist() {
        guard let id = selectedID else { return }
        do { _ = try service.add(id, content: .checklist([LiveCheckItem(text: "할 일")])) } catch { line = error.localizedDescription }
    }

    public func setBackground(_ minutes: Int?) {
        guard let id = selectedID else { return }
        do { _ = try service.setBackground(id, minutes: minutes) } catch { line = error.localizedDescription }
    }

    public func delete() {
        guard let id = selectedID else { return }
        do { try service.delete(id) } catch { line = error.localizedDescription }
    }

    public func save() {
        guard let id = selectedID, !busy else { return }
        busy = true
        Task { line = await service.save(id); busy = false }
    }
}

public struct LivePagesScreen: View {
    @Bindable var model: LivePagesModel
    public init(model: LivePagesModel) { self.model = model }
    static let backgroundChoices: [(String, Int?)] = [("열 때만", nil), ("15분마다", 15), ("1시간마다", 60), ("하루마다", 1440)]

    public var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
                ForEach(model.pages) { page in
                    VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                        Text(page.title).lineLimit(1)
                        Text(LivePageLines.time(page.updated)).font(.caption).foregroundStyle(.secondary)
                    }.tag(Optional(page.id))
                }
            }
            .frame(width: 210)
            Divider()
            if let page = model.selected { detail(page) } else {
                ContentUnavailableView("페이지 없음", systemImage: "doc.text", description: Text("말 예시: Darvis 보드 보여줘"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func detail(_ page: LivePage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    Text(page.title).font(.title2.weight(.semibold))
                    ForEach(LivePageLines.status(page), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    if let line = model.line { Text(line).font(.caption).foregroundStyle(.orange) }
                }
                Spacer()
                if page.kind.isDasks {
                    Picker("백그라운드", selection: Binding(get: { page.backgroundMinutes ?? 0 }, set: { model.setBackground($0 == 0 ? nil : $0) })) {
                        ForEach(Self.backgroundChoices, id: \.0) { Text($0.0).tag($0.1 ?? 0) }
                    }.frame(width: 170)
                    Button("새로 고침", systemImage: "arrow.clockwise") { model.refreshSelected() }
                }
                Menu("더 보기") {
                    Button("체크리스트 추가") { model.addChecklist() }
                    Button("지우기", role: .destructive) { model.delete() }
                }.fixedSize()
                Button(model.busy ? "저장 중…" : "저장") {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    DispatchQueue.main.async { model.save() }
                }.disabled(model.busy).keyboardShortcut("s")
            }
            .darvisPadding(.roomy)
            Divider()
            ScrollView { LivePageBlocksView(page: page) { model.edit(page.id, $0, $1) }.darvisPadding(.roomy) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
#endif
