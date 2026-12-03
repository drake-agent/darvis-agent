import Foundation
import DarvisCore

public enum GitHubCLI {
    public static let readTimeout: TimeInterval = 20

    public static func read(repo: String, number: Int, gh: String, run: ChildProcess.Run) async -> PRState? {
        let view = await run(.init(executable: URL(fileURLWithPath: gh),
                                   arguments: ["pr", "view", String(number), "--repo", repo, "--json",
                                               "number,url,state,author,headRefName,headRefOid,statusCheckRollup"],
                                   environment: commandEnvironment(), input: Data()), readTimeout)
        guard view.status == 0, let state = PRState.parse(view: view.output, inline: "[]"), state.number == number else { return nil }
        return state
    }

    public static func command(_ gh: String, _ arguments: [String]) -> ChildProcess.Command {
        .init(executable: URL(fileURLWithPath: gh), arguments: arguments, environment: commandEnvironment(), input: Data())
    }

    public static func squashArguments(repo: String, number: Int, head: String) -> [String] {
        ["pr", "merge", String(number), "--repo", onGitHub(repo), "--squash", "--match-head-commit", head]
    }

    public static func rerunArguments(repo: String, run: Int) -> [String] {
        ["run", "rerun", String(run), "--failed", "--repo", onGitHub(repo)]
    }

    public static func apiArguments(_ path: String, accept: String? = nil) -> [String] {
        ["api", "--hostname", "github.com"] + (accept.map { ["-H", "Accept: \($0)"] } ?? []) + [path]
    }

    public static func onGitHub(_ repo: String) -> String { "github.com/\(repo)" }

    public static func locateGH(environment: [String: String] = ProcessInfo.processInfo.environment,
                                home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                                isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        let custom = environment["DARVIS_GH"].flatMap { $0.hasPrefix("/") ? $0 : nil }
        let local = home.hasPrefix("/") ? [home + "/.local/bin/gh"] : []
        return (["/opt/homebrew/bin/gh", "/usr/local/bin/gh"] + local + (custom.map { [$0] } ?? [])).first(where: isExecutable)
    }

    public static func commandEnvironment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "GH_CONFIG_DIR", "XDG_CONFIG_HOME"].contains($0.key) }
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        environment["NO_COLOR"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        return environment
    }
}
