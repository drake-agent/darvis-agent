import Foundation
import DarvisCore

public struct OneMemoryPageResult: Sendable {
    public enum Kind: Sendable, Equatable {
        case saved
        case refused
        case notSaved
        case unconfirmed
        case reopened
    }
    public let kind: Kind
    public let line: String
    public let saved: LivePageSaved?
    public let page: LivePage?
    public var isRefused: Bool { kind == .refused }

    static func refused(_ line: String) -> OneMemoryPageResult { .init(kind: .refused, line: line, saved: nil, page: nil) }
}

public struct OneMemoryPages: Sendable {
    public static let writer = "agent:darvis@studio"
    public static let doc = "darvis-memory"
    public static let scope = "project:darvis"
    public static let keysDir = "$HOME/.one-keys"
    public static let recordPrefix = "live-page-"
    public static let tag = "live-page"

    public let sshHost: String
    public let local: Bool
    public let server: String
    public let root: String
    public let keysDir: String?
    public let writer: String
    public let doc: String
    public let timeout: TimeInterval
    private let run: ChildProcess.Run
    private let log: ProcessLog?

    public init(sshHost: String = MachineRegistry.host(for: .localModel), local: Bool = false, server: String = OneMemorySearch.remoteServer, root: String = "$HOME/.one",
                keysDir: String? = OneMemoryPages.keysDir, writer: String = OneMemoryPages.writer, doc: String = OneMemoryPages.doc,
                timeout: TimeInterval = 60, log: ProcessLog? = nil, run: ChildProcess.Run? = nil) {
        self.sshHost = sshHost; self.local = local; self.server = server; self.root = root; self.keysDir = keysDir
        self.writer = writer; self.doc = doc; self.timeout = timeout; self.log = log
        self.run = run ?? { command, timeout in await ChildProcess.executeEstate(command, timeout: timeout) }
    }

    public var remoteCommand: String {
        "exec env ONE_WRITER=\(writer) ONE_ROOT=\(root) " + (keysDir.map { "ONE_KEYS_DIR=\($0) " } ?? "") + server
    }

    public static func commandAllowed(_ command: String) -> Bool {
        command.hasPrefix("exec env ONE_WRITER=\(writer) ") && command.contains(" ONE_KEYS_DIR=")
    }

