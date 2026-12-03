import Foundation

enum AgentNames {
    static let claude = ["클로드", "글로드", "claude", "cloud"]
    static let claudeCode = ["클로드 코드", "클로드코드", "글로드 코드", "cloud 코드", "cloud code", "claude code", "클라우드 코드"]
    static let codex = ["코덱스", "codex"]
}

enum AppCatalog: CaseIterable {
    case chatGPT, claudeCode, claude, codex, chrome, safari, notes, textEdit, messages, spotify, music, calculator, finder, systemSettings

    enum Reader { case agent, appPhrase, fastIntent }

    private static let leftOut: [Reader: Set<String>] = [
        .agent: ["cloud"],
        .fastIntent: ["텍스트 편집"]
    ]

    func names(for reader: Reader) -> [String] {
        names.filter { !(Self.leftOut[reader]?.contains($0) ?? false) }
    }

    private var names: [String] {
        switch self {
        case .chatGPT: ["chatgpt", "chat gpt", "챗gpt", "챗 gpt", "챗지피티", "챗 지피티", "쳇지피티", "채채피티", "채체피티", "챗치피티",
                        "최체 pt", "최체pt", "지피티", "gcpt", "gpt"]
        case .claudeCode: AgentNames.claudeCode
        case .claude: AgentNames.claude
        case .codex: AgentNames.codex
        case .chrome: ["구글 크롬", "google chrome", "크롬", "chrome"]
        case .safari: ["사파리", "safari"]
        case .notes: ["메모 앱", "메모", "apple notes", "notes"]
        case .textEdit: ["텍스트 편집기", "텍스트편집기", "텍스트 편집", "textedit", "text edit"]
        case .messages: ["아이메시지", "imessage", "메시지 앱", "메시지", "messages"]
        case .spotify: ["스포티파이", "spotify"]
        case .music: ["애플 뮤직", "apple music", "음악 앱", "뮤직 앱"]
        case .calculator: ["계산기", "calculator"]
        case .finder: ["파인더", "finder"]
        case .systemSettings: ["시스템 설정", "시스템설정", "system settings"]
        }
    }

    var bundleIDs: [String] {
        switch self {
        case .chatGPT: ["com.openai.chat"] + Self.codex.bundleIDs
        case .claude, .claudeCode: ["com.anthropic.claudefordesktop"]
        case .codex: ["com.openai.codex"]
        case .chrome: ["com.google.Chrome"]
        case .safari: ["com.apple.Safari"]
        case .notes: ["com.apple.Notes"]
        case .textEdit: ["com.apple.TextEdit"]
        case .messages: ["com.apple.MobileSMS"]
        case .spotify: ["com.spotify.client"]
        case .music: ["com.apple.Music"]
        case .calculator: ["com.apple.calculator"]
        case .finder: ["com.apple.finder"]
        case .systemSettings: ["com.apple.systempreferences"]
        }
    }
}
