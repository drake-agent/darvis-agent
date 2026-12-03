import Foundation
import DarvisCore

public struct MemoryProposal: Sendable, Equatable {
    public enum Kind: String, Sendable { case remember, forget }
    public let kind: Kind
    public let fact: ConversationMemory.Fact
    public init(kind: Kind, fact: ConversationMemory.Fact) { self.kind = kind; self.fact = fact }
}

public protocol MemoryProposing: Sendable {
    func propose(_ proposal: MemoryProposal) async
}

public struct EstateMemoryProposer: MemoryProposing {
    public static let agent = "darvis"
    public static let node = "darvis"
    public static let store = "personal"
    public static let importance = 5
    public static let privacy = "private"
    public static let provenance = "extracted"
    public static let epistemic = "self_report"
    public static let defaultClaimScript = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(EstateLiterals.workspaceFolder + "/wiki-tools/wiki-claim.sh")

    public let claimScript: URL?
    public let sshHost: String
    public let timeout: TimeInterval
    private let log: ProcessLog?
    private let run: ChildProcess.Run

    public init(claimScript: URL? = EstateMemoryProposer.defaultClaimScript, sshHost: String = EstateLiterals.eveHost, timeout: TimeInterval = 40,
                log: ProcessLog? = nil, run: ChildProcess.Run? = nil) {
        self.claimScript = claimScript
        self.sshHost = sshHost
        self.timeout = timeout
        self.log = log
        self.run = run ?? { command, timeout in await ChildProcess.executeEstate(command, timeout: timeout) }
    }

    public static func claimText(for proposal: MemoryProposal) -> String {
        switch proposal.kind {
        case .remember: return proposal.fact.text
        case .forget: return "[잊기 요청] " + proposal.fact.text
        }
    }

    public static func intent(for proposal: MemoryProposal) -> String {
        switch proposal.kind {
        case .remember:
            return "Alex가 Darvis 대화에서 '기억해'라고 말한 개인 사실(remember 도구). personal 정본 후보. Darvis 로컬 memory.json에도 저장됨."
        case .forget:
            return "Alex가 Darvis에게 이 기억을 잊으라고 했다(forget 도구). 정본에 같은 사실이 있으면 강등·SUPERSEDE 검토."
        }
    }

    public static func locator(for proposal: MemoryProposal) -> String { "darvis://memory/\(proposal.fact.id.uuidString.lowercased())" }

    public func command(for proposal: MemoryProposal) -> ChildProcess.Command {
        let claim = Self.claimText(for: proposal)
        let intent = Self.intent(for: proposal)
        let locator = Self.locator(for: proposal)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = AgentExecutables.childPath(guest: false)
        environment["WIKI_AGENT"] = Self.agent
        if let claimScript, FileManager.default.isExecutableFile(atPath: claimScript.path) {
            return ChildProcess.Command(executable: claimScript,
                                        arguments: [claim, String(Self.importance), Self.store, Self.privacy, Self.provenance, locator, "eve", intent, Self.epistemic],
                                        environment: environment, input: Data())
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let remote = (["$HOME/.wiki/bin/wiki-claim-append.sh"] + [Self.node, Self.agent, String(Self.importance), Self.provenance, locator, Self.store,
                                                                    Self.privacy, "eve", formatter.string(from: proposal.fact.createdAt), intent, Self.epistemic]
            .map(ShellCommand.quoted)).joined(separator: " ")
        return SSHCommand.command(host: sshHost, remote: [remote], connectTimeout: 8, environment: environment, input: Data(claim.utf8))
    }

    public func propose(_ proposal: MemoryProposal) async {
        let command = command(for: proposal)
        let run = self.run, log = self.log, timeout = self.timeout
        Task.detached(priority: .utility) {
            let result = await run(command, timeout)
            let summary = result.output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            log?.append("\(proposal.kind.rawValue) \(proposal.fact.id.uuidString.lowercased()) via \(command.executable.lastPathComponent) rc=\(result.status) \(String(summary.prefix(200)))")
        }
    }
}