    public func save(_ page: LivePage, last: LivePageSaved?, source: String? = nil, mayWrite: @Sendable () -> Bool = { true }) async -> OneMemoryPageResult {
        guard DarvisProfile.allowsEstate("one-memory page save") else { return .refused("이 Darvis에서는 one-memory에 저장하지 않아요.") }
        guard writer == Self.writer else { return .refused("저장 서명자가 agent:darvis@studio가 아니라서 저장하지 않았어요.") }
        guard Self.commandAllowed(remoteCommand) else { return .refused("쓰기 명령에 ONE_KEYS_DIR가 없어 저장하지 않았어요.") }
        guard doc == Self.doc else { return .refused("Darvis 페이지는 darvis-memory에만 저장해요 (\(doc)는 안 돼요).") }
        guard LivePage.validID(page.id) else { return .refused("페이지 id가 올바르지 않아 저장하지 않았어요.") }
        let personal = page.personalParts
        guard personal.isEmpty else {
            return .refused("개인 기억(eve)에서 온 부분이 있어 저장하지 않았어요: \(personal.prefix(5).joined(separator: ", "))")
        }
        let clean = page.scrubbed(SecretText.scrub)
        let body = Self.bodyLines(clean.markdown)
        guard body.joined(separator: "\n").count <= LivePage.maxMarkdownCharacters else {
            return .refused("페이지 글이 16,000자를 넘어 저장하지 않았어요. 줄인 뒤 다시 저장해 주세요.")
        }
        let json = clean.snapshotJSON
        guard !json.isEmpty, json.count <= LivePage.maxPageBytes else { return .refused("페이지가 64KB를 넘어 저장하지 않았어요.") }
        let hash = LivePage.hash(json)
        let record = Self.recordPrefix + page.id
        let source = source ?? "darvis://live-page/\(page.id)"
        var fields: [[String: Any]] = [["key": "page-kind", "value": clean.kind.word], ["key": "saved-hash", "value": hash],
                                       ["key": "body", "block": body], ["key": "page-json", "block": [String(decoding: json, as: UTF8.self)]]]
        if let card = clean.kind.cardID { fields.insert(["key": "card-id", "value": card], at: 1) }
        let title = Self.oneLine(clean.title)
        for attempt in 0..<2 {
            guard case .ok(let state) = await call("state", ["doc": doc]) else { return .refused("one-memory 문서를 읽지 못해 저장하지 않았어요.") }
            guard Self.sharedProjectDarvis(state) else { return .refused("저장할 문서가 shared project:darvis가 아니라서 저장하지 않았어요.") }
            guard var base = state["base"] as? String else { return .refused("one-memory 답에 base가 없어 저장하지 않았어요.") }
            var existing: [String: String]?
            switch await call("get", ["target": doc, "id": record]) {
            case .ok(let got):
                guard Self.sharedProjectDarvis(got), let text = got["text"] as? String else { return .refused("기록이 shared project:darvis가 아니라서 저장하지 않았어요.") }
                existing = Self.fields(text)
                if let read = got["base"] as? String { base = read }
            case .error("E_NOT_FOUND", _): existing = nil
            default: return .refused("one-memory 기록을 읽지 못해 저장하지 않았어요.")
            }
            if let existing {
                guard let last else { return .refused("one-memory에 이 페이지의 기록이 이미 있어요. 먼저 \"다시 열어\"로 연 뒤 저장해 주세요.") }
                guard existing["saved-hash"] == last.hash, Self.intact(existing) else {
                    return .refused("one-memory의 이 페이지를 다른 곳에서 바꿨어요. 먼저 \"다시 열어\"로 연 뒤 저장해 주세요.")
                }
            } else if last != nil {
                return .refused("one-memory에서 이 페이지 기록을 찾지 못했어요. 저장하지 않았어요.")
            }
            guard mayWrite() else { return .refused("개인 기억(eve)에서 온 부분이 있을 수 있어 저장하지 않았어요.") }
            let reply: Reply
            if existing == nil {
                reply = await call("create", ["doc": doc, "base": base, "writer": writer, "type": "knowledge", "id": record, "title": title,
                                              "source": [source], "fields": [["key": "tags", "value": Self.tag]] + fields])
            } else {
                reply = await call("patch", ["doc": doc, "base": base, "writer": writer, "id": record, "set": [["key": "title", "value": title]] + fields])
            }
            switch reply {
            case .ok(let done) where done["ok"] as? Bool == true:
                guard (done["writer"] as? String).map({ $0 == writer }) ?? true else { return await confirm(record: record, hash: hash) }
                log?.append("live page saved \(record)")
                return .init(kind: .saved, line: "one-memory(darvis-memory)에 저장했어요.", saved: .init(doc: doc, record: record, hash: hash, at: Date()), page: nil)
            case .error("E_STALE", _) where attempt == 0:
                continue
            case .error(let code, let message):
                log?.append("live page save refused \(code)")
                return .refused("one-memory가 저장을 받지 않았어요 (\(code)): \(String(message.prefix(200)))")
            default:
                return await confirm(record: record, hash: hash)
            }
        }
        return .refused("one-memory 문서가 그새 또 바뀌어 저장하지 않았어요 (E_STALE 두 번).")
    }

    private func confirm(record: String, hash: String) async -> OneMemoryPageResult {
        switch await call("get", ["target": doc, "id": record]) {
        case .ok(let got):
            if Self.sharedProjectDarvis(got), let text = got["text"] as? String, Self.fields(text)["saved-hash"] == hash {
                return .init(kind: .saved, line: "one-memory(darvis-memory)에 저장했어요 (확인 읽기로 확인).",
                             saved: .init(doc: doc, record: record, hash: hash, at: Date()), page: nil)
            }
            return .init(kind: .notSaved, line: "저장 답을 받지 못했고, one-memory에 이 내용이 없어요. 저장되지 않았어요.", saved: nil, page: nil)
        case .error("E_NOT_FOUND", _):
            return .init(kind: .notSaved, line: "저장 답을 받지 못했고, one-memory에 기록이 없어요. 저장되지 않았어요.", saved: nil, page: nil)
        default:
            return .init(kind: .unconfirmed, line: "저장 여부 확인 안 됨", saved: nil, page: nil)
        }
    }

