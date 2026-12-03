import Foundation

public enum AmbientContextProtocol {
    public static func wellFormed(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { part in
            !part.isEmpty && part.utf8.count <= 6 && part.utf8.allSatisfy { (0x30...0x39).contains($0) } && (part == "0" || part.utf8.first != 0x30)
        }
    }

    public static let version = "0.2.4"
    public static let mcpRevision = "2026-07-28"
    public static let currentURI = "ambient://current"
    public static let folderComponents = ["AmbientContext", "providers"]

    public static func supports(_ other: String) -> Bool {
        guard wellFormed(other) else { return false }
        let mine = version.split(separator: "."), theirs = other.split(separator: ".")
        return mine[0] == "0" ? mine[0] == theirs[0] && mine[1] == theirs[1] : mine[0] == theirs[0]
    }
}

public struct AmbientDescriptor: Sendable, Equatable {
    public let protocolVersion: String
    public let appID: String
    public let appName: String
    public let pid: Int32
    public let instance: String
    public let endpoint: URL
    public let token: String
    public let forAppID: String?
    public let forPID: Int32?

    public init(protocolVersion: String, appID: String, appName: String, pid: Int32, instance: String, endpoint: URL, token: String,
                forAppID: String? = nil, forPID: Int32? = nil) {
        self.protocolVersion = protocolVersion; self.appID = appID; self.appName = appName; self.pid = pid
        self.instance = instance; self.endpoint = endpoint; self.token = token; self.forAppID = forAppID; self.forPID = forPID
    }

    public static func parse(_ data: Data) -> AmbientDescriptor? {
        guard data.count <= 16_384, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["protocol"] as? String, let app = object["app"] as? [String: Any],
              let appID = app["id"] as? String, !appID.isEmpty, let pid = processID(object["pid"]),
              let instance = object["instance"] as? String, !instance.isEmpty,
              let endpointText = object["endpoint"] as? String, let endpoint = URL(string: endpointText), isLoopback(endpoint),
              let token = object["token"] as? String, !token.isEmpty, token.count <= 1_024 else { return nil }
        var forID: String?, forPID: Int32?
        if let helper = object["for"] {
            guard let helper = helper as? [String: Any], let id = helper["id"] as? String, !id.isEmpty,
                  let target = processID(helper["pid"]) else { return nil }
            forID = id; forPID = target
        }
        return AmbientDescriptor(protocolVersion: version, appID: appID, appName: app["name"] as? String ?? appID, pid: pid,
                                 instance: instance, endpoint: endpoint, token: token, forAppID: forID, forPID: forPID)
    }

    static func processID(_ value: Any?) -> Int32? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let whole = number.int64Value
        guard Double(whole) == number.doubleValue, whole >= 1, whole <= Int64(Int32.max) else { return nil }
        return Int32(whole)
    }

    public static func isLoopback(_ url: URL) -> Bool {
        url.scheme == "http" && url.host == "127.0.0.1" && url.port.map { $0 > 0 && $0 < 65_536 } == true
            && url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
    }

    public func answers(forBundleID bundleID: String, pid frontPID: Int32) -> Bool {
        guard AmbientContextProtocol.supports(protocolVersion) else { return false }
        if let forAppID, let forPID {
            return forAppID == bundleID && forPID == frontPID && pid != frontPID
        }
        return appID == bundleID && pid == frontPID
    }

    public var listenerPID: Int32 { pid }
}

public struct AmbientElement: Sendable, Equatable {
    public static let roles: Set<String> = ["Application", "Window", "Group", "List", "Table", "Row", "Cell", "Text", "Heading",
                                            "Link", "Image", "Page", "Document"]
    public let id: String
    public let role: String
    public let subrole: String?
    public let title: String?
    public let url: String?
    public let text: String?
    public let selected: Bool
    public let focused: Bool
    public let children: [AmbientElement]

    public init(id: String, role: String, subrole: String? = nil, title: String? = nil, url: String? = nil, text: String? = nil,
                selected: Bool = false, focused: Bool = false, children: [AmbientElement] = []) {
        self.id = id; self.role = role; self.subrole = subrole; self.title = title; self.url = url; self.text = text
        self.selected = selected; self.focused = focused; self.children = children
    }

    public static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }

    static func parse(_ value: Any, depth: Int, budget: inout ParseBudget) -> AmbientElement? {
        guard depth <= ParseBudget.maxDepth, budget.nodes > 0, let object = value as? [String: Any],
              let id = object["id"] as? String, validID(id), let rawRole = object["role"] as? String else { return nil }
        budget.nodes -= 1
        let role = roles.contains(rawRole) ? rawRole : "Group"
        let blocks = (object["content"] as? [Any] ?? []).prefix(16).compactMap { block -> String? in
            guard let block = block as? [String: Any], block["type"] as? String == "text" else { return nil }
            return (block["text"] as? String).map { String($0.prefix(ParseBudget.maxText)) }
        }
        let text = blocks.isEmpty ? nil : String(blocks.joined(separator: "\n").prefix(ParseBudget.maxText))
        var children: [AmbientElement] = []
        for child in (object["children"] as? [Any] ?? []) {
            guard budget.nodes > 0 else { break }
            if let element = parse(child, depth: depth + 1, budget: &budget) { children.append(element) }
        }
        return AmbientElement(id: id, role: role, subrole: (object["subrole"] as? String).map { String($0.prefix(64)) },
                              title: (object["title"] as? String).map { String($0.prefix(512)) },
                              url: (object["url"] as? String).map { String($0.prefix(2_048)) }, text: text,
                              selected: object["selected"] as? Bool == true, focused: object["focused"] as? Bool == true,
                              children: children)
    }
}

struct ParseBudget {
    static let maxDepth = 64, maxText = 20_000
    var nodes = 4_000
}

