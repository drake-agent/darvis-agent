import Foundation
import Observation
import Security
import SwiftUI
import WebKit
import DarvisCore

public struct RemoteBrowserSessionItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let profile: String
    public let tier: String
    public let url: String
    public let holder: String
    public let generation: Int

    public init(id: String, profile: String, tier: String, url: String, holder: String, generation: Int) {
        self.id = id
        self.profile = profile
        self.tier = tier
        self.url = url
        self.holder = holder
        self.generation = generation
    }

    public var isHumanControlled: Bool { holder == "human" }

    public var displayProfile: String {
        switch profile {
        case "darvis": "Darvis"
        case "naver": "네이버"
        case "catchtable": "캐치테이블"
        case "research": "리서치"
        case "dev-preview": "코딩 미리보기"
        default: profile
        }
    }
}

public enum PhoneLiveBrowserStore {
    public static let urlKey = "darvis.phone.liveBrowser.url"
    public static let defaultURLString = "https://alex-macmini-new-24gbram.taild72110.ts.net:8795"
    private static let service = "app.darvis.estate-browser"
    private static let account = "agent-token"

    public static func loadURLString() -> String {
        let saved = UserDefaults.standard.string(forKey: urlKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultURLString : saved
    }

    public static func saveURLString(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed.isEmpty ? defaultURLString : trimmed, forKey: urlKey)
    }

    public static func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            #if os(macOS)
            if let envToken = ProcessInfo.processInfo.environment["ESTATE_BROWSER_HUMAN_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               envToken.count >= 16 {
                return envToken
            }
            let envPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".estate-browser/daemon.env")
            if let text = try? String(contentsOf: envPath, encoding: .utf8) {
                let key = "ESTATE_BROWSER_HUMAN_TOKEN="
                for line in text.split(separator: "\n") where line.hasPrefix(key) {
                    let val = line.dropFirst(key.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    if val.count >= 16 { return val }
                }
            }
            #endif
            return nil
        }
        return value
    }

    public static func saveToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

@MainActor
@Observable
public final class PhoneLiveBrowserModel {
    public var baseURLString: String = PhoneLiveBrowserStore.loadURLString()
    public var hasToken: Bool = (PhoneLiveBrowserStore.loadToken() != nil)
    public private(set) var sessions: [RemoteBrowserSessionItem] = []
    public private(set) var isLoading = false
    public var notice: String?
    public var activeViewer: ActiveViewer?

    public struct ActiveViewer: Identifiable, Equatable {
        public let id: String
        public let title: String
        public let url: URL
    }

    public init() {}

