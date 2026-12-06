import SwiftUI
import DarvisCore

struct CodexApprovalForm: View {
    let request: CodexApprovalRequest
    var conversation = false
    var agent: CodingAgent? = nil
    let isEnabled: Bool
    let isSubmitting: Bool
    let onDecision: (CodexApprovalDecision) -> Void
    var offersStandingDecisions: Bool { request.offersStandingDecisions(conversation: conversation) }
    @Environment(\.colorScheme) private var colorScheme
    @State private var detailsHeight: CGFloat = 0
    static let detailsCap: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisTheme.sectionSpacing) {
            Divider().darvisPadding(.top, .tight)
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                HStack(spacing: DarvisSpace.compact.value) {
                    if let agent { AgentGlyph(agent: agent) }
                    Text(title)
                        .font(DarvisTheme.decisionHeading)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(consequence)
                    .font(.callout).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                ApprovalDetails(request: request, conversation: conversation)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
            }
            .frame(height: min(max(detailsHeight, 1), Self.detailsCap))
            .id(request.id)
            TimelineView(.explicit([Date.distantPast, request.expiresAt])) { context in
                let expired = request.expiresAt <= context.date
                let locked = !isEnabled || isSubmitting || expired
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    DecisionButtons(
                        secondary: [DecisionAction(CodexApprovalDecision.decline.title, identifier: "approval-decline") { onDecision(.decline) }],
                        primary: request.diffCut ? nil : DecisionAction("허용", accessibilityLabel: CodexApprovalDecision.accept.title,
                                                identifier: "approval-accept") { onDecision(.accept) },
                        leading: { if !locked { standingMenu } },
                        accessory: { countdown(expired: expired) })
                    .tallOnMac(true)
                    .disabled(locked)
                    if request.diffCut {
                        Text(CodexFileChange.cutNote)
                            .font(.callout).foregroundStyle(.darvisSecondary)
                    }
                    if expired {
                        Text("확인 시간 지남 · 새로 오면 다시 표시")
                            .font(.callout).foregroundStyle(.darvisSecondary)
                    }
                }
                .onChange(of: expired) { _, isExpired in
                    if isExpired { DarvisAnnouncer.announce("실행 확인 시간 지남", priority: .high) }
                }
            }
            if isSubmitting {
                HStack(spacing: DarvisSpace.compact.value) { ProgressView().controlSize(.small); Text("결정 보내는 중") }
                    .font(.caption).foregroundStyle(.darvisSecondary)
            }
            DisclosureGroup("허용 범위") {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    Text(scope)
                    if !request.diffCut { Text("‘허용’: 이번 한 번만") }
                    if offersStandingDecisions {
                        Text("‘\(CodexApprovalDecision.acceptAlways.title)’: 이 명령·폴더, 또는 이 프로젝트 전체 파일 변경은 다음부터 자동")
                    }
                }
                .font(.caption).foregroundStyle(.darvisSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .darvisPadding(.top, .tight)
            }
            .font(.callout).tint(.secondary)
        }
    }

    private var tabRead: Bool { ChromeTabConsent.isRead(request) }

    private var title: String {
        if tabRead { return "연결한 Chrome 탭을 읽을까요?" }
        if conversation { return "Darvis가 이 동작을 할까요?" }
        switch request.kind {
        case .browser: return "Chrome에서 이 동작을 할까요?"
        case .command: return "이 명령을 실행할까요?"
        case .fileChange: return "파일 변경을 적용할까요?"
        }
    }

    private var consequence: String {
        if tabRead { return "로그인한 페이지 내용 포함 · 클릭·입력 없음" }
        if conversation { return "거절하면 실행 없음" }
        switch request.kind {
        case .browser: return "클릭·입력이 사이트로 전달됨"
        case .command: return "Mac의 다른 파일·네트워크에도 영향 가능"
        case .fileChange: return "지운 내용 자동 복원 없음"
        }
    }

    private var scope: String {
        if tabRead { return "지금 탭의 제목·주소·본문 한 번 읽기" }
        if conversation { return "대화 속 이 동작만 한 번 실행" }
        switch request.kind {
        case .browser: return "연결한 탭에서 표시된 동작 하나만 실행"
        case .command: return "표시된 명령만 표시된 위치에서 실행"
        case .fileChange: return "표시된 파일 변경만 허용"
        }
    }

    @ViewBuilder private var standingMenu: some View {
        if offersStandingDecisions {
            Menu {
                Button(CodexApprovalDecision.acceptForSession.title) { onDecision(.acceptForSession) }
                Button(CodexApprovalDecision.acceptAlways.title) { onDecision(.acceptAlways) }
            } label: {
                DecisionLinkLabel(tall: true) { Text("다른 허용 방법") }
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize()
            .accessibilityLabel("다른 허용 방법")
            .accessibilityIdentifier("approval-more")
        }
    }

    @ViewBuilder private func countdown(expired: Bool) -> some View {
        if !expired { ApprovalCountdown(expiresAt: request.expiresAt) }
    }
}

