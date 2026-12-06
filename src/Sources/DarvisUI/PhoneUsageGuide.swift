#if os(iOS)
import SwiftUI
import UIKit
import ImageIO

public enum PhoneUsageGuide {
    public static let seenKey = "darvis.phone.guideSeen"

    struct Page: Identifiable {
        let id: Int
        let title: String
        let body: String
        let symbol: String
    }

    static let pages: [Page] = [
        .init(id: 1, title: "맥과 연결",
              body: "Darvis의 머리는 맥에\n맥 설정 → 연결 → 휴대폰 연결 → QR 찍기", symbol: "qrcode.viewfinder"),
        .init(id: 2, title: "말로 맡기기",
              body: "아래 마이크 누른 채 말하기 · 떼면 보내기\n일은 맥에서, 답은 여기로", symbol: "mic"),
        .init(id: 3, title: "통화하기",
              body: "위 전화 버튼 → 통화 시작\n화면을 잠가도 통화 계속", symbol: "phone"),
        .init(id: 4, title: "에이전트에 답하기",
              body: "Claude Code·Codex 질문 → 알림\n눌러서 숫자 하나로 답하기", symbol: "terminal"),
        .init(id: 5, title: "책상 위에 세워 두기",
              body: "폰을 가로로 눕히면 Darvis 얼굴\n화면 아무 데나 누른 채 말하기 · 떼면 보내기", symbol: "iphone.landscape"),
    ]

    private static let guideBundle: Bundle? = {
        for bundle in [Bundle.main] + Bundle.allBundles + Bundle.allFrameworks {
            if bundle.url(forResource: "phone-guide-1", withExtension: "jpg") != nil { return bundle }
            for inner in (bundle.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? []) where inner.lastPathComponent.contains("DarvisUI") {
                if let resolved = Bundle(url: inner) { return resolved }
            }
        }
        return nil
    }()

    nonisolated(unsafe) private static let imageCache: NSCache<NSNumber, UIImage> = {
        let cache = NSCache<NSNumber, UIImage>()
        cache.countLimit = 8
        return cache
    }()

    static func image(_ id: Int) -> UIImage? {
        let key = NSNumber(value: id)
        if let cached = imageCache.object(forKey: key) { return cached }
        let name = "phone-guide-\(id)"
        guard let url = guideBundle?.url(forResource: name, withExtension: "jpg") else { return nil }
        let loaded: UIImage?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                loaded = UIImage(cgImage: cg)
            } else {
                loaded = UIImage(contentsOfFile: url.path)
            }
        } else {
            loaded = UIImage(contentsOfFile: url.path)
        }
        if let loaded { imageCache.setObject(loaded, forKey: key) }
        return loaded
    }

    static func prewarm() {
        Task.detached(priority: .utility) {
            for page in pages { _ = image(page.id) }
        }
    }
}

public struct PhoneUsageGuideView: View {
    var onClose: () -> Void
    var pairAction: (() -> Void)?
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(onClose: @escaping () -> Void, pairAction: (() -> Void)? = nil) {
        self.onClose = onClose
        self.pairAction = pairAction
    }

    private var pages: [PhoneUsageGuide.Page] { PhoneUsageGuide.pages }
    private var isLast: Bool { index == pages.count - 1 }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("닫기", systemImage: "xmark") { onClose() }
                    .labelStyle(.iconOnly).font(.body)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(DarvisTheme.phoneSurface(for: .dark)))
                    .foregroundStyle(.primary)
                    .accessibilityLabel("사용 가이드 닫기")
            }
            .darvisPadding(.horizontal, .loose).darvisPadding(.top, .compact)
            TabView(selection: $index) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { offset, page in
                    pageView(page).tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            VStack(spacing: DarvisSpace.loose.value) {
                HStack(spacing: DarvisSpace.compact.value) {
                    ForEach(pages.indices, id: \.self) { i in
                        Capsule().fill(i == index ? AnyShapeStyle(DarvisTheme.accent(for: .dark)) : AnyShapeStyle(.quaternary))
                            .frame(width: i == index ? 22 : 7, height: 7)
                    }
                }
                .accessibilityElement().accessibilityLabel("\(pages.count)장 중 \(index + 1)장")
                Button {
                    if isLast { onClose() } else { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { index += 1 } }
                } label: {
                    Text(isLast ? "시작하기" : "다음").font(.body.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Capsule().fill(DarvisTheme.accent(for: .dark)))
                        .foregroundStyle(DarvisTheme.onAccent(for: .dark))
                }
                .buttonStyle(.plain)
                if index == 0, let pairAction {
                    Button("맥과 연결") { pairAction() }
                        .font(.callout).foregroundStyle(.darvisSecondary).frame(minHeight: 44)
                }
            }
            .darvisPadding(.horizontal, .section).darvisPadding(.bottom, .loose)
        }
        .background(DarvisTheme.screen(for: .dark).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onAppear { PhoneUsageGuide.prewarm() }
    }

    private func pageView(_ page: PhoneUsageGuide.Page) -> some View {
        VStack(spacing: 0) {
            ZStack {
                DarvisTheme.phoneSurface(for: .dark)
                if let image = PhoneUsageGuide.image(page.id) {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: page.symbol).font(.largeTitle.weight(.light)).imageScale(.large).foregroundStyle(.white.opacity(0.35))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).strokeBorder(.white.opacity(0.06)))
            .darvisPadding(.horizontal, .section).darvisPadding(.top, .compact)
            .accessibilityHidden(true)
            Text(page.title).font(.title2.weight(.medium)).darvisPadding(.top, .section)
                .accessibilityAddTraits(.isHeader)
            Text(page.body).font(.callout).foregroundStyle(.darvisSecondary)
                .multilineTextAlignment(.center).lineSpacing(DarvisLeading.prose.value)
                .fixedSize(horizontal: false, vertical: true)
                .darvisPadding(.top, .regular).darvisPadding(.horizontal, .section)
            Spacer(minLength: 0)
        }
    }
}
#endif
