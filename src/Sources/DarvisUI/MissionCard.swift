import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension TaskRecord {
    package var missionStatusLine: String? {
        guard kind == .mission, status == .queued || status == .running else { return nil }
        return "임무 중 · \(mission?.rows.count ?? 0) 찾음"
    }
}

package struct MissionCard: View {
    let task: TaskRecord
    let marksPreview: Bool
    let isPreview: Bool
    let canCancel: Bool
    let onCancel: () -> Void
    let onWindow: (() -> Void)?

    package init(task: TaskRecord, marksPreview: Bool, isPreview: Bool, canCancel: Bool, onCancel: @escaping () -> Void,
                 onWindow: (() -> Void)? = nil) {
        self.task = task
        self.marksPreview = marksPreview
        self.isPreview = isPreview
        self.canCancel = canCancel
        self.onCancel = onCancel
        self.onWindow = onWindow
    }

    private var showsWindow: Bool { onWindow != nil && task.status == .running && mission?.browser == "chrome" }

    private var openPageHint: LocalizedStringKey { isPreview ? "미리보기에서는 열지 않아요" : "출처 페이지를 이 기기의 브라우저에서 엽니다" }

    @Environment(\.darvisNotch) private var notch
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    @State private var tableWidth: CGFloat = 0
    @State private var scrollContentWidth: CGFloat = 0
    @State private var rowsHeight: CGFloat = 0
    @State private var copiedDraft: Int?

    package static let tableMaxHeight: CGFloat = 180
    private static let tableInset: CGFloat = 12

    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }
    private var mission: MissionState? { task.mission }
    private var rows: [MissionRow] { mission?.rows ?? [] }
    private var columns: [String] { mission?.columns ?? MissionState.defaultColumns }
    private var isWorking: Bool { !task.status.isTerminal }
    private var browserLabel: String? {
        guard let browser = mission?.browser else { return nil }
        return browser == "chrome" ? "Chrome 임무 창" : "공개 웹"
    }
    private var headline: String {
        if let narration = mission?.narration, !narration.isEmpty { return narration }
        return task.progress.isEmpty ? task.status.title : task.progress
    }
    private var wideTable: Bool {
        MissionTableLayout.isWide(containerWidth: tableWidth, columns: columns.count)
    }

    package var body: some View {
        MissionOfferedWidth {
            VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                header
                if isWorking { headlineRow } else { outcome }
                if showsWindow, let onWindow { windowButton(onWindow) }
                counters
                if !rows.isEmpty { table }
                if !isWorking { csvButton }
                if !isWorking, let drafts = mission?.drafts, !drafts.isEmpty { draftList(drafts) }
                steps
            }
            .padding(.vertical, DarvisTheme.sectionSpacing)
            .foregroundStyle(notch ? DarvisNotchStyle.accent : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                if !notch { Divider() }
            }
        }
        .background {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
                    let width = floor(new)
                    if MissionTableLayout.acceptsWidth(width, current: tableWidth) { tableWidth = width }
                }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(marksPreview ? "예시. " : "")임무. \(task.title). \(task.status.title)")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DarvisSpace.regular.value) {
            Text(verbatim: task.title)
                .font(isWorking ? .headline.weight(.medium) : .callout)
                .foregroundStyle(isWorking ? Color.primary : Color.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if !isWorking {
                Text(verbatim: task.status.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DarvisTheme.statusColor(task.status, for: colorScheme))
                    .fixedSize()
            }
            if isWorking {
                Button(action: onCancel) {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.darvisGlass(Circle()))
                .disabled(!canCancel || task.status == .cancelling)
                .opacity(task.status == .cancelling ? 0.4 : 1)
                .accessibilityLabel(task.status == .cancelling ? "\(StatusWord.stopping) · \(task.title)" : "멈추기 · \(task.title)")
                .accessibilityHint("찾은 내용은 표에 남음")
            }
        }
    }

    private func windowButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(mission?.needsPerson != nil ? "창 보기 · \(MissionState.loginNeeded)" : "창 보기", systemImage: "macwindow")
                .font(.callout.weight(.medium))
        }
        .buttonStyle(.bordered)
        .tint(mission?.needsPerson != nil ? DarvisTheme.attention(for: colorScheme) : nil)
        .accessibilityHint("Mac의 Chrome 임무 창 그림")
    }

    private var headlineRow: some View {
        HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
            if task.status == .running { ProgressView().controlSize(.small) }
            ZStack(alignment: .topLeading) {
                Text(verbatim: headline)
                    .font(.callout)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(headline)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? DarvisNotchMotion.reducedFade : .easeInOut(duration: 0.2), value: headline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(headline)
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder private var outcome: some View {
        if let result = task.result, !result.isEmpty {
            AnswerText(result)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = task.error, !error.isEmpty {
            Text(verbatim: error)
                .font(.callout)
                .foregroundStyle(DarvisTheme.error(for: colorScheme))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var counters: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(verbatim: "페이지 \(mission?.pagesOpened ?? 0) · 찾음 \(rows.count)")
                .font(.callout.weight(.medium))
                .monospacedDigit()
            Spacer(minLength: 8)
            if let browserLabel {
                Label(browserLabel, systemImage: mission?.browser == "chrome" ? "macwindow" : "globe")
                    .font(.caption)
                    .foregroundStyle(.darvisSecondary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("읽은 페이지 \(mission?.pagesOpened ?? 0)개, 찾은 항목 \(rows.count)개" + (browserLabel.map { ", \($0)" } ?? ""))
    }

    @ViewBuilder private var tableBody: some View {
        Group {
            if wideTable {
                VStack(alignment: .leading, spacing: 0) {
                    columnHeader
                    ScrollView(.vertical) {
                        tableRows
                            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { new in
                                if MissionTableLayout.acceptsHeight(new, current: rowsHeight) { rowsHeight = new }
                            }
                    }
                    .frame(height: min(max(rowsHeight, 44), Self.tableMaxHeight))
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(isWorking ? .bottom : nil, for: .sizeChanges)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("찾은 내용 표, \(rows.count)행")
            } else {
                narrowTable
            }
        }
    }

    @ViewBuilder private var table: some View {
        tableBody
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .darvisFieldSurface()
    }

    private var narrowRowHeight: CGFloat { 40 }
    private var narrowTableHeight: CGFloat {
        min(max(CGFloat(rows.count) * narrowRowHeight + 28, 44), Self.tableMaxHeight)
    }

    private var narrowTable: some View {
        ScrollView(.vertical) {
            MissionOfferedWidth {
                if scrollContentWidth > 1 {
                    narrowColumns(width: scrollContentWidth)
                } else {
                    Color.clear.frame(maxWidth: .infinity).frame(height: narrowTableHeight)
                }
            }
            .background {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self) { floor($0.size.width) } action: { new in
                        if MissionTableLayout.acceptsWidth(new, current: scrollContentWidth) {
                            scrollContentWidth = new
                        }
                    }
            }
        }
        .frame(height: narrowTableHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("찾은 내용 표, \(rows.count)행")
    }

    private func narrowColumns(width: CGFloat) -> some View {
        let sticky = MissionTableLayout.stickyWidth(width)
        let scrolled = MissionTableLayout.scrolledWidth(width)
        return HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: columns.first ?? "")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.darvisSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: sticky, height: 28, alignment: .leading)
                        .accessibilityHidden(true)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        Button { open(row.sourceURL) } label: {
                            Text(verbatim: shownCell(row, 0))
                                .font(.callout.weight(.medium))
                                .lineLimit(2)
                                .frame(width: sticky, height: narrowRowHeight, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.darvisPress)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(rowLabel(row, number: index + 1))
                        .accessibilityHint(openPageHint)
                        .accessibilityAction(named: Text("출처 열기")) { open(row.sourceURL) }
                    }
                }
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: DarvisSpace.compact.value) {
                            ForEach(Array(columns.dropFirst().enumerated()), id: \.offset) { _, name in
                                Text(verbatim: name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(width: MissionTableLayout.minimumColumnWidth, alignment: .leading)
                            }
                            Color.clear.frame(width: MissionTableLayout.siteWidth)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.darvisSecondary)
                        .frame(height: 28, alignment: .leading)
                        .accessibilityHidden(true)
                        ForEach(rows) { row in
                            HStack(spacing: DarvisSpace.compact.value) {
                                ForEach(Array(columns.indices.dropFirst()), id: \.self) { index in
                                    Text(verbatim: shownCell(row, index))
                                        .font(.callout)
                                        .lineLimit(2)
                                        .frame(width: MissionTableLayout.minimumColumnWidth, alignment: .leading)
                                }
                                site(row).frame(width: MissionTableLayout.siteWidth, alignment: .leading)
                            }
                            .frame(height: narrowRowHeight, alignment: .leading)
                            .accessibilityHidden(true)
                        }
                    }
                }
                .frame(width: scrolled)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.85),
                                             .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
            }
            .padding(.horizontal, Self.tableInset)
    }

    private var columnHeader: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, name in
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Color.clear.frame(width: MissionTableLayout.siteWidth, height: 1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.darvisSecondary)
        .padding(.horizontal, Self.tableInset)
        .darvisPadding(.top, .compact)
        .darvisPadding(.bottom, .tight)
        .accessibilityHidden(true)
    }

    private var tableRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                rowButton(row, number: index + 1)
                    .overlay(alignment: .top) {
                        if index > 0 { Divider().opacity(0.6) }
                    }
                    .transition(reduceMotion ? .opacity
                                : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
            }
        }
        .animation(reduceMotion ? DarvisNotchMotion.reducedFade : .spring(duration: 0.25, bounce: 0), value: rows.map(\.id))
    }

    private func rowButton(_ row: MissionRow, number: Int) -> some View {
        Button { open(row.sourceURL) } label: {
            Group {
                if wideTable { wideRow(row) } else { stackedRow(row) }
            }
            .padding(.horizontal, Self.tableInset)
            .darvisPadding(.vertical, .compact)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.darvisPress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowLabel(row, number: number))
        .accessibilityHint(openPageHint)
    }

    private func wideRow(_ row: MissionRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            ForEach(Array(columns.indices), id: \.self) { index in
                Text(verbatim: shownCell(row, index))
                    .font(index == 0 ? .callout.weight(.medium) : .callout)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            site(row).frame(width: MissionTableLayout.siteWidth, alignment: .leading)
        }
    }

    private func stackedRow(_ row: MissionRow) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(verbatim: shownCell(row, 0))
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(columns.indices.dropFirst()), id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                    Text(verbatim: columns[index]).font(.caption).foregroundStyle(.darvisSecondary).fixedSize()
                    Text(verbatim: shownCell(row, index)).font(.callout).lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            site(row)
        }
    }

    private func site(_ row: MissionRow) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Text(verbatim: Self.siteName(row.sourceURL)).lineLimit(1).truncationMode(.middle)
            Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(.darvisSecondary)
    }

    private func cell(_ row: MissionRow, _ index: Int) -> String {
        row.cells.indices.contains(index) ? row.cells[index] : ""
    }

    private func shownCell(_ row: MissionRow, _ index: Int) -> String {
        let value = cell(row, index).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "—" : value
    }

    private func rowLabel(_ row: MissionRow, number: Int) -> String {
        let cells = columns.indices.map { "\(columns[$0]) \(cell(row, $0))" }
        return "\(number)행. " + cells.joined(separator: ", ") + ", 출처 \(Self.siteName(row.sourceURL))"
    }

    @ViewBuilder private var csvButton: some View {
        #if os(macOS)
        if let path = mission?.csvPath {
            Button {
                guard !isPreview else { return }
                openURL(URL(fileURLWithPath: path))
            } label: {
                Label("CSV 열기", systemImage: "tablecells")
                    .font(.callout.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.darvisGlass(Capsule()))
            .disabled(marksPreview || !FileManager.default.fileExists(atPath: path))
            .accessibilityHint("표를 CSV 파일로 이 Mac에서 엽니다")
        }
        #endif
    }

    private func draftList(_ drafts: [MissionDraft]) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            Text(verbatim: "메시지 초안 \(drafts.count)개")
                .font(.callout.weight(.medium))
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(drafts.enumerated()), id: \.offset) { index, draft in
                draftRow(draft, index: index)
            }
        }
    }

    private func draftRow(_ draft: MissionDraft, index: Int) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Text(verbatim: draft.recipient)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: draft.channel)
                    .font(.caption)
                    .foregroundStyle(.darvisSecondary)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .hairline)
                    .background(DarvisTheme.fieldFill, in: Capsule())
                    .fixedSize()
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("초안 \(index + 1). 받는 사람 \(draft.recipient), \(draft.channel)")
            Text(verbatim: draft.text)
                .font(.callout)
                .lineSpacing(DarvisLeading.tight.value)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DarvisSpace.compact.value) {
                Button { copy(draft.text, index: index) } label: {
                    Label(copiedDraft == index ? "복사됨" : "복사", systemImage: copiedDraft == index ? "checkmark" : "doc.on.doc")
                        .font(.callout.weight(.medium))
                        .darvisPadding(.horizontal, .roomy)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.darvisGlass(Capsule()))
                .fixedSize()
                .accessibilityLabel("초안 복사. \(draft.recipient)")
                if Self.pageURL(draft.url) != nil {
                    Button { open(draft.url) } label: {
                        Label("페이지 열기", systemImage: "arrow.up.right")
                            .font(.callout.weight(.medium))
                            .darvisPadding(.horizontal, .roomy)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.darvisGlass(Capsule()))
                    .disabled(marksPreview)
                    .fixedSize()
                    .accessibilityLabel("페이지 열기. \(draft.recipient)")
                    .accessibilityHint("기본 브라우저에서 페이지 열기")
                }
                Spacer(minLength: 0)
            }
        }
        .darvisPadding(.regular)
        .darvisFieldSurface()
    }

    private var distinctGoal: String? {
        guard let goal = mission?.goal.trimmingCharacters(in: .whitespacesAndNewlines), !goal.isEmpty else { return nil }
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return goal == title || goal == prompt ? nil : goal
    }

    @ViewBuilder private var steps: some View {
        if let latest = mission?.steps.last {
            stepLog(latest: latest)
        }
    }

    private func stepLog(latest: MissionStep) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                if let distinctGoal {
                    Text(verbatim: "목표 · \(distinctGoal)")
                        .font(.caption)
                        .foregroundStyle(.darvisSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let recent = mission?.steps.suffix(8).reversed(), !recent.isEmpty {
                    ForEach(Array(recent.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                            Text(verbatim: step.text)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text(verbatim: step.at.formatted(.relative(presentation: .named)))
                                .font(.caption)
                                .foregroundStyle(.darvisSecondary)
                                .monospacedDigit()
                                .fixedSize()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .darvisPadding(.vertical, .compact)
        } label: {
            Text(verbatim: "\(latest.text) · \(latest.at.formatted(.relative(presentation: .named)))")
                .font(.callout)
                .lineLimit(1)
                .accessibilityLabel("진행 기록. \(latest.text)")
        }
        .tint(.secondary)
    }

    private func open(_ address: String?) {
        guard !isPreview, let url = Self.pageURL(address) else { return }
        openURL(url)
    }

    private func copy(_ text: String, index: Int) {
        Pasteboard.copy(text)
        copiedDraft = index
        DarvisAnnouncer.announce("초안을 복사했어요")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiedDraft == index { copiedDraft = nil }
        }
    }

    static func pageURL(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), url.scheme?.lowercased() == "https",
              let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func siteName(_ address: String) -> String {
        guard let host = URL(string: address)?.host(), !host.isEmpty else { return address }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
