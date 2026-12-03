import Foundation

public enum FastIntentApp: String, Codable, Sendable, CaseIterable {
    case chatGPT = "ChatGPT", claudeCode = "Claude Code", claude = "Claude", codex = "Codex", chrome = "Chrome", safari = "Safari"
    case notes = "Notes", textEdit = "TextEdit", messages = "Messages", spotify = "Spotify", music = "Music"

    var catalog: AppCatalog {
        switch self {
        case .chatGPT: .chatGPT
        case .claudeCode: .claudeCode
        case .claude: .claude
        case .codex: .codex
        case .chrome: .chrome
        case .safari: .safari
        case .notes: .notes
        case .textEdit: .textEdit
        case .messages: .messages
        case .spotify: .spotify
        case .music: .music
        }
    }

    public var bundleIDs: [String] { catalog.bundleIDs }

    public var title: String {
        switch self {
        case .notes: "메모"
        case .textEdit: "텍스트 편집기"
        case .messages: "메시지"
        case .music: "음악"
        default: rawValue
        }
    }

    var aliases: [String] { catalog.names(for: .fastIntent) }

    var surfaces: Set<FastIntentSurface> {
        switch self {
        case .chatGPT, .claude, .claudeCode, .codex: [.chat, .window]
        case .chrome, .safari: [.window, .tab]
        case .notes: [.note]
        case .textEdit: [.document]
        case .messages: [.chat]
        case .spotify, .music: []
        }
    }

    public var isAgentName: Bool { self == .claude || self == .claudeCode || self == .codex }
}

public enum FastIntentSurface: String, Codable, Sendable, CaseIterable {
    case chat, window, tab, document, note
}

public enum MediaCommand: String, Codable, Sendable, CaseIterable {
    case play, pause, next, previous, volumeUp, volumeDown, mute, unmute
}

public struct FastIntentContext: Sendable, Equatable {
    public var pointed: Bool
    public var decisionPending: Bool
    public init(pointed: Bool = false, decisionPending: Bool = false) { self.pointed = pointed; self.decisionPending = decisionPending }
}

public enum FastIntentDecision: Sendable, Equatable {
    case match(FastIntent)
    case abstain(String)
}

public enum FastIntent: Sendable, Equatable {
    case newItem(FastIntentApp, FastIntentSurface)
    case media(MediaCommand, app: FastIntentApp?)
    case ideaCapture(String)

    public var logName: String {
        switch self {
        case .newItem(let app, let surface): "app.new:\(app.rawValue):\(surface.rawValue)"
        case .media(let command, let app): "media:\(command.rawValue)" + (app.map { ":\($0.rawValue)" } ?? "")
        case .ideaCapture(let text): text.isEmpty ? "idea:empty" : "idea"
        }
    }

    public static func match(_ text: String, context: FastIntentContext = .init()) -> FastIntent? {
        if case .match(let intent) = decide(text, context: context) { return intent }
        return nil
    }

