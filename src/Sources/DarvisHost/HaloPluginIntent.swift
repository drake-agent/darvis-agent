import Foundation

public enum HaloPluginIntent: Equatable, Sendable {
    case build(words: String)
    case fix(id: String, words: String)
    case on(String), off(String)
    case revert
    case list
    case polish
    case unclear(String)

    public static let recentWindow: TimeInterval = 30 * 60

    public struct Plugin: Sendable {
        public let id: String, name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public static func parse(_ text: String, plugins: [Plugin], last: String?, recent: Bool) -> HaloPluginIntent? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let line = sentence(words) else { return nil }
        if match(listForms, line.replacingOccurrences(of: " ", with: "")) != nil || match(listEnglish, line) != nil { return .list }
        if let slots = match(buildForms, line) {
            let topic = slots["topic", default: ""].trimmingCharacters(in: .whitespaces)
            guard !topic.isEmpty, clean(topic) else { return nil }
            if case .one = target(normalized(topic), plugins: plugins) { return .unclear("같은 이름의 플러그인이 있어요 · 고쳐줘로 다음 버전을 지어요") }
            return .build(words: words)
        }
        if let slots = match(fixForms, line) {
            let name = slots["name", default: ""], change = slots["change"]
            if let change, !clean(change, show: true) || target(normalized(change), plugins: plugins) != .none { return nil }
            switch named(name, plugins: plugins) {
            case .one(let id): return .fix(id: id, words: words)
            case .two: return .unclear("같은 이름의 플러그인이 둘 있어요 · 어느 쪽인지 모르겠어요")
            case .bare: return last.map { .fix(id: $0, words: words) } ?? .unclear("고칠 플러그인을 모르겠어요 · 이름을 말해 주세요")
            case .back(let saidPlugin):
                if saidPlugin || recent, let last { return .fix(id: last, words: words) }
                return saidPlugin ? .unclear("고칠 플러그인을 모르겠어요 · 이름을 말해 주세요") : nil
            case .unknown(let saidPlugin, let clean):
                guard clean else { return nil }
                if saidPlugin { return .unclear("고칠 플러그인을 모르겠어요 · 이름을 말해 주세요") }
                return polishes(normalized(name)) ? .polish : nil
            }
        }
        if let slots = match(switchForms, line) {
            let off = ["꺼", "숨겨", "off", "hide"].contains(slots["verb", default: ""])
            switch named(slots["name", default: ""], plugins: plugins) {
            case .one(let id): return off ? .off(id) : .on(id)
            case .two: return .unclear("같은 이름의 플러그인이 둘 있어요")
            case .bare: return .unclear("그런 이름의 플러그인이 없어요")
            case .back(let saidPlugin): return saidPlugin ? .unclear("그런 이름의 플러그인이 없어요") : nil
            case .unknown(let saidPlugin, let clean): return saidPlugin && clean ? .unclear("그런 이름의 플러그인이 없어요") : nil
            }
        }
        if let slots = match(revertForms, line) {
            guard let name = slots["name"] else { return recent ? .revert : nil }
            switch named(name, plugins: plugins) {
            case .bare: return .revert
            case .back(let saidPlugin): return saidPlugin || recent ? .revert : nil
            case .one(let id): return id == last ? .revert : .unclear("되돌려줘는 마지막으로 바뀐 플러그인만 돼요")
            case .two: return .unclear("같은 이름의 플러그인이 둘 있어요")
            case .unknown(let saidPlugin, let clean): return saidPlugin && clean ? .unclear("그런 이름의 플러그인이 없어요") : nil
            }
        }
        return nil
    }