    public func reopen(record: String) async -> OneMemoryPageResult {
        guard DarvisProfile.allowsEstate("one-memory page reopen") else { return .refused("이 Darvis에서는 one-memory 페이지를 열지 않아요.") }
        guard record.hasPrefix(Self.recordPrefix), LivePage.validID(String(record.dropFirst(Self.recordPrefix.count))) else {
            return .refused("live-page-로 시작하는 기록만 다시 열 수 있어요.")
        }
        guard case .ok(let got) = await call("get", ["target": doc, "id": record]) else { return .refused("one-memory에서 그 페이지를 읽지 못했어요.") }
        guard Self.sharedProjectDarvis(got), (got["doc"] as? String).map({ $0 == doc }) ?? true, let text = got["text"] as? String else {
            return .refused("그 기록은 shared project:darvis가 아니라서 열지 않았어요.")
        }
        let fields = Self.fields(text)
        guard let json = fields["page-json"].map({ Data($0.utf8) }), let hash = fields["saved-hash"], LivePage.hash(json) == hash,
              var page = LivePage.fromSnapshot(json) else { return .refused("저장된 페이지가 saved-hash와 맞지 않아 열지 않았어요.") }
        guard Self.recordPrefix + page.id == record else { return .refused("저장된 페이지 id가 기록 id와 달라 열지 않았어요.") }
        if let card = page.kind.cardID, !LivePage.isDarvisCard(card) { return .refused(LivePageBoard.notDarvis(card)) }
        guard page.storedSize <= LivePage.maxPageBytes else { return .refused("저장된 페이지가 64KB를 넘어 열지 않았어요.") }
        page.saved = LivePageSaved(doc: doc, record: record, hash: hash, at: Date())
        return .init(kind: .reopened, line: "one-memory에서 페이지를 다시 열었어요.", saved: page.saved, page: page)
    }

    public func archive(record: String) async -> Bool {
        guard record.hasPrefix(Self.recordPrefix), Self.commandAllowed(remoteCommand), doc == Self.doc,
              case .ok(let state) = await call("state", ["doc": doc]), Self.sharedProjectDarvis(state), let base = state["base"] as? String,
              case .ok(let done) = await call("patch", ["doc": doc, "base": base, "writer": writer, "id": record, "archive": true]) else { return false }
        return done["ok"] as? Bool == true
    }

    package enum Reply { case ok([String: Any]), error(String, String), garbled }

    package func call(_ tool: String, _ arguments: [String: Any]) async -> Reply {
        guard Self.commandAllowed(remoteCommand) else { return .error("E_CLIENT", "write command without ONE_KEYS_DIR") }
        let input = OneMCP.requests(tool: tool, arguments: arguments)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        let command = local
            ? ChildProcess.Command(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", remoteCommand], environment: environment, input: input)
            : SSHCommand.command(host: sshHost, remote: [remoteCommand], connectTimeout: 4, environment: environment, input: input)
        let result = await run(command, timeout)
        return Self.reply(result.output)
    }

    static func reply(_ output: String) -> Reply {
        guard let object = OneMCP.answer(output) else { return .garbled }
        guard let result = object["result"] as? [String: Any], let content = result["structuredContent"] as? [String: Any] else { return .garbled }
        if let error = content["error"] as? [String: Any] {
            return .error(error["code"] as? String ?? "E_UNKNOWN", error["message"] as? String ?? "")
        }
        return result["isError"] as? Bool == true ? .error("E_UNKNOWN", "") : .ok(content)
    }

    static func sharedProjectDarvis(_ content: [String: Any]) -> Bool {
        content["scope"] as? String == scope && (content["space"] == nil || content["space"] as? String == "shared")
            && content["personal"] as? Bool != true
    }

    package static func fields(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var block: (key: String, lines: [String])?
        func close() { if let b = block { result[b.key] = b.lines.joined(separator: "\n") }; block = nil }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst() {
            let line = String(raw)
            if block != nil, line.hasPrefix("    ") || line.isEmpty { block!.lines.append(line.isEmpty ? "" : String(line.dropFirst(4))); continue }
            close()
            guard line.hasPrefix("  "), let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.index(line.startIndex, offsetBy: 2)..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value == "|" { block = (key, []) } else if result[key] == nil { result[key] = value }
        }
        close()
        return result
    }

    static func intact(_ fields: [String: String]) -> Bool {
        guard let json = fields["page-json"].map({ Data($0.utf8) }), LivePage.hash(json) == fields["saved-hash"],
              let page = LivePage.fromSnapshot(json) else { return false }
        func lines(_ s: String) -> [String] {
            var all = s.split(separator: "\n", omittingEmptySubsequences: false).map { String($0.reversed().drop { $0 == " " }.reversed()) }
            while all.last == "" { all.removeLast() }
            return all
        }
        return fields["title"]?.trimmingCharacters(in: .whitespaces) == oneLine(page.title).trimmingCharacters(in: .whitespaces)
            && lines(fields["body"] ?? "") == lines(bodyLines(page.markdown).joined(separator: "\n"))
    }

    static func bodyLines(_ markdown: String) -> [String] {
        let text = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\t", with: "    ")
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 == "\n" || !CharacterSet.controlCharacters.contains($0) }))
        var lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while lines.count > 1, lines.last?.trimmingCharacters(in: .whitespaces) == "" { lines.removeLast() }
        return lines
    }

    static func oneLine(_ s: String) -> String {
        let flat = bodyLines(s).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return flat.isEmpty ? "Darvis 페이지" : String(flat.prefix(200))
    }
}
