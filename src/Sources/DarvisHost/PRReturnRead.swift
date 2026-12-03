import Foundation
import DarvisCore

extension AgentPRReturn {
    public static func refusal(_ events: [AgentPREvent]) -> String? {
        let pieces = events.flatMap { event -> [String] in
            switch event {
            case .checkFailed(let name, let conclusion, let runID, _): [name, conclusion, runID ?? ""]
            case .comment(let author, let body, _): [author, body]
            }
        }
        if pieces.contains(where: TerminalText.hasUnsafeCharacters) { return controlReason }
        if pieces.contains(where: SecretText.Strict.trips) { return secretReason }
        return nil
    }
}

@MainActor
public enum AgentPRWatch {
    public enum Read: Equatable, Sendable {
        case pr(PRState)
        case noPR
        case failed
    }

    public static let ghMissing = "gh 없음"
    public static let readFailed = "PR 확인 못 함"
    public static let tooMany = "PR 알림이 너무 많아요"
    public static let shared = "같은 브랜치의 에이전트가 둘이에요"

    public static let inlinePages = 100

    public static func read(repo: String, branch: String, gh: String, run: ChildProcess.Run,
                            proceed: @MainActor () -> Bool = { true }, pages: Int = inlinePages) async -> Read {
        await read(repo: repo, selector: branch, matches: { $0.headRefName == branch }, gh: gh, run: run, proceed: proceed, pages: pages)
    }

    public static func readWithComments(repo: String, number: Int, gh: String, run: ChildProcess.Run,
                                        proceed: @MainActor () -> Bool = { true }, pages: Int = inlinePages) async -> Read {
        await read(repo: repo, selector: String(number), matches: { $0.number == number }, gh: gh, run: run, proceed: proceed, pages: pages)
    }

    private static func read(repo: String, selector: String, matches: (PRState) -> Bool, gh: String, run: ChildProcess.Run,
                             proceed: @MainActor () -> Bool, pages: Int) async -> Read {
        func command(_ arguments: [String]) -> ChildProcess.Command {
            .init(executable: URL(fileURLWithPath: gh), arguments: arguments, environment: GitHubCLI.commandEnvironment(), input: Data())
        }
        let view = await run(command(["pr", "view", "--repo", repo, "--json",
                                      "number,url,state,author,headRefName,headRefOid,statusCheckRollup,reviews,comments", "--", selector]),
                             AgentPRReturn.readTimeout)
        guard view.status == 0 else { return view.output.contains("no pull requests found") ? .noPR : .failed }
        guard let summary = PRState.parse(view: view.output, inline: "[]") else { return .failed }
        guard matches(summary) else { return .noPR }
        guard summary.isOpen else { return .pr(summary) }
        var inline: [Any] = []
        var complete = false
        for page in 1...max(pages, 1) {
            guard proceed() else { return .failed }
            let path = "repos/\(repo)/pulls/\(summary.number)/comments?per_page=100" + (page > 1 ? "&page=\(page)" : "")
            let result = await run(command(["api", path]), AgentPRReturn.readTimeout)
            guard result.status == 0, let start = result.output.firstIndex(of: "["),
                  let items = try? JSONSerialization.jsonObject(with: Data(result.output[start...].utf8)) as? [Any] else { return .failed }
            inline += items
            if items.count < 100 { complete = true; break }
        }
        guard complete else { return .failed }
        guard let data = try? JSONSerialization.data(withJSONObject: inline),
              let state = PRState.parse(view: view.output, inline: String(decoding: data, as: UTF8.self)) else { return .failed }
        return .pr(state)
    }
}