    private static let ending = #"(?: ?(?:줘|주세요))"#
    private static let listForms = [#"^플러그인(?:들)?(?:(?:목록|리스트)?보여(?:줘|주세요)|뭐(?:가)?있어\??)$"#]
    private static let listEnglish = [#"^(?:list|show)(?: me)?(?: all)?(?: my| the)? plugins$"#, #"^what plugins do i have\??$"#]
    private static let buildForms = [#"^(?<topic>.+?) ?플러그인(?:을)?(?: 하나| 한 ?개)? ?(?:만들어|지어)\#(ending)$"#,
                                     #"^(?:please )?(?:make|build|create)(?: me)? an? (?<topic>.+) plugin(?: please)?$"#]
    private static let fixForms = [#"^(?<name>.+?) ?(?:고쳐|바꿔|수정해|손봐|다듬어)\#(ending)(?::?(?: (?<change>.+))?)?$"#,
                                   #"^(?:fix|update|change) (?:the |my )?(?<name>.+)$"#]
    private static let switchForms = [#"^(?<name>.+?) ?(?<verb>켜|꺼|숨겨|보여)\#(ending)$"#,
                                      #"^turn (?<verb>on|off) (?:the |my )?(?<name>.+)$"#,
                                      #"^(?<verb>hide) (?:the |my )?(?<name>.+)$"#]
    private static let revertForms = [#"^(?:(?<name>.+?) ?)?(?:되돌려|이전 버전으로 (?:되)?돌려)\#(ending)$"#, #"^undo(?: it| that)?$"#]

    static func sentence(_ words: String) -> String? {
        guard !words.isEmpty, words.count <= 400 else { return nil }
        var text = words
        if let end = text.last, ".!".contains(end) || (end == "요" && !text.hasSuffix("세요")) { text.removeLast() }
        let line = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    private static let compiled: [String: NSRegularExpression] = {
        var all: [String: NSRegularExpression] = [:]
        for pattern in listForms + listEnglish + buildForms + fixForms + switchForms + revertForms + [koreanRequest, koreanRequestNoShow, negation] {
            all[pattern] = try? NSRegularExpression(pattern: pattern)
        }
        return all
    }()

    static func match(_ forms: [String], _ line: String) -> [String: String]? {
        let range = NSRange(location: 0, length: (line as NSString).length)
        for form in forms {
            guard let regex = compiled[form], let found = regex.firstMatch(in: line, range: range) else { continue }
            var slots: [String: String] = [:]
            for name in ["topic", "name", "change", "verb"] {
                let group = found.range(withName: name)
                if group.location != NSNotFound { slots[name] = (line as NSString).substring(with: group) }
            }
            return slots
        }
        return nil
    }

    enum Named: Equatable { case bare, back(saidPlugin: Bool), one(String), two, unknown(saidPlugin: Bool, clean: Bool) }

    static func named(_ slot: String, plugins: [Plugin]) -> Named {
        var core = slot.trimmingCharacters(in: .whitespaces), saidPlugin = false
        for word in ["플러그인", "plugin"] where core.hasSuffix(word) {
            core = String(core.dropLast(word.count)).trimmingCharacters(in: .whitespaces); saidPlugin = true
            break
        }
        if core.isEmpty { return .bare }
        if ["그거", "그것", "그"].contains(core) { return .back(saidPlugin: saidPlugin) }
        var keys = [normalized(core)]
        if let end = core.last, "을를".contains(end) { keys.append(normalized(String(core.dropLast()))) }
        for key in keys where !key.isEmpty {
            let hits = plugins.filter { normalized($0.name) == key }
            if hits.count == 1 { return .one(hits[0].id) }
            if hits.count > 1 { return .two }
        }
        return .unknown(saidPlugin: saidPlugin, clean: clean(core))
    }

    private static let koreanRequest = #"(?:만들어|지어|고쳐|바꿔|수정해|손봐|다듬어|켜|꺼|숨겨|보여|되돌려|지워|삭제해) ?(?:줘|주세요|주고|줄래|주라|주지)"#
    private static let koreanRequestNoShow = #"(?:만들어|지어|고쳐|바꿔|수정해|손봐|다듬어|켜|꺼|숨겨|되돌려|지워|삭제해) ?(?:줘|주세요|주고|줄래|주라|주지)"#
    private static let negation = #"지 ?(?:마|말)|않"#
    private static let requestStems = ["만들어", "지어", "고쳐", "바꿔", "수정해", "손봐", "다듬어", "켜", "꺼", "숨겨", "보여", "되돌려",
                                       "지워", "삭제해"]
    private static let plainStems = ["만들", "짓", "지으", "고치", "바꾸", "수정하", "손보", "다듬", "끄", "숨기", "되돌리", "지우", "삭제하"]
    private static let verbEndings = ["고", "고서", "고선", "고는", "고나서", "서", "자", "지", "면", "으면", "다가", "거나", "든", "든지",
                                      "래", "라", "요", "줘", "줘서", "줘요", "주고", "주고서", "주면", "주자", "주지", "줄래", "주라", "주세요"]
    static func isVerbWord(_ token: String, show: Bool) -> Bool {
        for stem in requestStems where token.hasPrefix(stem) && !(show && stem == "보여") {
            let rest = token.dropFirst(stem.count)
            if rest.isEmpty || verbEndings.contains(String(rest)) { return true }
        }
        for stem in plainStems where token.hasPrefix(stem) && verbEndings.contains(String(token.dropFirst(stem.count))) { return true }
        return false
    }
    private static let blockedWords: Set<String> = [
        "안", "못", "말고", "마", "그리고", "하고", "또", "and", "then", "dont", "not", "never", "no", "cannot",
        "어떻게", "어떡해", "왜", "how", "why", "can", "could", "would", "아까", "방금", "어제", "전에", "지난번", "저번",
        "만든", "지은", "만들었던", "지었던", "earlier", "yesterday"
    ]
    private static let englishVerbs: Set<String> = ["make", "build", "create", "fix", "change", "update", "turn", "show", "list",
                                                     "hide", "undo", "delete", "remove"]
    private static let englishObjects: Set<String> = ["a", "an", "the", "my", "me", "it", "this", "that", "on", "off", "all"]
    private static let askingStems = Set("있없했하되됐었았였겠는맞좋갔왔봤드")

    static func clean(_ slot: String, show: Bool = false) -> Bool {
        if slot.contains(where: { "\"'“”‘’`「」『』;,?？".contains($0) }) { return false }
        if slot.contains("플러그인") || slot.contains("plugin") { return false }
        if found(show ? koreanRequestNoShow : koreanRequest, slot) || found(negation, slot) { return false }
        let tokens = slot.split(separator: " ").map(String.init)
        for (index, token) in tokens.enumerated() {
            if blockedWords.contains(token) || isVerbWord(token, show: show) { return false }
            if token.count > 2, token.hasSuffix("하고") { return false }
            if token.hasSuffix("까") { return false }
            if token.count >= 2, let end = token.last, "나니".contains(end), askingStems.contains(token[token.index(token.endIndex, offsetBy: -2)]) {
                return false
            }
            if englishVerbs.contains(token), index + 1 < tokens.count, englishObjects.contains(tokens[index + 1]) { return false }
        }
        return true
    }

    private static func found(_ pattern: String, _ text: String) -> Bool {
        compiled[pattern]?.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    enum Target: Equatable { case none, one(String), two }

    static func target(_ flat: String, plugins: [Plugin]) -> Target {
        let hits = plugins.filter { let name = normalized($0.name); return !name.isEmpty && flat.contains(name) }
        guard let longest = hits.map({ normalized($0.name).count }).max() else { return .none }
        let best = hits.filter { normalized($0.name).count == longest }
        return best.count == 1 ? .one(best[0].id) : .two
    }

    static func polishes(_ flat: String) -> Bool {
        has(flat, ["darvis", "다비스", "자비스", "halo", "할로", "노치", "비서실장"]) && has(flat, ["화면", "창", "노치", "디자인", "모양"])
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    private static func has(_ flat: String, _ needles: [String]) -> Bool { needles.contains { flat.contains(normalized($0)) } }
}