    public func saveCredentials(url: String, token: String) {
        PhoneLiveBrowserStore.saveURLString(url)
        if !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            PhoneLiveBrowserStore.saveToken(token)
        }
        baseURLString = PhoneLiveBrowserStore.loadURLString()
        hasToken = (PhoneLiveBrowserStore.loadToken() != nil)
        notice = nil
    }

    public func refresh() async {
        guard let baseURL = URL(string: baseURLString), let token = PhoneLiveBrowserStore.loadToken() else {
            hasToken = false
            sessions = []
            return
        }
        hasToken = true
        isLoading = true
        defer { isLoading = false }
        do {
            let json = try await requestJSON("GET", path: "/v1/sessions", baseURL: baseURL, token: token, body: nil)
            let rawList = (json["sessions"] as? [[String: Any]]) ?? []
            sessions = rawList.compactMap { item in
                guard let id = item["id"] as? String,
                      let profile = item["profile"] as? String else { return nil }
                let lease = item["lease"] as? [String: Any]
                return RemoteBrowserSessionItem(
                    id: id,
                    profile: profile,
                    tier: (item["tier"] as? String) ?? "exploratory",
                    url: (item["url"] as? String) ?? "",
                    holder: (lease?["holder"] as? String) ?? "agent",
                    generation: (lease?["generation"] as? Int) ?? 1
                )
            }
            notice = nil
        } catch {
            notice = "브라우저에 닿지 않음 · 테일스케일과 접속 키 확인"
        }
    }

    private func normalizedViewerURL(_ raw: String, against baseURL: URL) -> URL? {
        guard var comps = URLComponents(string: raw),
              let baseComps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let rawScheme = comps.scheme?.lowercased()
        let baseScheme = baseComps.scheme?.lowercased()
        let rawHost = comps.host?.lowercased() ?? ""
        let isLoopback = rawHost == "127.0.0.1" || rawHost == "localhost"
        if rawScheme == "https" && baseScheme != "https" {
            return comps.url
        }
        if isLoopback || rawScheme != "https" || baseScheme == "https" {
            comps.scheme = baseComps.scheme
            comps.host = baseComps.host
            comps.port = baseComps.port
        }
        return comps.url
    }

    public func mintControlViewerURL(sessionID: String, deviceID: String = "darvis-mac") async -> URL? {
        guard let baseURL = URL(string: baseURLString), let token = PhoneLiveBrowserStore.loadToken() else {
            notice = "연결 설정에서 사람용 접속 키 입력 필요"
            return nil
        }
        do {
            _ = try? await requestJSON("POST", path: "/v1/sessions/\(sessionID)/handoff/take-control", baseURL: baseURL, token: token, body: [
                "by": deviceID,
                "reason": "canvas_handoff"
            ])
            let tok = try await requestJSON("POST", path: "/v1/sessions/\(sessionID)/viewer-tokens", baseURL: baseURL, token: token, body: [
                "scope": "control",
                "ttlSeconds": 900,
                "deviceId": deviceID
            ])
            guard let rawViewer = tok["viewerUrl"] as? String else { return nil }
            return normalizedViewerURL(rawViewer, against: baseURL)
        } catch {
            notice = "원격 브라우저 제어 연결 실패"
            return nil
        }
    }

    public func openExisting(_ item: RemoteBrowserSessionItem) async {
        guard let baseURL = URL(string: baseURLString), let token = PhoneLiveBrowserStore.loadToken() else {
            notice = "연결 설정에서 사람용 접속 키 입력 필요"
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let tok = try await requestJSON("POST", path: "/v1/sessions/\(item.id)/viewer-tokens", baseURL: baseURL, token: token, body: [
                "scope": "control",
                "ttlSeconds": 900,
                "deviceId": "darvis-iphone"
            ])
            guard let rawViewer = tok["viewerUrl"] as? String,
                  let viewerURL = normalizedViewerURL(rawViewer, against: baseURL) else {
                notice = "뷰어 링크 생성 실패"
                return
            }
            activeViewer = ActiveViewer(id: item.id, title: item.displayProfile, url: viewerURL)
            notice = nil
        } catch {
            notice = "세션 연결 실패 · 사람용 접속 키와 테일스케일 확인"
        }
    }

    public func launchProfile(_ profile: String, initialURL: String? = nil) async {
        guard let baseURL = URL(string: baseURLString), let token = PhoneLiveBrowserStore.loadToken() else {
            notice = "연결 설정에서 사람용 접속 키 입력 필요"
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let created = try await requestJSON("POST", path: "/v1/sessions", baseURL: baseURL, token: token, body: [
                "profile": profile
            ])
            guard let sessionID = created["sessionId"] as? String else {
                notice = "세션 열기 실패"
                return
            }
            if let initialURL, !initialURL.isEmpty {
                _ = try? await requestJSON("POST", path: "/v1/sessions/\(sessionID)/goto", baseURL: baseURL, token: token, body: [
                    "url": initialURL
                ])
            }
            let handoff = try await requestJSON("POST", path: "/v1/sessions/\(sessionID)/handoff/request", baseURL: baseURL, token: token, body: [
                "reason": "darvis_iphone_open",
                "budgetMs": 900_000
            ])
            guard let rawViewer = handoff["viewerUrl"] as? String,
                  let viewerURL = normalizedViewerURL(rawViewer, against: baseURL) else {
                notice = "뷰어 링크 생성 실패 · 사람용 접속 키 확인"
                return
            }
            let title = RemoteBrowserSessionItem(id: sessionID, profile: profile, tier: "", url: "", holder: "human", generation: 2).displayProfile
            activeViewer = ActiveViewer(id: sessionID, title: title, url: viewerURL)
            notice = nil
            await refresh()
        } catch {
            notice = "이미 사용 중인 프로필이거나 연결되지 않음"
        }
    }

    @discardableResult
    public func handback(_ sessionID: String) async -> Bool {
        guard let baseURL = URL(string: baseURLString), let token = PhoneLiveBrowserStore.loadToken() else {
            notice = "제어권 반납 실패 · 접속 키 확인"
            return false
        }
        do {
            _ = try await requestJSON("POST", path: "/v1/sessions/\(sessionID)/handoff/give-back", baseURL: baseURL, token: token, body: [
                "by": "darvis_user"
            ])
            notice = nil
            await refresh()
            return true
        } catch {
            notice = "제어권 반납 확인 실패 · 다시 시도"
            return false
        }
    }

    public func closeSession(_ sessionID: String) async {
        guard let baseURL = URL(string: baseURLString), let token = PhoneLiveBrowserStore.loadToken() else { return }
        _ = try? await requestJSON("DELETE", path: "/v1/sessions/\(sessionID)", baseURL: baseURL, token: token, body: nil)
        if activeViewer?.id == sessionID {
            activeViewer = nil
        }
        await refresh()
    }

    private func requestJSON(_ method: String, path: String, baseURL: URL, token: String, body: [String: Any]?) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw URLError(.badServerResponse) }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

