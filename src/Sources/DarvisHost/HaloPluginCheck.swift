import Foundation
import JavaScriptCore

public struct HaloManifest: Equatable, Sendable {
    public let id: String
    public let name: String
    public let version: Int
    public let author: String
    public let slots: [String]
    public let reads: [String]
    public let network: Bool
}

public struct HaloBundle: Equatable, Sendable {
    public let manifest: HaloManifest
    public let manifestData: Data
    public let html: String
    public let css: String
    public let javascript: String

    public var files: [(name: String, data: Data)] {
        [("plugin.json", manifestData), ("board.html", Data(html.utf8)), ("board.css", Data(css.utf8)), ("board.js", Data(javascript.utf8))]
    }
}

public enum HaloRefusal: Error, Equatable, Sendable {
    case notJSON, answerKeys, duplicateKey
    case unknownKey(String), missingKey(String)
    case badID, badName, badVersion, badAuthor, notAlex, badSlots, badReads
    case unknownSlot(String), unknownRead(String), readsNotYet(String)
    case network, boardTooBig, boardInvalid
    case otherID, otherVersion, baseMoved, duplicateID, versionExists
    case storeFailed, timedOut, said(String)

    public var reason: String {
        switch self {
        case .notJSON: "플러그인 답이 JSON이 아님"
        case .answerKeys: "플러그인 답은 plugin.json·board.html·board.css·board.js 네 가지만"
        case .duplicateKey: "같은 항목이 두 번 나옴"
        case .unknownKey(let key): "plugin.json에 모르는 항목 (\(key))"
        case .missingKey(let key): "plugin.json에 빠진 항목 (\(key))"
        case .badID: "이름표(id): 영어 소문자·숫자·- 3~40자"
        case .badName: "보이는 이름: 1~30자"
        case .badVersion: "버전: 1 이상의 정수"
        case .badAuthor: "만든 이: 미리 지음·Alex·Eve 중 하나"
        case .notAlex: "만든 이: Darvis가 짓는 플러그인은 Alex"
        case .badSlots: "붙는 곳 없음 또는 겹침"
        case .badReads: "읽는 것 겹침"
        case .unknownSlot(let slot): "모르는 붙는 곳 (\(slot))"
        case .unknownRead(let read): "허용 밖의 읽기 (\(read))"
        case .readsNotYet(let read): "아직 데이터 읽기는 안 됨 (\(read))"
        case .network: "바깥 통신 불가 — 플러그인은 바깥과 통신 안 함"
        case .boardTooBig: "화면 코드가 너무 큼 (180KB까지)"
        case .boardInvalid: "화면 코드 읽기 실패"
        case .otherID: "다른 이름표로 답함"
        case .otherVersion: "다른 버전으로 답함"
        case .baseMoved: "짓는 동안 버전이 바뀌어 저장 안 함"
        case .duplicateID: "같은 이름표의 플러그인이 있어요"
        case .versionExists: "그 버전 폴더가 이미 있어 저장 안 함"
        case .storeFailed: "저장하지 못함 — 지금 버전 그대로"
        case .timedOut: "10분 안에 못 지어 멈춤"
        case .said(let line): line
        }
    }
}

public enum HaloPluginCheck {
    public static let slotNames = ["composer", "sidebar"]
    public static let readNames = ["tasks.today"]
    public static let authors = ["builtin", "alex", "eve"]
    static let manifestKeys = ["id", "name", "version", "author", "slots", "reads", "network"]
    public static let answerKeys: Set<String> = ["plugin.json", "board.html", "board.css", "board.js"]
    public static let boardLimit = 180_000

    public struct Pin: Equatable, Sendable {
        public let id: String, base: Int, version: Int
        public init(id: String, base: Int, version: Int) { self.id = id; self.base = base; self.version = version }
    }

    public static func answer(_ text: String, pin: Pin?) throws -> HaloBundle {
        let body = unfenced(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let data = Data(body.utf8)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw HaloRefusal.notJSON }
        guard !JSONKeys.hasDuplicate(body) else { throw HaloRefusal.duplicateKey }
        guard Set(object.keys) == answerKeys, let manifestObject = object["plugin.json"] as? [String: Any],
              let html = object["board.html"] as? String, let css = object["board.css"] as? String,
              let javascript = object["board.js"] as? String else { throw HaloRefusal.answerKeys }
        let manifestData = try JSONSerialization.data(withJSONObject: manifestObject, options: [.sortedKeys, .withoutEscapingSlashes])
        let manifest = try self.manifest(manifestData)
        if let pin {
            guard manifest.id == pin.id else { throw HaloRefusal.otherID }
            guard manifest.version == pin.version else { throw HaloRefusal.otherVersion }
        } else if manifest.version != 1 { throw HaloRefusal.otherVersion }
        try board(html: html, css: css, javascript: javascript)
        return HaloBundle(manifest: manifest, manifestData: manifestData, html: html, css: css, javascript: javascript)
    }

    public static func load(_ folder: URL) throws -> HaloBundle {
        func text(_ name: String) throws -> String {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let value = String(data: data, encoding: .utf8) else { throw HaloRefusal.missingKey(name) }
            return value
        }
        guard let manifestData = try? Data(contentsOf: folder.appendingPathComponent("plugin.json")) else { throw HaloRefusal.missingKey("plugin.json") }
        let manifest = try self.manifest(manifestData)
        let html = try text("board.html"), css = try text("board.css"), javascript = try text("board.js")
        try board(html: html, css: css, javascript: javascript)
        return HaloBundle(manifest: manifest, manifestData: manifestData, html: html, css: css, javascript: javascript)
    }

