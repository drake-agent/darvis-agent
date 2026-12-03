import SwiftUI
import DarvisCore

struct ResearchReceipt: View {
    @Environment(\.colorScheme) private var scheme
    let report: ResearchResult
    let canOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisTheme.sectionSpacing) {
            Divider()
            if let summary = report.summary {
                AnswerText(summary).font(.body).textSelection(.enabled)
            } else {
                Text("확인 못 한 출처 있음 · 종합 추천 없음")
                    .font(.callout).foregroundStyle(.darvisSecondary)
            }
            ForEach(Array(report.candidates.enumerated()), id: \.element.id) { index, candidate in
                let readable = candidate.page != nil && candidate.issue == nil && !candidate.points.isEmpty
                VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                    HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                        Text("\(index + 1)")
                            .font(.body)
                            .monospacedDigit()
                            .foregroundStyle(.darvisSecondary)
                        Text(verbatim: candidate.name)
                            .font(.body.weight(.medium))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !readable {
                        Text("근거 확인 필요").font(.captionFloor.weight(.medium)).foregroundStyle(DarvisTheme.attention(for: scheme))
                    }
                    if let issue = candidate.issue {
                        Text(verbatim: issue).font(.callout).foregroundStyle(.darvisSecondary)
                    }
                    ForEach(Array(candidate.points.enumerated()), id: \.offset) { _, point in
                        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                            Text(verbatim: point.label).font(.captionFloor.weight(.medium)).foregroundStyle(.darvisSecondary)
                            Text(verbatim: point.value).font(.callout).textSelection(.enabled)
                        }
                    }
                    DisclosureGroup("근거와 출처") {
                        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
                            ForEach(Array(candidate.points.enumerated()), id: \.offset) { _, point in
                                Text(verbatim: "“\(point.quote)”").font(.callout).textSelection(.enabled)
                            }
                            if let page = candidate.page {
                                Text(verbatim: page.title).font(.caption.weight(.medium))
                                Text("읽은 시각 \(page.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.darvisSecondary)
                                if page.isTruncated { Text("출처 앞부분만 읽음").font(.caption).foregroundStyle(.darvisSecondary) }
                                DisclosureGroup("읽은 글 전체") {
                                    Text(verbatim: page.text).font(.callout).textSelection(.enabled).darvisPadding(.vertical, .compact)
                                }
                            }
                            let url = candidate.page?.sourceURL ?? candidate.sourceURL
                            Text(verbatim: url.absoluteString).font(.caption).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if let engine = report.engine {
                                Text(verbatim: engine).font(.caption).foregroundStyle(.darvisSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if url.scheme == "https", (try? WebReadCommand.validatedURL(url.absoluteString)) != nil {
                                Link(destination: url) {
                                    Label("원문 열기", systemImage: "arrow.up.right").font(.callout.weight(.medium))
                                        .darvisPadding(.horizontal, .roomy).frame(minHeight: 44)
                                }.buttonStyle(.darvisGlass(Capsule())).foregroundStyle(.primary).disabled(!canOpen)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.darvisPadding(.vertical, .compact)
                    }.font(.callout).tint(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if index < report.candidates.count - 1 { Divider() }
            }
            if !report.caveats.isEmpty {
                DisclosureGroup("확인하지 못한 점") {
                    VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                        ForEach(Array(report.caveats.enumerated()), id: \.offset) { _, text in Text(verbatim: text) }
                    }.font(.callout).darvisPadding(.vertical, .compact)
                }.font(.callout).tint(.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}
