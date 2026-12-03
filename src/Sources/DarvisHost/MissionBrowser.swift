import Foundation
import CoreFoundation
import DarvisCore

public struct MissionLink: Codable, Sendable, Equatable {
    public var text: String
    public var href: String
    public init(text: String, href: String) { self.text = text; self.href = href }
}

public struct MissionPage: Sendable, Equatable {
    public var url: String
    public var title: String
    public var text: String
    public var links: [MissionLink]
    public var truncated: Bool
    public var atEnd: Bool
    public var stopped: Bool
    public init(url: String, title: String, text: String, links: [MissionLink] = [], truncated: Bool = false,
                atEnd: Bool = false, stopped: Bool = false) {
        self.url = url; self.title = title; self.text = text; self.links = links
        self.truncated = truncated; self.atEnd = atEnd; self.stopped = stopped
    }
}

public enum MissionBrowserError: Error, Sendable {
    case closed
    case sensitive
}

public struct MissionWindowInfo: Sendable, Equatable {
    public var url: String
    public var state: String
    public var tabActive: Bool
    public var split: Bool
    public var sensitive: Bool
    public init(url: String, state: String, tabActive: Bool, split: Bool, sensitive: Bool) {
        self.url = url; self.state = state; self.tabActive = tabActive; self.split = split; self.sensitive = sensitive
    }
}

public struct MissionTabShot: Sendable, Equatable {
    public var jpeg: Data
    public var url: String
    public init(jpeg: Data, url: String) { self.jpeg = jpeg; self.url = url }
}

public protocol MissionBrowser: Sendable {
    func open(_ url: URL, note: String) async throws -> MissionPage
    func scroll() async throws -> MissionPage
    func mark(quote: String, label: String) async throws -> Bool
    func note(_ text: String, count: Int?, countLabel: String?) async throws -> Bool
    func release(_ note: String) async
    func checkNetwork(host: String) async throws
    func readCurrent() async throws -> MissionPage
    func window() async throws -> MissionWindowInfo
    func shot() async throws -> MissionTabShot
    func front() async throws
}

extension MissionBrowser {
    public func checkNetwork(host: String) async throws { try await MissionURLPolicy.checkNetwork(host: host) }
    public func readCurrent() async throws -> MissionPage { throw DarvisError.unsupported(MissionWindowShot.noWindow) }
    public func window() async throws -> MissionWindowInfo { throw DarvisError.unsupported(MissionWindowShot.noWindow) }
    public func shot() async throws -> MissionTabShot { throw DarvisError.unsupported(MissionWindowShot.noWindow) }
    public func front() async throws { throw DarvisError.unsupported(MissionWindowShot.noWindow) }
}

public struct MissionBrowserChoice: Sendable {
    public let browser: any MissionBrowser
    public let mode: String
    public init(browser: any MissionBrowser, mode: String) { self.browser = browser; self.mode = mode }

    public static let publicFallbackStep = "Chrome 임무 허용이 꺼져 있어 로그인 없이 공개 웹만 읽어요"

    public static func choose(portName: String = ChromeTabReader.portName) async -> MissionBrowserChoice {
        let chrome = ChromeMissionBrowser(portName: portName)
        if await chrome.isReady() { return .init(browser: chrome, mode: "chrome") }
        return .init(browser: PublicMissionBrowser(), mode: "public")
    }
}

public struct ChromeMissionBrowser: MissionBrowser {
    public let portName: String
    public init(portName: String = ChromeTabReader.portName) { self.portName = portName }

    public func isReady() async -> Bool {
        guard let reply = try? await call(.init(id: UUID(), operation: "agentStatus")) else { return false }
        return reply.ready == true
    }

    public func open(_ url: URL, note: String) async throws -> MissionPage {
        let opened = try await call(.init(id: UUID(), operation: "agentOpen", url: url.absoluteString, note: String(note.prefix(120))))
        if opened.stopped == true { return MissionPage(url: url.absoluteString, title: "", text: "", stopped: true) }
        return try await read()
    }