    public static func manifest(_ data: Data) throws -> HaloManifest {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw HaloRefusal.notJSON }
        guard !JSONKeys.hasDuplicate(String(decoding: data, as: UTF8.self)) else { throw HaloRefusal.duplicateKey }
        if let extra = object.keys.filter({ !manifestKeys.contains($0) }).sorted().first { throw HaloRefusal.unknownKey(extra) }
        if let missing = manifestKeys.first(where: { object[$0] == nil }) { throw HaloRefusal.missingKey(missing) }
        guard let id = object["id"] as? String else { throw HaloRefusal.badID }
        guard let name = object["name"] as? String else { throw HaloRefusal.badName }
        guard let rawVersion = object["version"] as? NSNumber, !isBool(rawVersion),
              rawVersion.doubleValue == rawVersion.doubleValue.rounded(), abs(rawVersion.doubleValue) < 1e9 else { throw HaloRefusal.badVersion }
        guard let author = object["author"] as? String else { throw HaloRefusal.badAuthor }
        guard let slots = object["slots"] as? [String] else { throw HaloRefusal.badSlots }
        guard let reads = object["reads"] as? [String] else { throw HaloRefusal.badReads }
        guard let rawNetwork = object["network"] as? NSNumber, isBool(rawNetwork) else { throw HaloRefusal.network }
        let idChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        guard (3...40).contains(id.count), id.unicodeScalars.allSatisfy(idChars.contains) else { throw HaloRefusal.badID }
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines), (1...30).contains(name.count),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw HaloRefusal.badName }
        let version = rawVersion.intValue
        guard version >= 1 else { throw HaloRefusal.badVersion }
        guard authors.contains(author) else { throw HaloRefusal.badAuthor }
        guard !slots.isEmpty, Set(slots).count == slots.count else { throw HaloRefusal.badSlots }
        if let slot = slots.first(where: { !slotNames.contains($0) }) { throw HaloRefusal.unknownSlot(slot) }
        if let read = reads.first(where: { !readNames.contains($0) }) { throw HaloRefusal.unknownRead(read) }
        guard Set(reads).count == reads.count else { throw HaloRefusal.badReads }
        guard !rawNetwork.boolValue else { throw HaloRefusal.network }
        guard author == "alex" else { throw HaloRefusal.notAlex }
        if let read = reads.first { throw HaloRefusal.readsNotYet(read) }
        return HaloManifest(id: id, name: name, version: version, author: author, slots: slots, reads: reads, network: false)
    }

    public static func board(html: String, css: String, javascript: String) throws {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HaloRefusal.boardInvalid }
        guard html.utf8.count + css.utf8.count + javascript.utf8.count <= boardLimit else { throw HaloRefusal.boardTooBig }
        guard parses(javascript) else { throw HaloRefusal.boardInvalid }
    }

    public static func parses(_ javascript: String) -> Bool {
        guard let context = JSGlobalContextCreate(nil) else { return false }
        defer { JSGlobalContextRelease(context) }
        let units = Array(javascript.utf16)
        guard let script = units.withUnsafeBufferPointer({ JSStringCreateWithCharacters($0.baseAddress, $0.count) }) else { return false }
        defer { JSStringRelease(script) }
        return JSCheckScriptSyntax(context, script, nil, 1, nil)
    }

    static func unfenced(_ text: String) -> String {
        guard text.hasPrefix("```"), text.hasSuffix("```"), text.count > 6, let newline = text.firstIndex(of: "\n") else { return text }
        let opener = text[text.index(text.startIndex, offsetBy: 3)..<newline].trimmingCharacters(in: .whitespaces)
        guard opener.isEmpty || opener == "json" else { return text }
        let inner = text[text.index(after: newline)..<text.index(text.endIndex, offsetBy: -3)]
        guard !inner.contains("```") else { return text }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }
}

enum JSONKeys {
    static func hasDuplicate(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        var index = 0
        var stack: [(object: Bool, keys: Set<String>, expectsKey: Bool)] = []
        while index < scalars.count {
            let scalar = scalars[index]
            switch scalar {
            case "{": stack.append((true, [], true)); index += 1
            case "[": stack.append((false, [], false)); index += 1
            case "}", "]": stack.removeLast(); index += 1
            case ",": if let top = stack.last, top.object { stack[stack.count - 1].expectsKey = true }; index += 1
            case "\"":
                guard let (string, next) = readString(scalars, from: index) else { return true }
                index = next
                if let top = stack.last, top.object, top.expectsKey {
                    if top.keys.contains(string) { return true }
                    stack[stack.count - 1].keys.insert(string)
                    stack[stack.count - 1].expectsKey = false
                }
            default: index += 1
            }
        }
        return false
    }

    private static func readString(_ scalars: [Unicode.Scalar], from start: Int) -> (String, Int)? {
        var index = start + 1
        var raw = "\""
        while index < scalars.count {
            let scalar = scalars[index]
            raw.unicodeScalars.append(scalar)
            if scalar == "\\" {
                index += 1
                guard index < scalars.count else { return nil }
                raw.unicodeScalars.append(scalars[index])
            } else if scalar == "\"" {
                guard let decoded = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) as? String else { return nil }
                return (decoded, index + 1)
            }
            index += 1
        }
        return nil
    }
}