public struct AmbientAnswer: Sendable, Equatable {
    public let protocolVersion: String
    public let instance: String
    public let root: AmbientElement
    public let displayTitle: String?
    public let displayDetail: String?
    public let sensitive: Bool

    public init(protocolVersion: String, instance: String, root: AmbientElement, displayTitle: String? = nil,
                displayDetail: String? = nil, sensitive: Bool = false) {
        self.protocolVersion = protocolVersion; self.instance = instance; self.root = root
        self.displayTitle = displayTitle; self.displayDetail = displayDetail; self.sensitive = sensitive
    }

    public static func parse(_ data: Data) -> AmbientAnswer? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["protocol"] as? String, let instance = object["instance"] as? String, !instance.isEmpty,
              let rootValue = object["root"] else { return nil }
        var budget = ParseBudget()
        guard let root = AmbientElement.parse(rootValue, depth: 0, budget: &budget), root.role == "Application" else { return nil }
        if let mark = object["sensitive"], (mark as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() }) ?? true { return nil }
        let display = object["display"] as? [String: Any]
        return AmbientAnswer(protocolVersion: version, instance: instance, root: root,
                             displayTitle: (display?["title"] as? String).map { String($0.prefix(80)) },
                             displayDetail: (display?["detail"] as? String).map { String($0.prefix(80)) },
                             sensitive: object["sensitive"] as? Bool == true)
    }

    public static let requestID: Int64 = 1

    public static func parseReadResult(_ data: Data) -> AmbientAnswer? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["error"] == nil,
              object["jsonrpc"] as? String == "2.0", (object["id"] as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.int64Value == requestID && $0.doubleValue == Double(requestID) }) == true,
              let result = object["result"] as? [String: Any], let contents = result["contents"] as? [Any],
              let first = contents.first as? [String: Any], first["uri"] as? String == AmbientContextProtocol.currentURI,
              let text = first["text"] as? String else { return nil }
        return parse(Data(text.utf8))
    }

    public var focusPath: [AmbientElement] {
        var path: [AmbientElement] = [], level = root.children
        while let next = level.first(where: \.focused) { path.append(next); level = next.children }
        return path
    }

    public func selected(limit: Int) -> [AmbientElement] {
        var found: [AmbientElement] = [], stack: [AmbientElement] = [root]
        while let element = stack.popLast(), found.count < limit {
            if element.selected { found.append(element) }
            stack.append(contentsOf: element.children.reversed())
        }
        return found
    }
}

public struct AmbientRead: Sendable, Equatable {
    public let answer: AmbientAnswer
    public let secondHand: Bool
    public init(answer: AmbientAnswer, secondHand: Bool) { self.answer = answer; self.secondHand = secondHand }
}

public struct AmbientSummary: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let id: String
        public let role: String
        public let subrole: String?
        public let title: String?
        public let text: String?
        public let url: String?
        public init(id: String, role: String, subrole: String? = nil, title: String? = nil, text: String? = nil, url: String? = nil) {
            self.id = id; self.role = role; self.subrole = subrole; self.title = title; self.text = text; self.url = url
        }
        var payload: [String: Any] {
            var result: [String: Any] = ["id": id, "role": role]
            if let subrole { result["subrole"] = subrole }
            if let title { result["title"] = title }
            if let text { result["text"] = text }
            if let url { result["url"] = url }
            return result
        }
    }

    public let appName: String
    public let instance: String
    public let display: String?
    public let focusPath: [Item]
    public let selected: [Item]
    public let secondHand: Bool

    public init(appName: String, instance: String, display: String?, focusPath: [Item], selected: [Item], secondHand: Bool = false) {
        self.appName = appName; self.instance = instance; self.display = display
        self.focusPath = focusPath; self.selected = selected; self.secondHand = secondHand
    }

    public static let focusLimit = 8, selectedLimit = 12

    public static func from(_ answer: AmbientAnswer, appName: String, secondHand: Bool,
                            clean: (String?, Int) -> String?) -> AmbientSummary {
        func item(_ element: AmbientElement, textLimit: Int) -> Item? {
            guard clean(element.id, 128) == element.id else { return nil }
            return Item(id: element.id, role: element.role, subrole: clean(element.subrole, 64), title: clean(element.title, 200),
                 text: clean(element.text, textLimit), url: clean(element.url, 500))
        }
        let display = [answer.displayTitle, answer.displayDetail].compactMap { clean($0, 80) }.joined(separator: " · ")
        var path: [Item] = []
        for element in answer.focusPath.prefix(focusLimit) {
            guard let next = item(element, textLimit: 300) else { break }
            path.append(next)
        }
        return AmbientSummary(appName: appName, instance: answer.instance, display: display.isEmpty ? nil : display,
                              focusPath: path,
                              selected: answer.selected(limit: selectedLimit).compactMap { item($0, textLimit: 1_000) },
                              secondHand: secondHand)
    }

    public var isEmpty: Bool { display == nil && focusPath.isEmpty && selected.isEmpty }

    public var payload: [String: Any] {
        var result: [String: Any] = ["app": appName]
        if let display { result["display"] = display }
        if !focusPath.isEmpty { result["focusPath"] = focusPath.map(\.payload) }
        if !selected.isEmpty { result["selected"] = selected.map(\.payload) }
        if secondHand { result["via"] = "helper" }
        return result
    }

    public var plainLine: String {
        var parts: [String] = []
        if let display { parts.append("앱이 알려준 위치 \"\(display)\"") }
        let picked = selected.compactMap { $0.title ?? $0.text.map { String($0.prefix(120)) } }.prefix(3)
        if !picked.isEmpty { parts.append("앱에서 선택한 것 " + picked.map { "\"\($0)\"" }.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}
