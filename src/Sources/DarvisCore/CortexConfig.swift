import Foundation

public enum CortexWorker: String, Codable, Hashable, CaseIterable, Sendable {
    case local
    case neon
    case opus
    case fable
    case sol
    case astra

    public var title: String {
        switch self {
        case .local: "로컬 Qwen4"
        case .neon: "Neon"
        case .opus: "Opus 5.5"
        case .fable: "Fable 5.1"
        case .sol: "Sol 6.2"
        case .astra: "Astra 6.2"
        }
    }

    public enum ConnectorKind: String, Sendable, Equatable {
        case local
        case claude
        case codex
        case antigravity
    }

    public var connector: ConnectorKind {
        switch self {
        case .local: .local
        case .opus, .fable: .claude
        case .sol, .astra: .codex
        case .neon: .antigravity
        }
    }

    public var conversationEngine: ConversationEngine? {
        switch self {
        case .local: .local
        case .opus, .fable: .claude
        case .sol, .astra: .gpt
        case .neon: .antigravity
        }
    }

    public var conversationModelID: String? {
        switch self {
        case .opus: "claude-opus-5-5"
        case .fable: "claude-fable-5-1"
        case .sol: "gpt-6.2-sol"
        case .astra: "gpt-6.2-astra"
        case .neon: "gemini-4-neon"
        case .local: nil
        }
    }

    public var acpWorkerName: String? {
        switch self {
        case .neon: "Antigravity"
        case .local, .opus, .fable, .sol, .astra: nil
        }
    }
}

public struct CortexAmbientBrief: Codable, Equatable, Sendable {
    public var topic: String
    public var summary: String
    public var ageSeconds: Double

    enum CodingKeys: String, CodingKey {
        case topic, summary
        case ageSeconds = "age_s"
    }

    public init(topic: String, summary: String, ageSeconds: Double = 0) {
        self.topic = topic
        self.summary = summary
        self.ageSeconds = ageSeconds
    }
}

public enum CortexRouteTier: String, Codable, Equatable, Sendable {
    case local
    case frontier
    case council
}

public struct AutoModelRoute: Codable, Equatable, Sendable {
    public var tier: CortexRouteTier
    public var model: CortexWorker
    public var parallel: [CortexWorker]
    public var effort: String
    public var reason: String
    public var reflexSay: String
    public var source: String
    public var latencyMs: Double

    enum CodingKeys: String, CodingKey {
        case tier, model, parallel, effort, reason, source
        case reflexSay = "reflex_say"
        case latencyMs = "latency_ms"
    }

    public init(tier: CortexRouteTier, model: CortexWorker, parallel: [CortexWorker] = [],
                effort: String = "low", reason: String = "", reflexSay: String = "",
                source: String = "fast", latencyMs: Double = 0) {
        self.tier = tier
        self.model = model
        self.parallel = parallel
        self.effort = effort
        self.reason = reason
        self.reflexSay = reflexSay
        self.source = source
        self.latencyMs = latencyMs
    }

    public var frontierWorkers: [CortexWorker] {
        ([model] + parallel).filter { $0 != .local }
    }
}

public enum CortexConfig {
    public static let enabledKey = "darvis.cortex.enabled"
    public static let urlKey = "darvis.cortex.url"
    public static let llmURLKey = "darvis.cortex.llm.url"
    public static let llmModelKey = "darvis.cortex.llm.model"
    public static let autoRouteKey = "darvis.cortex.autoRoute.enabled"
    public static let ttsVoiceKey = "darvis.cortex.ttsVoice"
    public static let defaultTTSVoice = "ara"
    public static let ttsVoiceChoices: [(id: String, title: String)] = [("ara", "Ara"), ("eve", "Eve")]
    public static let defaultPort = 18090
    public static let defaultLLMPort = 18080
    public static let defaultLLMModel = "qwen4-35b-a3b-q8"