    public func scroll() async throws -> MissionPage {
        try page(from: try await call(.init(id: UUID(), operation: "agentScroll", direction: "down")))
    }

    public func mark(quote: String, label: String) async throws -> Bool {
        try await call(.init(id: UUID(), operation: "agentMark", quote: String(quote.prefix(80)), label: String(label.prefix(60)))).stopped == true
    }

    public func note(_ text: String, count: Int?, countLabel: String?) async throws -> Bool {
        try await call(.init(id: UUID(), operation: "agentNote", note: String(text.prefix(120)), count: count,
                             countLabel: countLabel.map { String($0.prefix(12)) })).stopped == true
    }

    public func release(_ note: String) async {
        _ = try? await call(.init(id: UUID(), operation: "agentRelease", note: String(note.prefix(120))))
    }

    public func readCurrent() async throws -> MissionPage { try await read() }

    public func window() async throws -> MissionWindowInfo {
        let reply = try await call(.init(id: UUID(), operation: "agentWindow"))
        guard let url = reply.url, let state = reply.windowState, let active = reply.active else {
            throw DarvisError.unsupported(MissionWindowShot.unmatched)
        }
        return MissionWindowInfo(url: url, state: state, tabActive: active, split: reply.split != false, sensitive: reply.sensitive != false)
    }

    public func shot() async throws -> MissionTabShot {
        let reply = try await call(.init(id: UUID(), operation: "agentShot"))
        guard let url = reply.url, let text = reply.jpeg, let jpeg = Data(base64Encoded: text) else {
            throw DarvisError.unsupported(MissionWindowShot.failed)
        }
        return MissionTabShot(jpeg: jpeg, url: url)
    }

    public func front() async throws {
        let reply = try await call(.init(id: UUID(), operation: "agentFront"))
        guard reply.fronted == true else { throw DarvisError.unsupported(MissionWindowShot.unmatched) }
    }

    private func read() async throws -> MissionPage {
        var attempt = 0
        while true {
            do { return try page(from: try await call(.init(id: UUID(), operation: "agentRead"))) }
            catch ChromeMissionFailure.loading where attempt < 3 {
                attempt += 1
                try await Task.sleep(for: .milliseconds(1_500))
            } catch ChromeMissionFailure.loading {
                throw DarvisError.unsupported(Self.message(for: "loading"))
            }
        }
    }

    private func page(from reply: AgentReply) throws -> MissionPage {
        if reply.stopped == true, reply.url == nil || reply.text == nil { return MissionPage(url: "", title: "", text: "", stopped: true) }
        guard let url = reply.url, url.utf8.count <= 8192, let source = URL(string: url), source.scheme == "https",
              source.host != nil, source.user == nil, source.password == nil,
              let text = reply.text, text.utf8.count <= 64_000 else { throw DarvisError.invalidRequest }
        let links = (reply.links ?? []).prefix(60).filter { link in
            guard let target = URL(string: link.href), target.scheme == "https", target.host != nil,
                  target.user == nil, target.password == nil else { return false }
            return !link.text.isEmpty && link.text.count <= 80 && link.href.utf8.count <= 2048
        }
        return MissionPage(url: url, title: String((reply.title ?? "").prefix(200)), text: String(text.prefix(8_000)),
                           links: Array(links), truncated: reply.truncated == true || text.count > 8_000,
                           atEnd: reply.atEnd == true, stopped: reply.stopped == true)
    }

    private enum ChromeMissionFailure: Error { case loading }

    private struct AgentReply: Decodable, Sendable {
        let id: UUID
        let error: String?
        let stopped: Bool?
        let ready: Bool?
        let url: String?
        let title: String?
        let text: String?
        let truncated: Bool?
        let links: [MissionLink]?
        let atEnd: Bool?
        let windowState: String?
        let active: Bool?
        let split: Bool?
        let sensitive: Bool?
        let jpeg: String?
        let fronted: Bool?
    }

