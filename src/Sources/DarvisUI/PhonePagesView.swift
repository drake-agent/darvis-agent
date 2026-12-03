#if os(iOS)
import SwiftUI
import DarvisCore

public struct PhonePagesView: View {
    @Bindable var pages: PhonePages
    var onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    public init(pages: PhonePages, onClose: @escaping () -> Void) { self.pages = pages; self.onClose = onClose }

    public var body: some View {
        NavigationStack {
            List {
                if let notice = pages.notice { Label(notice, systemImage: "wifi.slash").font(.caption).foregroundStyle(.darvisSecondary) }
                ForEach(pages.summaries) { summary in
                    NavigationLink {
                        PhonePageDetail(pages: pages, id: summary.id).task { await pages.read(summary.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                            Text(verbatim: summary.title).font(.body)
                            Text(LivePageLines.time(summary.updated)).font(.caption).foregroundStyle(.darvisSecondary)
                        }
                    }
                }
            }
            .overlay {
                if pages.summaries.isEmpty {
                    if pages.isLoading { ProgressView() }
                    else { ContentUnavailableView("페이지 없음", systemImage: "doc.text", description: Text("Mac에서 연 Darvis 페이지가 여기에 보임")) }
                }
            }
            .refreshable { await pages.refresh() }
            .task { await pages.refresh() }
            .navigationTitle("페이지")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { onClose() }.labelStyle(.iconOnly).accessibilityLabel("페이지 닫기")
                }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
    }
}

struct PhonePageDetail: View {
    @Bindable var pages: PhonePages
    let id: String

    var body: some View {
        ScrollView {
            if let page = pages.open, page.id == id {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    Text(verbatim: page.title).font(.title3.weight(.semibold))
                    ForEach(LivePageLines.status(page), id: \.self) { Text($0).font(.caption).foregroundStyle(.darvisSecondary) }
                    LivePageBlocksView(page: page)
                }
                .padding(DarvisTheme.horizontalPadding).frame(maxWidth: .infinity, alignment: .leading)
            } else if let failure = pages.readFailure {
                VStack(spacing: DarvisSpace.regular.value) {
                    Label(failure, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.darvisSecondary)
                    Button("다시 읽기") { Task { await pages.read(id) } }
                }.darvisPadding(.page)
            } else {
                ProgressView().darvisPadding(.page)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