    public static func llmBaseURL(defaults: UserDefaults = .standard,
                                  environment: [String: String] = ProcessInfo.processInfo.environment,
                                  guest: Bool = DarvisProfile.isGuest) -> URL? {
        if let raw = environment["DARVIS_CORTEX_LLM_URL"] ?? defaults.string(forKey: llmURLKey),
           !raw.isEmpty, let url = normalizedURL(raw) {
            return url.path.isEmpty ? url.appendingPathComponent("v1") : url
        }
        guard let cortex = baseURL(defaults: defaults, environment: environment, guest: guest),
              var comp = URLComponents(url: cortex, resolvingAgainstBaseURL: false) else { return nil }
        comp.port = defaultLLMPort
        comp.path = "/v1"
        return comp.url
    }

    public static func llmModel(defaults: UserDefaults = .standard,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let custom = environment["DARVIS_CORTEX_LLM_MODEL"] ?? defaults.string(forKey: llmModelKey) ?? ""
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultLLMModel : trimmed
    }

    public static func normalizedURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" "), !text.contains("\n") else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        if components.port == nil && !raw.contains("://") && !raw.contains(":") {
            components.port = defaultPort
        }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        return components.url
    }

    public static func baseURL(defaults: UserDefaults = .standard,
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               guest: Bool = DarvisProfile.isGuest) -> URL? {
        if let envRaw = environment["DARVIS_CORTEX_URL"], !envRaw.isEmpty {
            return normalizedURL(envRaw)
        }
        guard !guest || defaults.bool(forKey: enabledKey) else { return nil }
        guard defaults.bool(forKey: enabledKey),
              let stored = defaults.string(forKey: urlKey) else { return nil }
        return normalizedURL(stored)
    }

    public static func isEnabled(_ defaults: UserDefaults = .standard,
                                 environment: [String: String] = ProcessInfo.processInfo.environment,
                                 guest: Bool = DarvisProfile.isGuest) -> Bool {
        baseURL(defaults: defaults, environment: environment, guest: guest) != nil
    }

    public static func autoRouteEnabled(_ defaults: UserDefaults = .standard,
                                        environment: [String: String] = ProcessInfo.processInfo.environment,
                                        guest: Bool = DarvisProfile.isGuest) -> Bool {
        guard isEnabled(defaults, environment: environment, guest: guest) else { return false }
        if defaults.object(forKey: autoRouteKey) == nil { return true }
        return defaults.bool(forKey: autoRouteKey)
    }

    public static func autoRouteAvailableOnDevice(_ defaults: UserDefaults = .standard,
                                                  environment: [String: String] = ProcessInfo.processInfo.environment,
                                                  guest: Bool = DarvisProfile.isGuest) -> Bool {
        #if os(iOS)
        return !guest
        #else
        return autoRouteEnabled(defaults, environment: environment, guest: guest)
        #endif
    }

    public static func ttsVoice(_ defaults: UserDefaults = .standard) -> String {
        let raw = (defaults.string(forKey: ttsVoiceKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ttsVoiceChoices.contains(where: { $0.id == raw }) ? raw : defaultTTSVoice
    }

    public static func configure(url: String, enabled: Bool = true, autoRoute: Bool = true,
                                 defaults: UserDefaults = .standard) -> Bool {
        guard let normalized = normalizedURL(url) else { return false }
        defaults.set(normalized.absoluteString, forKey: urlKey)
        defaults.set(enabled, forKey: enabledKey)
        defaults.set(autoRoute, forKey: autoRouteKey)
        return true
    }
}

public enum AutoModelRouter {
    private static let explicitPatterns: [(NSRegularExpression, CortexWorker, String)] = [
        (try! NSRegularExpression(pattern: #"(?:^|\s)(?:네온|neon)(?:으로|로|한테|에게|\s*:)"#, options: .caseInsensitive), .neon, "직접 지정: Neon"),
        (try! NSRegularExpression(pattern: #"(?:^|\s)(?:오퍼스|opus|클로드|claude)(?:으로|로|한테|에게|\s*:)"#, options: .caseInsensitive), .opus, "직접 지정: Opus"),
        (try! NSRegularExpression(pattern: #"(?:^|\s)(?:페이블|fable)(?:으로|로|한테|에게|\s*:)"#, options: .caseInsensitive), .fable, "직접 지정: Fable"),
        (try! NSRegularExpression(pattern: #"(?:^|\s)(?:솔|sol)(?:으로|로|한테|에게|\s*:)"#, options: .caseInsensitive), .sol, "직접 지정: Sol"),
        (try! NSRegularExpression(pattern: #"(?:^|\s)(?:아스트라|astra)(?:으로|로|한테|에게|\s*:)"#, options: .caseInsensitive), .astra, "직접 지정: Astra"),
        (try! NSRegularExpression(pattern: #"(?:^|\s)(?:로컬|local|큐웬|qwen)(?:으로|로|한테|에게|\s*:)"#, options: .caseInsensitive), .local, "직접 지정: Local")
    ]

    private static let trivialLocalRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:안녕|하이|헬로|hello|hi|hey|야|다비스|자비스|darvis|jarvis|고마워|감사|응|어|네|알겠어|오케이|ok|okay|잠깐|멈춰|스톱|stop|몇\s*시|오늘\s*며칠|볼륨|소리|음악|재생|일시정지)[\s!?.~]*$"#,
        options: .caseInsensitive
    )

    private static let screenCueRegex = try! NSRegularExpression(
        pattern: #"(?:화면\s*(?:봐|보고|클릭|눌러|조작|캡처)|여기\s*(?:클릭|눌러|봐)|이거\s*뭐야|지금\s*보고\s*있는|브라우저에서\s*(?:열고|클릭|눌러))"#,
        options: .caseInsensitive
    )

    private static let orchestratorCueRegex = try! NSRegularExpression(
        pattern: #"(?:캡틴|captain|dasks|다스크|대스크|보드\s*(?:확인|상태|현황|봐)|카드\s*(?:만들|올려|추가|생성|확인|보여|현황|상태)|작업\s*(?:맡겨|보내|돌려|현황|상태)|내\s*차례|진행률)"#,
        options: .caseInsensitive
    )

    public static func fastPick(_ prompt: String, hasImages: Bool = false) -> AutoModelRoute? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return AutoModelRoute(tier: .local, model: .local, effort: "low", reason: "빈 입력", source: "fast")
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        for (regex, worker, reason) in explicitPatterns {
            if regex.firstMatch(in: text, range: range) != nil {
                let tier: CortexRouteTier = worker == .local ? .local : .frontier
                return AutoModelRoute(
                    tier: tier,
                    model: worker,
                    effort: tier == .local ? "low" : "high",
                    reason: reason,
                    reflexSay: tier == .local ? "" : "바로 진행할게요.",
                    source: "fast"
                )
            }
        }
        if hasImages || screenCueRegex.firstMatch(in: text, range: range) != nil {
            return AutoModelRoute(
                tier: .frontier,
                model: .sol,
                effort: "medium",
                reason: "화면 작업",
                reflexSay: "화면 바로 보고 있어요.",
                source: "fast"
            )
        }
        if orchestratorCueRegex.firstMatch(in: text, range: range) != nil {
            return AutoModelRoute(
                tier: .frontier,
                model: .opus,
                effort: "medium",
                reason: "본체 · Captain/Dasks",
                reflexSay: "바로 확인해볼게요.",
                source: "fast"
            )
        }
        if trivialLocalRegex.firstMatch(in: text, range: range) != nil {
            return AutoModelRoute(
                tier: .local,
                model: .local,
                effort: "low",
                reason: "즉답 요청",
                source: "fast"
            )
        }
        return nil
    }

    public static func parse(_ data: Data) -> AutoModelRoute? {
        guard var route = try? JSONDecoder().decode(AutoModelRoute.self, from: data) else { return nil }
        route.parallel = route.parallel.filter { $0 != .local && $0 != route.model }
        if route.model == .local {
            if let first = route.parallel.first {
                route.model = first
                route.parallel.removeFirst()
                route.tier = route.parallel.isEmpty ? .frontier : .council
            } else {
                route.tier = .local
                route.reflexSay = ""
            }
        } else {
            route.tier = route.parallel.isEmpty ? .frontier : .council
        }
        return route
    }
}