    static func message(for error: String) -> String {
        switch error {
        case "mission_off": return "Chrome의 Darvis 확장에서 ‘임무 허용’이 꺼져 있어요. 켜면 로그인한 화면도 읽을 수 있어요."
        case "loading": return "페이지가 아직 열리는 중이에요. 다른 페이지를 먼저 읽거나 잠시 뒤 다시 열어 보세요."
        case "restricted": return "일반 HTTPS 웹페이지만 열 수 있어요. 이 주소는 Chrome이 막거나 지원하지 않아요."
        case "sensitive": return "비밀번호나 인증 코드 입력 화면은 읽지 않아요."
        case "timeout": return "Chrome 응답 시간이 지났어요. 다른 페이지로 넘어가 주세요."
        case "empty": return "이 페이지에서 읽을 글을 찾지 못했어요. 이미지·동영상 위주이거나 로그인이 필요한 화면일 수 있어요."
        default: return "Chrome 임무 창과 연결하지 못했어요. Chrome의 Darvis 확장에서 임무 허용을 확인해 주세요."
        }
    }

    private func call(_ request: ChromeTabReadRequest) async throws -> AgentReply {
        try Task.checkCancellation()
        let portName = self.portName
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let port = CFMessagePortCreateRemote(nil, portName as CFString) else {
                        throw DarvisError.unsupported("Chrome 연결이 꺼져 있어요. Chrome의 Darvis 확장에서 임무 허용을 켜 주세요.") // copy:prompt
                    }
                    let data = try JSONEncoder().encode(request)
                    guard let response = ChromeBridgeKey.current.exchange(port, body: data, sendTimeout: 1, receiveTimeout: 10) else {
                        throw DarvisError.transport("Chrome 응답을 받지 못했어요. Chrome의 Darvis 확장 연결을 확인해 주세요.") // copy:prompt
                    }
                    let value = try JSONDecoder().decode(AgentReply.self, from: response)
                    guard value.id == request.id else { throw DarvisError.invalidRequest }
                    if let error = value.error {
                        if error == "closed" { throw MissionBrowserError.closed }
                        if error == "loading" { throw ChromeMissionFailure.loading }
                        if error == "sensitive" { throw MissionBrowserError.sensitive }
                        if let refusal = MissionWindowShot.message(for: error) { throw DarvisError.unsupported(refusal) }
                        throw DarvisError.unsupported(Self.message(for: error))
                    }
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

public actor PublicMissionBrowser: MissionBrowser {
    public static let sliceCharacters = 8_000
    private var current: WebPageContent?
    private var offset = 0

    public init() {}

    public func open(_ url: URL, note: String) async throws -> MissionPage {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        let page = try await PublicPageReader.read(components?.url ?? url, publicNetworkOnly: true)
        current = page
        offset = 0
        return slice()
    }

    public func scroll() async throws -> MissionPage {
        guard current != nil else { throw DarvisError.unsupported("먼저 페이지를 열어 주세요.") } // copy:prompt
        offset += Self.sliceCharacters
        return slice()
    }

    public func mark(quote: String, label: String) async throws -> Bool { false }
    public func note(_ text: String, count: Int?, countLabel: String?) async throws -> Bool { false }
    public func release(_ note: String) async { current = nil; offset = 0 }

    private func slice() -> MissionPage {
        guard let current else { return MissionPage(url: "", title: "", text: "", atEnd: true) }
        let characters = Array(current.text)
        let start = min(offset, characters.count)
        let end = min(start + Self.sliceCharacters, characters.count)
        return MissionPage(url: current.sourceURL.absoluteString, title: current.title, text: String(characters[start..<end]),
                           truncated: end < characters.count || current.isTruncated, atEnd: end >= characters.count)
    }
}
