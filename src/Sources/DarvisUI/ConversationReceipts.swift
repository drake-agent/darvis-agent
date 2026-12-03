import Foundation
import SwiftUI
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct PhoneStreamingAnswer: ViewModifier {
    let key: UUID
    let updatedAt: Date
    let text: String
    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .phoneEntrance("answer-\(key)", createdAt: updatedAt, offset: 7)
            .contentTransition(.opacity)
            .animation(.easeOut(duration: 0.22), value: text)
        #else
        content
        #endif
    }
}

struct BrowserReceipt: View {
    let action: BrowserAction
    let destination: URL
    let canOpen: Bool
    let sourceName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            Divider().darvisPadding(.vertical, .tight)
            HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                Image(systemName: action.operation == .search ? "magnifyingglass" : "globe")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    Text(verbatim: sourceName ?? (action.operation == .search ? action.value : (destination.host ?? action.value)))
                        .font(.headline).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if sourceName != nil || action.operation == .search {
                        Text(verbatim: destination.host ?? "")
                            .font(.caption).foregroundStyle(.darvisSecondary)
                    }
                }
            }
            Link(destination: destination) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: "arrow.up.right")
                    Text("여기서 열기")
                }
                    .foregroundStyle(.primary)
                    .frame(minHeight: 44)
                    .frame(maxWidth: .infinity)
                    .darvisGlass(in: Capsule())
            }
            .buttonStyle(.darvisPress)
            .disabled(!canOpen)
            .help(destination.absoluteString)
            .accessibilityHint("기본 브라우저에서 주소 열기")
        }
        .contextMenu { CopyAddressButton(url: destination) }
    }
}

struct CopyAddressButton: View {
    let url: URL
    var body: some View {
        Button {
            Pasteboard.copy(url.absoluteString)
            DarvisAnnouncer.announce("주소를 복사했어요")
        } label: {
            Label("주소 복사", systemImage: "doc.on.doc")
        }
    }
}

struct PageReceipt: View {
    let page: WebPageContent
    let canOpen: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            Divider().darvisPadding(.vertical, .tight)
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                Text(verbatim: page.product?.title ?? page.title).font(.title3.weight(.medium)).textSelection(.enabled)
                Text(verbatim: [page.sourceURL.host, page.fetchedAt.formatted(.dateTime.month().day().hour().minute())]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.darvisSecondary)
                    .accessibilityLabel("\(page.sourceURL.host ?? "") · 읽은 시각 \(page.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
            }
            if let product = page.product {
                ProductReceipt(product: product)
            }
            if !expanded && page.product == nil {
                Text(verbatim: String(page.text.prefix(420)) + (page.text.count > 420 ? "…" : ""))
                    .font(.body).lineSpacing(DarvisLeading.prose.value).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if page.text.count > 420 || page.product != nil {
                DisclosureGroup(isExpanded: $expanded) {
                    Text(verbatim: page.text).font(.body).lineSpacing(DarvisLeading.prose.value).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text(expanded ? "본문 접기" : "가져온 본문 전체").font(.callout).frame(minHeight: 44)
                }
                .tint(.secondary)
            }
            if page.isTruncated {
                Text("처음 12,000자만 읽음")
                    .font(.caption).foregroundStyle(.darvisSecondary)
            }
            Link(destination: page.sourceURL) {
                Label("원문 열기", systemImage: "arrow.up.right").font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .darvisPadding(.horizontal, .roomy)
                    .frame(minHeight: 44)
                    .darvisGlass(in: Capsule())
            }
            .buttonStyle(.darvisPress).disabled(!canOpen)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(page.sourceURL.absoluteString)
            .accessibilityHint("기본 브라우저에서 원문 열기")
        }
        .contextMenu { CopyAddressButton(url: page.sourceURL) }
    }
}

struct ProductReceipt: View {
    let product: ProductSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            if product.displayedPrice == nil && product.availabilityText == nil && product.options.isEmpty {
                Text("가격·판매 표시·옵션 확인 실패").font(.body).foregroundStyle(.darvisSecondary)
            } else {
                details
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var details: some View {
            if let price = product.displayedPrice {
                Text(verbatim: price)
                    .font(.title3.weight(.medium)).monospacedDigit()
                    .accessibilityLabel("페이지 표시 가격 \(price)")
            } else {
                field("가격", value: nil)
            }
            field("판매 표시", value: product.availabilityText)
            Divider()
            if product.options.isEmpty {
                field("선택된 옵션", value: nil)
            } else {
                ForEach(Array(product.options.enumerated()), id: \.offset) { _, option in
                    field(option.name, value: option.value)
                }
            }
    }

    private func field(_ name: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(verbatim: name).font(.caption).foregroundStyle(.darvisSecondary)
            Text(verbatim: value ?? "확인 실패").font(.body)
        }
        .accessibilityElement(children: .combine)
    }
}
