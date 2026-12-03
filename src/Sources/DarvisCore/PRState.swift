import Foundation

public struct PRCheck: Equatable, Sendable {
    public static let failedConclusions: Set<String> = ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "ERROR"]

    public let name: String
    public let conclusion: String?
    public let detailsURL: String?
    public var isFailed: Bool { conclusion.map(Self.failedConclusions.contains) ?? false }

    public init(name: String, conclusion: String?, detailsURL: String?) {
        self.name = name; self.conclusion = conclusion; self.detailsURL = detailsURL
    }
}

public struct PRComment: Equatable, Sendable {
    public let id: String
    public let author: String
    public let body: String
}

public struct PRState: Equatable, Sendable {
    public let number: Int
    public let url: String
    public let state: String
    public let author: String
    public let headRefName: String
    public let headRefOid: String
    public let checks: [PRCheck]
    public let comments: [PRComment]

    public var isOpen: Bool { state == "OPEN" }

    public static func parse(view: String, inline: String) -> PRState? {
        guard let object = json(view, opening: "{") as? [String: Any], let lines = json(inline, opening: "[") as? [Any],
              let number = object["number"] as? Int, let url = object["url"] as? String, let state = object["state"] as? String,
              let author = (object["author"] as? [String: Any])?["login"] as? String,
              let headRefName = object["headRefName"] as? String, let headRefOid = object["headRefOid"] as? String,
              let rollup = object["statusCheckRollup"] as? [Any] else { return nil }
        let checks = rollup.compactMap { item -> PRCheck? in
            guard let check = item as? [String: Any], let name = (check["name"] as? String) ?? (check["context"] as? String) else { return nil }
            let conclusion = [check["conclusion"], check["state"]].lazy.compactMap { $0 as? String }.first { !$0.isEmpty && $0 != "PENDING" && $0 != "EXPECTED" }
            let finished = check["__typename"] as? String == "StatusContext" || (check["status"] as? String ?? "COMPLETED") == "COMPLETED"
            return PRCheck(name: name, conclusion: finished ? conclusion : nil,
                           detailsURL: (check["detailsUrl"] as? String) ?? (check["targetUrl"] as? String))
        }
        func entries(_ list: Any?) -> [PRComment] {
            (list as? [Any] ?? []).compactMap { item in
                guard let entry = item as? [String: Any], let id = entry["id"] as? String,
                      let login = (entry["author"] as? [String: Any])?["login"] as? String else { return nil }
                return PRComment(id: id, author: login, body: entry["body"] as? String ?? "")
            }
        }
        let inlineComments = lines.compactMap { item -> PRComment? in
            guard let entry = item as? [String: Any], let id = entry["id"] as? Int,
                  let login = (entry["user"] as? [String: Any])?["login"] as? String else { return nil }
            return PRComment(id: "inline-\(id)", author: login, body: entry["body"] as? String ?? "")
        }
        return PRState(number: number, url: url, state: state, author: author, headRefName: headRefName, headRefOid: headRefOid,
                       checks: checks, comments: entries(object["comments"]) + entries(object["reviews"]) + inlineComments)
    }

    private static func json(_ text: String, opening: Character) -> Any? {
        guard let start = text.firstIndex(of: opening) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[start...].utf8))
    }
}
