import Foundation

public enum LaunchableApp: String, CaseIterable, Sendable, Codable {
    case notes = "Notes", safari = "Safari", chrome = "Chrome", codex = "Codex"
    case calculator = "Calculator", claude = "Claude"
    case finder = "Finder", textEdit = "TextEdit", systemSettings = "System Settings"

    var catalog: AppCatalog {
        switch self {
        case .notes: .notes
        case .safari: .safari
        case .chrome: .chrome
        case .codex: .codex
        case .calculator: .calculator
        case .claude: .claude
        case .finder: .finder
        case .textEdit: .textEdit
        case .systemSettings: .systemSettings
        }
    }

    public var bundleID: String { catalog.bundleIDs[0] }

    fileprivate var aliases: [String] { catalog.names(for: .appPhrase) }

    public static func named(_ name: String) -> Self? {
        allCases.first { $0.aliases.contains(AppPhrase.normalize(name)) }
    }

    public static func parse(_ prompt: String) throws -> Self? {
        if case .launch(let app) = try AppPhrase.parse(prompt) { return app }
        return nil
    }
}

public enum AppControlOperation: String, Codable, Sendable {
    case hide, frontmost, list
    case calculate, writeText, newDocument, selectAll
    case tileWindows, nextWindow, previousWindow, accessibilitySettings
}

public struct AppControlCommand: Codable, Sendable, Equatable {
    public var operation: AppControlOperation
    public var app: LaunchableApp?
    public var payload: String?

    public init(operation: AppControlOperation, app: LaunchableApp? = nil, payload: String? = nil) {
        self.operation = operation
        self.app = app
        self.payload = payload
    }

    public static func parse(_ prompt: String) throws -> Self? {
        if case .control(let command) = try AppPhrase.parse(prompt) { return command }
        return nil
    }

    public init(_ windows: WindowTilingCommand) {
        switch windows {
        case .tile(let count): self.init(operation: .tileWindows, payload: count.map(String.init))
        case .next: self.init(operation: .nextWindow)
        case .previous: self.init(operation: .previousWindow)
        case .accessibilitySettings: self.init(operation: .accessibilitySettings)
        }
    }

    public var windowTiling: WindowTilingCommand? {
        guard app == nil else { return nil }
        switch operation {
        case .tileWindows:
            guard let payload else { return .tile(count: nil) }
            guard let count = Int(payload), (2...WindowTilingCommand.maximumCount).contains(count), String(count) == payload else { return nil }
            return .tile(count: count)
        case .nextWindow: return payload == nil ? .next : nil
        case .previousWindow: return payload == nil ? .previous : nil
        case .accessibilitySettings: return payload == nil ? .accessibilitySettings : nil
        default: return nil
        }
    }
}

private enum AppPhrase {
    case launch(LaunchableApp), control(AppControlCommand)

