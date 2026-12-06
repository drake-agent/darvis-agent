import Foundation
import DarvisCore

package enum CodexReadGuard {
    package static let profile = "darvis"
    static let deniedHomePaths = ["~/.ssh", "~/.codex/auth.json", "~/.claude/.credentials.json", "~/.aws", "~/.gnupg",
                                  "~/.config/gh", "~/.config/gcloud", "~/.netrc", "~/.docker/config.json", "~/.kube",
                                  "~/Library/Keychains"]
    static let deniedInProject = ["**/.env", "**/.env.*", "**/.envrc"]

    static func arguments(project: URL, support: URL = DarvisProfile.supportDirectory,
                          environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let outside = (deniedHomePaths + [support.standardizedFileURL.path] + codexHomeLogins(project: project, environment: environment))
            .map { "\(toml($0))=\"deny\"" }
        let inside = deniedInProject.map { "\(toml($0))=\"deny\"" }
        let filesystem = (outside + ["\":workspace_roots\"={\(inside.joined(separator: ", "))}"]).joined(separator: ", ")
        return ["-c", "default_permissions=\(toml(profile))",
                "-c", "permissions.\(profile)={extends=\":read-only\", filesystem={\(filesystem)}}"]
    }

    static func codexHomeLogins(project: URL, environment: [String: String]) -> [String] {
        guard let value = environment["CODEX_HOME"], !value.isEmpty else { return [] }
        let home = URL(fileURLWithPath: value, isDirectory: true, relativeTo: project).standardizedFileURL
        return Array(Set([home.path, home.resolvingSymlinksInPath().path].map { $0 + "/auth.json" })).sorted()
    }

    static func confirmed(_ result: [String: Any]) -> Bool {
        if let sandbox = result["sandbox"] as? [String: Any], sandbox["type"] as? String != "readOnly" { return false }
        if result["sandbox"] != nil, !(result["sandbox"] is [String: Any]) { return false }
        if let active = result["activePermissionProfile"], (active as? [String: Any])?["id"] as? String != profile { return false }
        return true
    }

    package static func migrated(_ line: Any) -> Any {
        guard var object = line as? [String: Any], let method = object["method"] as? String,
              method == "thread/start" || method == "thread/resume", var params = object["params"] as? [String: Any],
              params["sandbox"] as? String == "read-only", params["environments"] == nil, params["permissions"] == nil else { return line }
        params.removeValue(forKey: "sandbox")
        params["permissions"] = profile
        object["params"] = params
        return object
    }

    static func toml(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
