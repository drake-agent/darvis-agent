import Foundation
import SwiftUI
import WebKit
import DarvisCore

public struct DarvisBrowserHandoffDirective: Equatable, Sendable, Hashable {
    public let sessionID: String?
    public let profile: String
    public let reason: String
    public let url: String?

    public init(sessionID: String? = nil, profile: String = "darvis", reason: String = "직접 브라우저 조작 필요", url: String? = nil) {
        self.sessionID = sessionID
        self.profile = profile
        self.reason = reason
        self.url = url
    }

    public var displayProfile: String {
        switch profile {
        case "naver": "네이버"
        case "catchtable": "캐치테이블"
        case "research": "리서치"
        case "dev-preview": "코딩 미리보기"
        default: "Darvis"
        }
    }

    private static let allowedProfiles: Set<String> = ["naver", "catchtable", "research", "darvis", "dev-preview"]

    private static func isValidSessionID(_ value: String) -> Bool {
        guard value.count >= 4, value.count <= 64 else { return false }
        return value.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57) ||
            (s.value >= 65 && s.value <= 90) ||
            (s.value >= 97 && s.value <= 122) ||
            s == "_" || s == "-"
        }
    }

    private static func isValidHttpURL(_ value: String) -> Bool {
        guard let parsed = URL(string: value),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = parsed.host, !host.isEmpty else {
            return false
        }
        return true
    }

    public static func extract(from text: String) -> (cleanedText: String, directive: DarvisBrowserHandoffDirective?) {
        let pattern = #"\[\[browser-handoff:([^\]]*)\]\]"#
        let unclosedPattern = #"\[\[browser-handoff:[^\]]*\]?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (text, nil)
        }
        let fullNSRange = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: fullNSRange)
        if matches.isEmpty {
            if let unclosed = try? NSRegularExpression(pattern: unclosedPattern) {
                let cleaned = unclosed.stringByReplacingMatches(in: text, range: fullNSRange, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (cleaned, nil)
            }
            return (text, nil)
        }

        var firstValid: DarvisBrowserHandoffDirective?
        for match in matches {
            guard firstValid == nil,
                  let payloadRange = Range(match.range(at: 1), in: text) else { continue }
            let payload = String(text[payloadRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !payload.isEmpty else { continue }

            var seenKeys = Set<String>()
            var sessionID: String?
            var profile: String?
            var reason: String?
            var url: String?
            var valid = true

            for rawPart in payload.split(separator: ";", omittingEmptySubsequences: false) {
                let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
                if part.isEmpty { valid = false; break }
                let kv = part.split(separator: "=", maxSplits: 1)
                guard kv.count == 2 else { valid = false; break }
                let rawKey = kv[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let canonicalKey = (rawKey == "session_id") ? "session" : rawKey
                let v = kv[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !v.isEmpty, !seenKeys.contains(canonicalKey) else { valid = false; break }
                seenKeys.insert(canonicalKey)
                switch canonicalKey {
                case "session":
                    guard isValidSessionID(v) else { valid = false; break }
                    sessionID = v
                case "profile":
                    let p = v.lowercased()
                    guard allowedProfiles.contains(p) else { valid = false; break }
                    profile = p
                case "reason":
                    guard v.count <= 140 else { valid = false; break }
                    reason = v
                case "url":
                    guard isValidHttpURL(v) else { valid = false; break }
                    url = v
                default:
                    valid = false
                }
                if !valid { break }
            }

            if valid, let validProfile = profile, (sessionID != nil || reason != nil) {
                firstValid = DarvisBrowserHandoffDirective(
                    sessionID: sessionID,
                    profile: validProfile,
                    reason: reason ?? "직접 브라우저 조작 필요",
                    url: url
                )
            }
        }

        var stripped = regex.stringByReplacingMatches(in: text, range: fullNSRange, withTemplate: "")
        if let unclosed = try? NSRegularExpression(pattern: unclosedPattern) {
            stripped = unclosed.stringByReplacingMatches(in: stripped, range: NSRange(stripped.startIndex..., in: stripped), withTemplate: "")
        }
        return (stripped.trimmingCharacters(in: .whitespacesAndNewlines), firstValid)
    }
}

struct InlineDarvisBrowserHandoffCard: View {
    let directive: DarvisBrowserHandoffDirective
    var onResumePrompt: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var browser = PhoneLiveBrowserModel()
    @State private var completed = false
    @State private var activeSessionID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: completed ? "checkmark.circle.fill" : "hand.tap.fill")
                    .foregroundStyle(completed ? DarvisTheme.success(for: scheme) : DarvisTheme.accent(for: scheme))
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Text(directive.reason)
                        .font(.callout.weight(.semibold))
                    Text("\(directive.displayProfile) · 실시간 브라우저")
                        .font(.caption)
                        .foregroundStyle(.darvisSecondary)
                }
                Spacer(minLength: 0)
            }

            if let notice = browser.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(DarvisTheme.attention(for: scheme))
            }

            HStack(spacing: DarvisSpace.compact.value) {
                Button {
                    Task { await openNow() }
                } label: {
                    HStack(spacing: DarvisSpace.tight.value) {
                        if browser.isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "safari")
                        }
                        Text(completed ? "다시 열기" : "지금 브라우저 열기")
                    }
                    .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(browser.isLoading)

                if completed, let onResumePrompt {
                    Button("이어서 진행하기") {
                        onResumePrompt("직접 브라우저 조작을 마쳤어. 이어서 진행해줘.")
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                .fill(DarvisTheme.cardFill(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                .strokeBorder(DarvisTheme.fieldEdge)
        )
        #if os(iOS)
        .fullScreenCover(item: $browser.activeViewer, onDismiss: {
            if let sid = activeSessionID {
                Task {
                    let ok = await browser.handback(sid)
                    if ok { completed = true }
                }
            }
        }) { viewer in
            viewerSheet(viewer)
        }
        #else
        .sheet(item: $browser.activeViewer, onDismiss: {
            if let sid = activeSessionID {
                Task {
                    let ok = await browser.handback(sid)
                    if ok { completed = true }
                }
            }
        }) { viewer in
            viewerSheet(viewer)
                .frame(minWidth: 900, minHeight: 680) // design-ok:
        }
        #endif
    }

    private func openNow() async {
        guard browser.hasToken else {
            browser.notice = "설정 → 도구 → 실시간 브라우저에서 접속 키 저장 필요"
            return
        }
        if let sid = directive.sessionID {
            let item = RemoteBrowserSessionItem(id: sid, profile: directive.profile, tier: "exploratory", url: directive.url ?? "", holder: "human", generation: 1)
            await browser.openExisting(item)
        } else {
            await browser.launchProfile(directive.profile, initialURL: directive.url)
        }
        activeSessionID = browser.activeViewer?.id
    }

    private func viewerSheet(_ viewer: PhoneLiveBrowserModel.ActiveViewer) -> some View {
        NavigationStack {
            DarvisCrossPlatformLiveWebView(url: viewer.url)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(viewer.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("완료 · 반납") {
                            activeSessionID = viewer.id
                            browser.activeViewer = nil
                        }
                    }
                }
        }
    }
}