    static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func parse(_ prompt: String) throws -> Self? {
        if let windows = WindowTilingCommand.parse(prompt) { return .control(.init(windows)) }
        if let native = try? nativeAction(prompt) { return .control(native) }
        let text = normalize(prompt)
        let names = LaunchableApp.allCases.flatMap(\.aliases).map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let targeted = matches("(?:\(names))", text) || matches(#"(?:현재|실행 중인|열린)\s*앱|(?:current|running|list) apps?|지금 (?:어떤|무슨) 앱"#, text)
        guard targeted else { return nil }
        guard prompt.count <= 512, prompt.rangeOfCharacter(from: .controlCharacters) == nil else { throw RequestRoute.Unclaimed(unsupported) }
        if let exact = single(text) { return exact }
        let correction = try NSRegularExpression(pattern: #"\s*,?\s+아니\s*,?\s+"#)
        let parts = correction.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt))
        if parts.count == 1, let range = Range(parts[0].range, in: prompt),
           try rawSingle(String(prompt[..<range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: ", "))) != nil,
           let final = try rawSingle(String(prompt[range.upperBound...])) {
            return final
        }
        let startsWithApp = matches("^(?:(?:open|launch|hide|switch to|ask|tell) )?(?:\(names))(?: |을|를|에서|에게|한테|에|로|으로|$)", text)
        let directive = matches(#"열어|열지|열고|켜|끄|띄워|실행|숨겨|가려|전환|보여|알려|\b(?:open|launch|hide|switch|apps)\b"#, text)
        if startsWithApp || directive || !parts.isEmpty { throw RequestRoute.Unclaimed(unsupported) }
        return nil
    }

    private static func rawSingle(_ text: String) throws -> Self? {
        if let native = try nativeAction(text) { return .control(native) }
        return single(normalize(text))
    }

    private static func nativeAction(_ prompt: String) throws -> AppControlCommand? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let editor = names(.textEdit)
        let end = #"(?:\s*(?:줘|주세요))?[.!?]?$"#
        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
        if let payload = capture("^" + editor + #"(?:에|에서) (.+) 입력해"# + end) {
            var exact = payload
            for (open, close) in [("\"", "\""), ("'", "'"), ("“", "”")] {
                if exact.hasPrefix(open), exact.hasSuffix(close), exact.count >= 2 {
                    exact = String(exact.dropFirst().dropLast()); break
                }
            }
            let forbidden = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n\t"))
            guard !exact.isEmpty, exact.utf8.count <= 8_000, exact.rangeOfCharacter(from: forbidden) == nil else {
                throw DarvisError.unsupported("텍스트 편집기 입력 실패 · 입력할 글 확인")
            }
            return .init(operation: .writeText, app: .textEdit, payload: exact)
        }
        let normalized = normalize(text)
        if matches("^" + editor + #"(?:에|에서) (?:새 문서|새로운 문서)(?:를)? (?:만들어|열어)"# + end, normalized) {
            return .init(operation: .newDocument, app: .textEdit)
        }
        if matches("^" + editor + #"에서 (?:모두 선택|전체 선택)(?:해)?"# + end, normalized) {
            return .init(operation: .selectAll, app: .textEdit)
        }
        if let expression = capture("^" + names(.calculator) + #"(?:에서|로) (.+?) (?:계산해|계산)"# + end) {
            guard let result = try CalculationCommand.parse(expression + " 계산해 줘"),
                  matches(#"^[0-9]{1,9}(?:\.[0-9]{1,6})? [+*/-] [0-9]{1,9}(?:\.[0-9]{1,6})?$"#, result.expression) else {
                throw DarvisError.unsupported("계산기는 두 숫자 사칙연산만 · 예: ‘계산기에서 12 더하기 3 계산해줘’")
            }
            return .init(operation: .calculate, app: .calculator, payload: result.expression)
        }
        return nil
    }

    private static func names(_ app: LaunchableApp) -> String {
        "(?:" + app.aliases.map(NSRegularExpression.escapedPattern).joined(separator: "|") + ")"
    }

    private static func single(_ text: String) -> Self? {
        let text = text.replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        let please = #"(?:\s*(?:줘|주세요))?"#
        if matches(#"^(?:현재 앱(?:을)?\s*(?:알려|보여)"# + please + #"|지금 (?:어떤 앱 켜져 있어|무슨 앱이야)|current app)$"#, text) {
            return .control(.init(operation: .frontmost))
        }
        if matches(#"^(?:(?:실행 중인 앱|열린 앱 목록)(?:을)?\s*보여"# + please + #"|running apps|list apps)$"#, text) {
            return .control(.init(operation: .list))
        }
        for app in LaunchableApp.allCases {
            let names = app.aliases.map(NSRegularExpression.escapedPattern).joined(separator: "|")
            let noun = "(?:\(names))(?:\\s*앱)?"
            let object = noun + #"(?:을|를)?\s*(?:좀\s*)?"#
            let launch = object + #"(?:열어|켜|띄워|실행해|실행시켜)"# + please
            let switchApp = noun + #"(?:으로|로)\s*전환해"# + please
            let show = object + #"(?:앞에|앞으로)\s*보여"# + please
            let english = #"(?:open|launch|switch to)\s+(?:"# + names + #")(?: app)?"#
            if matches("^(?:\(launch)|\(switchApp)|\(show)|\(english))$", text) { return .launch(app) }
            let hide = object + #"(?:숨겨|가려)"# + please
            if matches("^(?:\(hide)|hide (?:"+names+")(?: app)?)$", text) { return .control(.init(operation: .hide, app: app)) }
        }
        return nil
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static var unsupported: DarvisError {
        .unsupported("앱 동작은 한 번에 하나씩 요청해 주세요. ‘계산기 켜줘’, ‘크롬으로 전환해줘’, ‘메모 숨겨줘’, ‘현재 앱 알려줘’, ‘실행 중인 앱 보여줘’를 지원해요. 말을 고칠 때는 ‘메모 열어, 아니 계산기 켜줘’처럼 말해 주세요.")
    }
}
