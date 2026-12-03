#if os(iOS)
import SwiftUI
import DarvisCore

public struct PhoneThoughtsView: View {
    @Bindable var thoughts: PhoneThoughts
    var onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(thoughts: PhoneThoughts, onClose: @escaping () -> Void) {
        self.thoughts = thoughts; self.onClose = onClose
    }

    public var body: some View {
        NavigationStack(path: $thoughts.path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let notice = thoughts.notice {
                        Label(notice, systemImage: "wifi.slash").font(.caption).foregroundStyle(.darvisSecondary)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    }
                    ForEach(thoughts.summaries) { summary in
                        NavigationLink(value: summary.id) { row(summary) }
                            .buttonStyle(.plain).phoneTapTick()
                        Divider().opacity(0.4)
                    }
                }
                .padding(.horizontal, DarvisTheme.horizontalPadding).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .overlay {
                if thoughts.summaries.isEmpty {
                    if thoughts.isLoading { ProgressView() }
                    else { ContentUnavailableView("생각 녹음 없음", systemImage: "waveform", description: Text("Mac에서 녹음한 메모가 여기에 보임")) }
                }
            }
            .refreshable { await thoughts.refresh() }
            .task { await thoughts.refresh() }
            .darvisCanvas()
            .navigationTitle("생각 녹음")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { thoughts.close(); onClose() }
                        .labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
                        .accessibilityLabel("생각 녹음 닫기")
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let memo = thoughts.memo(id) { PhoneThoughtMemoView(memo: memo) }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
    }

    private func row(_ summary: ThoughtSummary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text(verbatim: summary.title ?? PhoneThoughtMemoView.date(summary.startedAt))
                    .font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                Text(verbatim: "\(PhoneThoughtMemoView.date(summary.startedAt)) · \(ThoughtRecord.clock(summary.duration))")
                    .font(.caption).foregroundStyle(.darvisSecondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            if summary.status != .done {
                Text(verbatim: summary.status.title).font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
    }
}

public struct PhoneThoughtMemoView: View {
    @Bindable var memo: PhoneThoughtMemo
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    public init(memo: PhoneThoughtMemo) { self.memo = memo }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {  // design-ok:
                Text(verbatim: "\(Self.date(memo.summary.startedAt)) · \(ThoughtRecord.clock(memo.summary.duration))")
                    .font(.caption).foregroundStyle(.darvisSecondary).monospacedDigit()
                switch memo.phase {
                case .loading(let progress):
                    ProgressView(value: progress) { Text("메모 받는 중").font(.caption).foregroundStyle(.darvisSecondary) }
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.darvisSecondary)
                case .ready:
                    ready
                }
            }
            .padding(DarvisTheme.horizontalPadding).frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity)
        }
        .darvisCanvas()
        .navigationTitle(memo.summary.title ?? "생각 녹음")
        .navigationBarTitleDisplayMode(.inline)
        .task { await memo.load() }
        .onDisappear { memo.stop() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { memo.pause() } }
    }

    @ViewBuilder private var ready: some View {
        if let notice = memo.notice {
            Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.darvisSecondary)
        }
        if memo.playable { playback } else if memo.summary.status != .done {
            Text(verbatim: memo.summary.status.title).font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary)
        }
        if let record = memo.record {
            transcript(record)
            if let organized = record.organized, !organized.memos.isEmpty {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    Text("메모 \(organized.memos.count)개").font(.callout.weight(.semibold)).foregroundStyle(.darvisSecondary)
                    ForEach(organized.memos) { card($0) }
                }
            }
        }
    }

    private var playback: some View {
        let playing = memo.player?.isPlaying == true
        return HStack(spacing: DarvisSpace.regular.value) {
            Button { memo.togglePlay() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.title3.weight(.semibold))
                    .frame(width: 48, height: 48).darvisGlass(in: Circle())
            }
            .buttonStyle(.plain).foregroundStyle(.primary).phoneTapTick()
            .accessibilityLabel(playing ? "일시 정지" : "녹음 듣기")
            Text(verbatim: "\(ThoughtRecord.clock(memo.player?.time ?? 0)) / \(ThoughtRecord.clock(memo.player?.total ?? memo.summary.duration))")
                .font(.callout).foregroundStyle(.darvisSecondary).monospacedDigit()
            if let problem = memo.player?.problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.darvisSecondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func transcript(_ record: ThoughtRecord) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("받아쓴 글").font(.callout.weight(.semibold)).foregroundStyle(.darvisSecondary)
            if ThoughtTimedTranscript.hasWords(record), let timeline = memo.timeline {
                ThoughtTimedTranscript(record: record, timeline: timeline, highlighted: memo.currentIndex,
                                       ink: .primary, accent: DarvisTheme.accent(for: scheme))
                    .equatable()
                    .environment(\.openURL, OpenURLAction { url in
                        guard let index = ThoughtTimedTranscript.index(of: url, in: timeline) else { return .discarded }
                        memo.tapWord(index)
                        return .handled
                    })
            } else if let text = record.transcript, !text.isEmpty {
                Text(verbatim: text).font(.callout).foregroundStyle(.primary).textSelection(.enabled)
            } else {
                Text("받아쓴 글 없음").font(.callout).foregroundStyle(.darvisSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func card(_ item: ThoughtMemo) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(verbatim: item.title).font(.callout.weight(.semibold))
            Text(verbatim: item.body).font(.callout).foregroundStyle(.darvisSecondary).textSelection(.enabled)
        }
        .darvisPadding(.regular).frame(maxWidth: .infinity, alignment: .leading)
        .darvisGlass(in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M월 d일 a h:mm"
        return formatter
    }()
    static func date(_ date: Date) -> String { formatter.string(from: date) }
}
#endif