private struct ApprovalCountdown: View {
    let expiresAt: Date
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(expiresAt.timeIntervalSince(context.date).rounded(.up)))
            Text(verbatim: ElapsedClock.text(TimeInterval(remaining)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(remaining <= 10 ? AnyShapeStyle(DarvisTheme.attention(for: scheme)) : AnyShapeStyle(.secondary))
                .accessibilityLabel("확인 남은 시간 \(remaining / 60)분 \(remaining % 60)초")
        }
    }
}

struct ApprovalDetails: View {
    let request: CodexApprovalRequest
    var conversation = false
    @State private var reasonExpanded = false
    @State private var filesExpanded = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            reasonBlock; commandBlock; boxBlock
            locationBlock; fileBlock
        }
    }

    private var reasonIsLong: Bool {
        guard let reason = request.reason else { return false }
        return reason.count > 160 || reason.filter({ $0 == "\n" }).count > 3
    }

    @ViewBuilder private var reasonBlock: some View {
        if let reason = request.reason, !reason.isEmpty {
            if reasonIsLong, reasonExpanded {
                ScrollView {
                    reasonText(reason)
                }
                .frame(maxHeight: 140)
                foldButton("접기") { reasonExpanded = false }
            } else {
                reasonText(reason).lineLimit(reasonIsLong ? 4 : nil)
                if reasonIsLong { foldButton("더 보기") { reasonExpanded = true } }
            }
        }
    }

    private func reasonText(_ reason: String) -> some View {
        Text(verbatim: DisplaySoftBreak.text(reason))
            .font(.callout).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var commandBlock: some View {
        if let command = request.command {
            let shown = ApprovalCommandLayout.display(command)
            let commandText = Text(verbatim: shown)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .darvisPadding(.regular)
            if ApprovalCommandLayout.scrolls(shown) {
                ScrollView { commandText.darvisFieldSurface() }.frame(maxHeight: 160)
            } else {
                commandText.darvisFieldSurface()
            }
        }
    }

    @ViewBuilder private var boxBlock: some View {
        if let box = request.canvasBox {
            Text(verbatim: "상자: \(box.label ?? box.id)").font(.caption).foregroundStyle(.darvisSecondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var locationBlock: some View {
        if let cwd = request.cwd {
            VStack(alignment: .leading, spacing: DarvisTheme.pairSpacing) {
                Text(conversation ? "대상 앱" : request.kind == .browser ? "현재 페이지" : "실행 위치").font(.caption).foregroundStyle(.darvisSecondary)
                Text(verbatim: cwd).font(.caption).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(cwd)
            }
        }
    }

    @ViewBuilder private var fileBlock: some View {
        if request.files.isEmpty { EmptyView() } else { fileGroups }
    }

    @ViewBuilder private var fileGroups: some View {
        let grouped = Self.groups(request.files)
        if !grouped.prefix.isEmpty {
            Text(verbatim: grouped.prefix).font(.callout).foregroundStyle(.darvisSecondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                .help(grouped.prefix)
        }
        let shown = filesExpanded
            ? (groups: grouped.groups, files: request.files.count)
            : Self.limited(grouped.groups, to: 8)
        let hidden = request.files.count - shown.files
        Group {
            if filesExpanded, request.files.count > 8 {
                ScrollView { fileList(shown.groups) }.frame(maxHeight: 160)
            } else {
                fileList(shown.groups)
            }
        }
        if hidden > 0 {
            foldButton("파일 \(hidden)개 더 보기") { filesExpanded = true }
        } else if filesExpanded, request.files.count > 8 {
            foldButton("접기") { filesExpanded = false }
        }
    }

    private func fileList(_ groups: [FileGroup]) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            ForEach(groups) { group in
                if group.directory != "." || groups.count > 1 {
                    Text(verbatim: group.directory).font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                ForEach(group.files, id: \.path) { file in fileRow(file) }
            }
        }
    }

    private func fileRow(_ file: CodexFileChange) -> some View {
        let full = file.movePath.map { "\(file.path) → \($0)" } ?? file.path
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Image(systemName: mark(file.operation).symbol)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(mark(file.operation).color)
                    .accessibilityHidden(true)
                Text(verbatim: file.title).font(.caption.weight(.medium)).foregroundStyle(mark(file.operation).color)
                Text(verbatim: (file.path as NSString).lastPathComponent)
                    .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if let move = file.movePath {
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.darvisSecondary).accessibilityHidden(true)
                    Text(verbatim: (move as NSString).lastPathComponent)
                        .font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            .help(full)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(file.title) \(full)")
            ApprovalFileDiff(file: file, startsOpen: request.files.count == 1)
        }
    }

    private func mark(_ operation: String) -> (symbol: String, color: Color) {
        switch operation {
        case "add": ("plus", DarvisTheme.success(for: colorScheme))
        case "delete": ("minus", DarvisTheme.error(for: colorScheme))
        case "move": ("arrow.right", DarvisTheme.attention(for: colorScheme))
        default: ("pencil", Color.secondary)
        }
    }

    private func foldButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).font(.caption.weight(.medium)).foregroundStyle(.darvisSecondary)
        }
        .buttonStyle(.plain)
    }

    private static func groups(_ files: [CodexFileChange]) -> (prefix: String, groups: [FileGroup]) {
        let parents = files.map { ($0.path as NSString).deletingLastPathComponent }
        let prefix = commonDirectory(parents)
        var order: [String] = []
        var buckets: [String: [CodexFileChange]] = [:]
        for file in files {
            let parent = (file.path as NSString).deletingLastPathComponent
            let directory = relativeDirectory(parent, prefix: prefix)
            if buckets[directory] == nil { order.append(directory) }
            buckets[directory, default: []].append(file)
        }
        return (prefix, order.map { FileGroup(directory: $0, files: buckets[$0] ?? []) })
    }

    private static func limited(_ groups: [FileGroup], to limit: Int) -> (groups: [FileGroup], files: Int) {
        var remaining = limit
        var shown: [FileGroup] = []
        for group in groups {
            if remaining == 0 { break }
            let take = Array(group.files.prefix(remaining))
            shown.append(FileGroup(directory: group.directory, files: take))
            remaining -= take.count
        }
        return (shown, limit - remaining)
    }

    private static func commonDirectory(_ parents: [String]) -> String {
        guard var prefix = parents.first else { return "" }
        for parent in parents.dropFirst() {
            while !(prefix.isEmpty || parent == prefix || parent.hasPrefix(boundary(prefix))) {
                let next = (prefix as NSString).deletingLastPathComponent
                if next == prefix { prefix = ""; break }
                prefix = next
            }
            if prefix.isEmpty { break }
        }
        while prefix.count > 1, prefix.hasSuffix("/") { prefix.removeLast() }
        return prefix == "/" ? "" : prefix
    }

    private static func boundary(_ prefix: String) -> String {
        prefix.hasSuffix("/") ? prefix : prefix + "/"
    }

    private static func relativeDirectory(_ parent: String, prefix: String) -> String {
        guard !prefix.isEmpty, parent == prefix || parent.hasPrefix(boundary(prefix)) else {
            return parent.isEmpty ? "." : parent
        }
        var rest = parent.dropFirst(prefix.count)
        if rest.hasPrefix("/") { rest = rest.dropFirst() }
        let value = String(rest)
        return value.isEmpty ? "." : value
    }
}