#if os(iOS)
public struct PhoneLiveBrowserView: View {
    @Bindable var browser: PhoneLiveBrowserModel
    var onClose: () -> Void
    @State private var showSetup = false
    @State private var draftURL = ""
    @State private var draftToken = ""
    @Environment(\.colorScheme) private var scheme

    public init(browser: PhoneLiveBrowserModel, onClose: @escaping () -> Void) {
        self.browser = browser
        self.onClose = onClose
    }

    public var body: some View {
        NavigationStack {
            List {
                if let notice = browser.notice {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.darvisSecondary)
                }

                if !browser.hasToken {
                    Section("연결 필요") {
                        Text("eve 주소와 접속 키를 저장하면 바로 조작함")
                            .font(.callout)
                            .foregroundStyle(.darvisSecondary)
                        Button("연결 설정") {
                            draftURL = browser.baseURLString
                            draftToken = ""
                            showSetup = true
                        }
                    }
                }

                Section("바로 열기") {
                    quickLaunchButton("Darvis 자율 브라우저", profile: "darvis", icon: "sparkles")
                    quickLaunchButton("네이버 예약 · 로그인", profile: "naver", initialURL: "https://nid.naver.com/nidlogin.login", icon: "calendar")
                    quickLaunchButton("캐치테이블", profile: "catchtable", initialURL: "https://app.catchtable.co.kr", icon: "fork.knife")
                    quickLaunchButton("코딩 미리보기", profile: "dev-preview", icon: "hammer")
                }

                Section("실행 중인 세션") {
                    if browser.sessions.isEmpty {
                        Text(browser.isLoading ? "불러오는 중..." : "현재 열린 원격 브라우저가 없습니다")
                            .font(.callout)
                            .foregroundStyle(.darvisSecondary)
                    } else {
                        ForEach(browser.sessions) { item in
                            Button {
                                PhoneHaptics.play(.tap)
                                Task { await browser.openExisting(item) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                                        Text(item.displayProfile).font(.body.weight(.semibold))
                                        Text(item.url.isEmpty ? item.id : item.url)
                                            .font(.caption)
                                            .foregroundStyle(.darvisSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(item.isHumanControlled ? "직접 조작 중" : "실행 중")
                                        .font(.caption2.weight(.semibold))
                                        .darvisPadding(.horizontal, .compact)
                                        .darvisPadding(.vertical, .tight)
                                        .background((item.isHumanControlled ? Color.green : Color.blue).opacity(DarvisOpacity.edge.value), in: Capsule())
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button("종료", role: .destructive) {
                                    Task { await browser.closeSession(item.id) }
                                }
                            }
                        }
                    }
                }
            }
            .refreshable { await browser.refresh() }
            .task { await browser.refresh() }
            .navigationTitle("실시간 브라우저")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("설정", systemImage: "slider.horizontal.3") {
                        draftURL = browser.baseURLString
                        draftToken = ""
                        showSetup = true
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { onClose() }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("실시간 브라우저 닫기")
                }
            }
            .fullScreenCover(item: $browser.activeViewer) { viewer in
                NavigationStack {
                    PhoneLiveBrowserWebView(url: viewer.url)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle(viewer.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("세션 종료", role: .destructive) {
                                    Task { await browser.closeSession(viewer.id) }
                                }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("닫기") { browser.activeViewer = nil }
                            }
                        }
                }
            }
            .sheet(isPresented: $showSetup) {
                NavigationStack {
                    Form {
                        Section("eve 브라우저") {
                            TextField("https://alex-macmini-new-24gbram.taild72110.ts.net:8795", text: $draftURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("사람용 접속 키 (Keychain 저장)", text: $draftToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                    .navigationTitle("브라우저 연결")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("취소") { showSetup = false }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("저장") {
                                browser.saveCredentials(url: draftURL, token: draftToken)
                                showSetup = false
                                Task { await browser.refresh() }
                            }
                        }
                    }
                }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
    }

    private func quickLaunchButton(_ title: String, profile: String, initialURL: String? = nil, icon: String) -> some View {
        Button {
            PhoneHaptics.play(.tap)
            Task { await browser.launchProfile(profile, initialURL: initialURL) }
        } label: {
            Label(title, systemImage: icon)
        }
        .disabled(!browser.hasToken || browser.isLoading)
    }
}

private struct PhoneLiveBrowserWebView: UIViewRepresentable {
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
        if uiView.url != url {
            uiView.load(URLRequest(url: url))
        }
    }
}
#endif