    public static func decide(_ text: String, context: FastIntentContext = .init()) -> FastIntentDecision {
        if let idea = IdeaCapture.parse(text) { return .match(.ideaCapture(idea)) }
        if context.pointed { return .abstain("pictures") }
        if context.decisionPending { return .abstain("pending-decision") }
        guard text.count <= 200, text.rangeOfCharacter(from: .controlCharacters) == nil else { return .abstain("length") }
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return .abstain("empty") }
        if matches(handOffRegex, normalized) { return .abstain("hand-off") }
        if matches(negationRegex, normalized) { return .abstain("negation") }
        if CodingIntent.isQuestion(text) {
            return .abstain("question")
        }
        if RequestRoute.first(text, among: [.appControl, .launchableApp, .calculation, .coding]) != nil {
            return .abstain("existing-path")
        }
        if let media = media(normalized) { return media }
        return newItem(normalized)
    }

    private static let handOffRegex = try! NSRegularExpression(pattern: #"한테|에게|더러|[:：]|\b(?:ask|tell)\b"#)
    private static let negationRegex = try! NSRegularExpression(pattern: #"말고|지\s*마|하지\s*마|않|(?:^|\s)안\s|(?:^|\s)못\s|\b(?:don'?t|do not|not|never|without|instead)\b"#)
    private static let agentCueRegex = try! NSRegularExpression(pattern: #"앱|어플|열고|열어서|켜고|켜서|띄우고|띄워서|실행하고|실행해서|들어가서|\b(?:open|launch|in|on)\b"#)

    private static let please = #"(?:\s*좀)?(?:\s*(?:줘|주세요|줄래|줄래요|해\s*줘|해\s*주세요|해|요|please))?"#
    private static let music = #"(?:(?:음악|노래|곡|뮤직|music|song)\s*(?:을|를|좀)?\s*)"#

    private static let mediaTable: [(MediaCommand, NSRegularExpression)] = {
        let rows: [(MediaCommand, String)] = [
            (.next, #"다음\s*(?:곡|노래|트랙)(?:으로)?(?:\s*(?:넘겨|넘어가|가|틀어|재생해))?|(?:곡|노래)\s*(?:을|를)?\s*넘겨|skip(?: (?:this|the))?(?: (?:track|song))?|next(?: (?:track|song))?"#),
            (.previous, #"(?:이전|앞)\s*(?:곡|노래|트랙)(?:으로)?(?:\s*(?:가|틀어|재생해|돌아가))?|previous(?: (?:track|song))?|last (?:track|song)"#),
            (.unmute, #"음소거\s*(?:해제|풀어|꺼)|소리\s*(?:다시\s*)?켜|unmute"#),
            (.mute, #"음소거(?:\s*해)?|소리\s*(?:좀\s*)?(?:꺼|끄기)|mute(?: (?:it|the sound|sound))?"#),
            (.volumeUp, #"(?:볼륨|소리|음량)\s*(?:을|를|좀)?\s*(?:좀\s*)?(?:더\s*)?(?:올려|높여|키워|크게|업)|(?:turn (?:the )?)?volume up|turn (?:it|the volume) up|louder"#),
            (.volumeDown, #"(?:볼륨|소리|음량)\s*(?:을|를|좀)?\s*(?:좀\s*)?(?:더\s*)?(?:내려|낮춰|줄여|작게|다운)|(?:turn (?:the )?)?volume down|turn (?:it|the volume) down|quieter"#),
            (.play, music + #"?(?:다시\s*)?재생|"# + music + #"(?:다시\s*)?틀어|(?:play|resume)(?: (?:the )?(?:music|song))?"#),
            (.pause, music + #"(?:멈춰|꺼|정지|중지|일시\s*정지)|일시\s*정지|pause(?: (?:the )?(?:music|song))?|stop (?:the )?music"#)
        ]
        return rows.map { command, body in (command, try! NSRegularExpression(pattern: "^(?:\(body))\(please)$")) }
    }()

    private static let mediaPlayerTable: [(FastIntentApp, NSRegularExpression)] = [FastIntentApp.spotify, .music].map { app in
        let names = app.aliases.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let body = "(?:\(names))(?:\\s*앱)?\\s*(?:에서|으로|로|을|를)?\\s*(?:(?:음악|노래)\\s*(?:을|를)?\\s*)?(?:틀어|재생|켜고 재생)|play (?:\(names))|play (?:music|songs?) (?:on|in) (?:\(names))"
        return (app, try! NSRegularExpression(pattern: "^(?:\(body))\(please)$"))
    }

    private static func media(_ text: String) -> FastIntentDecision? {
        for (command, regex) in mediaTable where matches(regex, text) { return .match(.media(command, app: nil)) }
        for (app, regex) in mediaPlayerTable where matches(regex, text) { return .match(.media(.play, app: app)) }
        return nil
    }

    static func withoutNewItemWords(_ line: String, recipe text: String) -> String {
        guard case .match = newItem(normalize(text)) else { return line }
        let full = NSRange(location: 0, length: (line as NSString).length)
        var current = line
        for regex in [newItemKoreanCaseInsensitive, newItemEnglishCaseInsensitive] {
            let range = NSRange(location: 0, length: (current as NSString).length)
            current = regex.stringByReplacingMatches(in: current, range: range, withTemplate: " ")
        }
        _ = full
        return current
    }

    private static let surfaceWords: [(String, FastIntentSurface)] = [
        ("대화", .chat), ("채팅", .chat), ("메시지", .chat), ("창", .window), ("윈도우", .window), ("탭", .tab),
        ("문서", .document), ("메모", .note), ("노트", .note)
    ]
    private static let surfaceMap: [String: FastIntentSurface] = Dictionary(uniqueKeysWithValues: surfaceWords)
    private static let englishSurfaces: [(String, FastIntentSurface)] = [
        ("chat", .chat), ("conversation", .chat), ("message", .chat), ("window", .window), ("tab", .tab),
        ("document", .document), ("doc", .document), ("note", .note)
    ]
    private static let englishSurfaceMap: [String: FastIntentSurface] = Dictionary(uniqueKeysWithValues: englishSurfaces)

    private static let newItemKorean = #"(?:^|\s)(?:새로운|새|새해)\s*("# + surfaceWords.map(\.0).joined(separator: "|") + #")(?:을|를|창)?(?:\s*하나)?(?=$|\s)"#
    private static let newItemEnglish = #"\b(?:a\s+)?(?:new|fresh)\s+("# + englishSurfaces.map(\.0).joined(separator: "|") + #")s?\b"#
    private static let newItemKoreanRegex = try! NSRegularExpression(pattern: newItemKorean)
    private static let newItemEnglishRegex = try! NSRegularExpression(pattern: newItemEnglish)
    private static let newItemKoreanCaseInsensitive = try! NSRegularExpression(pattern: newItemKorean, options: .caseInsensitive)
    private static let newItemEnglishCaseInsensitive = try! NSRegularExpression(pattern: newItemEnglish, options: .caseInsensitive)

    private static let appAliasRegexes: [(app: FastIntentApp, alias: String, regex: NSRegularExpression)] =
        FastIntentApp.allCases
            .flatMap { app in app.aliases.map { (app, $0) } }
            .sorted { $0.1.count > $1.1.count }
            .compactMap { app, alias in
                let escaped = NSRegularExpression.escapedPattern(for: alias)
                let start = alias.first.map { $0.isASCII && $0.isLetter } == true ? #"(?<![a-z0-9])"# : #"(?:^|(?<=\s))"#
                let pattern = start + escaped + #"(?:\s*(?:앱|어플))?(?:을|를|에서|에|으로|로|이랑|랑|하고|의|은|는|이|가)?(?=$|\s)"#
                guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
                return (app, alias, regex)
            }

    private static let fillerTrimSet = CharacterSet(charactersIn: ".,!?~…'\"“”")
    private static let normalizeTrimSet = CharacterSet(charactersIn: " .!?~…")

    private static func newItem(_ text: String) -> FastIntentDecision {
        var rest = text
        var found: [(FastIntentSurface, Bool)] = []
        for (regex, map) in [(newItemKoreanRegex, surfaceMap), (newItemEnglishRegex, englishSurfaceMap)] {
            let matches = regex.matches(in: rest, range: NSRange(rest.startIndex..., in: rest))
            for match in matches.reversed() {
                guard let whole = Range(match.range, in: rest), let word = Range(match.range(at: 1), in: rest),
                      let surface = map[String(rest[word])] else { continue }
                found.append((surface, rest[whole].contains("새해") && !["대화", "채팅"].contains(String(rest[word]))))
                rest.replaceSubrange(whole, with: " ")
            }
        }
        guard !found.isEmpty else { return .abstain("no-recipe") }
        guard found.count == 1 else { return .abstain("several-items") }
        let (surface, newYearElsewhere) = found[0]
        if newYearElsewhere { return .abstain("no-recipe") }

        var apps: [FastIntentApp] = []
        for entry in appAliasRegexes {
            guard rest.contains(entry.alias) else { continue }
            let hits = entry.regex.matches(in: rest, range: NSRange(rest.startIndex..., in: rest))
            guard !hits.isEmpty else { continue }
            if !apps.contains(entry.app) { apps.append(entry.app) }
            for hit in hits.reversed() { if let range = Range(hit.range, in: rest) { rest.replaceSubrange(range, with: " ") } }
        }
        guard !apps.isEmpty else { return .abstain("no-app") }
        guard apps.count == 1, let app = apps.first else { return .abstain("ambiguous-app") }
        guard app.surfaces.contains(surface) else { return .abstain("surface-mismatch") }
        if app.isAgentName, !matches(agentCueRegex, text) {
            return .abstain("agent-name")
        }
        let words = rest.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: fillerTrimSet) }
        for word in words where !word.isEmpty && !isFiller(word) { return .abstain("extra-words") }
        return .match(.newItem(app, surface))
    }

    private static let allFillers: Set<String> = {
        var set: Set<String> = [
            "좀", "하나", "한번", "그리고", "바로", "지금", "빨리", "앱", "어플", "앱을", "앱에서", "어플에서", "에서", "에", "를", "을",
            "줘", "주세요", "줄래", "줄래요", "해", "해줘", "해주세요", "해봐", "봐", "봐줘", "봐요", "부탁해", "부탁해요", "요",
            "내", "이", "맥", "맥에서", "맥북에서", "macbook에서", "mac에서",
            "open", "opens", "launch", "start", "begin", "create", "make", "and", "then", "a", "an", "the", "in", "on",
            "please", "app", "me", "up", "for", "can", "could", "you", "would", "go", "to", "bring", "pull", "with", "it",
            "열고", "열어서", "열기", "켜고", "켜서", "띄우고", "띄워서", "실행하고", "실행해서",
            "시작하고", "시작해서", "만들고", "만들어서", "생성하고", "생성해서", "들어가서", "달라고", "해달라고"
        ]
        let verbs = ["열어", "켜", "띄워", "실행해", "시작해", "만들어", "생성해", "들어가"]
        let endings = ["", "줘", "주세요", "줄래", "줄래요", "봐", "봐줘", "봐요", "달라", "달라고"]
        for verb in verbs { for ending in endings { set.insert(verb + ending) } }
        return set
    }()

    private static func isFiller(_ word: String) -> Bool { allFillers.contains(word) }

    static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: normalizeTrimSet)
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