private struct ApprovalFileDiff: View {
    let file: CodexFileChange
    @State private var open: Bool
    @Environment(\.colorScheme) private var scheme

    init(file: CodexFileChange, startsOpen: Bool) {
        self.file = file
        _open = State(initialValue: startsOpen)
    }

    var body: some View {
        let diff = ApprovalDiff(file.diff, operation: file.operation)
        DisclosureGroup(isExpanded: $open) {
            Text(colored(diff)).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true).darvisPadding(.vertical, .compact)
        } label: {
            HStack(spacing: DarvisSpace.compact.value) {
                Text("변경 내용")
                if diff.added > 0 { Text(verbatim: "+\(diff.added)").foregroundStyle(DarvisTheme.success(for: scheme)) }
                if diff.removed > 0 { Text(verbatim: "−\(diff.removed)").foregroundStyle(DarvisTheme.error(for: scheme)) }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
            .accessibilityLabel("변경 내용, \(diff.added)줄 추가, \(diff.removed)줄 삭제")
        }
        .font(.callout).tint(.secondary)
    }

    private func colored(_ diff: ApprovalDiff) -> AttributedString {
        var text = AttributedString()
        for (index, line) in diff.lines.enumerated() {
            var part = AttributedString(line.text + (index == diff.lines.count - 1 ? "" : "\n"))
            switch line.kind {
            case .added:
                part.foregroundColor = DarvisTheme.success(for: scheme)
                part.backgroundColor = DarvisTheme.success(for: scheme).opacity(0.12)
            case .removed:
                part.foregroundColor = DarvisTheme.error(for: scheme)
                part.backgroundColor = DarvisTheme.error(for: scheme).opacity(0.12)
            case .hunk: part.foregroundColor = .secondary
            case .context: break
            }
            text += part
        }
        return text
    }
}

private struct FileGroup: Identifiable {
    var directory: String
    var files: [CodexFileChange]
    var id: String { directory }
}