struct LiveDarvisBrowserWaitingBanner: View {
    var onResumePrompt: ((String) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @State private var browser = PhoneLiveBrowserModel()
    @State private var openedSessionID: String?

    private var waitingSession: RemoteBrowserSessionItem? {
        browser.sessions.first(where: { $0.isHumanControlled })
    }

    var body: some View {
        Group {
            if let session = waitingSession {
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(DarvisTheme.attention(for: scheme))
                    VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                        Text("\(session.displayProfile) 브라우저 조작 대기 중")
                            .font(.caption.weight(.semibold))
                        Text("탭해 바로 조작")
                            .font(.caption2)
                            .foregroundStyle(.darvisSecondary)
                    }
                    Spacer(minLength: 0)
                    Button("열기") {
                        openedSessionID = session.id
                        Task { await browser.openExisting(session) }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .darvisPadding(.regular)
                .background(
                    RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                        .fill(DarvisTheme.cardFill(for: scheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                        .strokeBorder(DarvisTheme.attention(for: scheme).opacity(DarvisOpacity.line.value))
                )
            }
        }
        .task {
            guard browser.hasToken else { return }
            while !Task.isCancelled {
                await browser.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        #if os(iOS)
        .fullScreenCover(item: $browser.activeViewer, onDismiss: {
            guard let sid = openedSessionID else { return }
            openedSessionID = nil
            Task {
                if await browser.handback(sid) {
                    onResumePrompt?("직접 브라우저 조작을 마쳤어. 이어서 진행해줘.")
                }
            }
        }) { viewer in
            NavigationStack {
                DarvisCrossPlatformLiveWebView(url: viewer.url)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(viewer.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("완료 · 반납") { browser.activeViewer = nil }
                        }
                    }
            }
        }
        #else
        .sheet(item: $browser.activeViewer, onDismiss: {
            guard let sid = openedSessionID else { return }
            openedSessionID = nil
            Task {
                if await browser.handback(sid) {
                    onResumePrompt?("직접 브라우저 조작을 마쳤어. 이어서 진행해줘.")
                }
            }
        }) { viewer in
            NavigationStack {
                DarvisCrossPlatformLiveWebView(url: viewer.url)
                    .frame(minWidth: 900, minHeight: 680) // design-ok:
                    .navigationTitle(viewer.title)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("완료 · 반납") { browser.activeViewer = nil }
                        }
                    }
            }
        }
        #endif
    }
}

#if os(iOS)
private struct DarvisCrossPlatformLiveWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.scrollView.isScrollEnabled = false
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url != url { uiView.load(URLRequest(url: url)) }
    }
}
#else
private struct DarvisCrossPlatformLiveWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.load(URLRequest(url: url))
        return web
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {
        if nsView.url != url { nsView.load(URLRequest(url: url)) }
    }
}
#endif
