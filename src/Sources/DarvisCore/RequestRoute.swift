import Foundation

public enum RequestRoute {
    public enum Step: CaseIterable, Sendable {
        case workPlan
        case textOnly
        case launchableApp
        case agentApp
        case agent
        case appControl
        case calculation
        case mission
        case research
        case chromeTab
        case webRead
        case browser
        case coding
        case fastIntent
    }

    public static func first(_ text: String, among steps: Set<Step>) -> Step? {
        order(for: text).first { steps.contains($0) && claims($0, text) }
    }

    static func order(for text: String) -> [Step] {
        guard namesCodingWorker(text) else { return Step.allCases }
        let first: [Step] = [.agent, .coding]
        return first + Step.allCases.filter { !first.contains($0) }
    }

    private static let namedWorkerRegex: NSRegularExpression = {
        let names = (AgentCommand.claudeNames + AgentCommand.codexNames)
            .sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        let pattern = #"^\s*(?:(?:ask|tell)\s+)?(?:"# + names + #")(?:\s*(?:코드|code))?\s*(?:(?:으로|로|한테|에게)(?=\s|$)|[:：]|\s+코딩\s*작업)"#
        return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }()
    private static let bareWorkerRegex = try! NSRegularExpression(pattern: #"^\s*코딩\s*작업\s*(?:으로|로)(?=\s|$)"#, options: .caseInsensitive)

    public static func namesCodingWorker(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return namedWorkerRegex.firstMatch(in: text, range: range) != nil
            || bareWorkerRegex.firstMatch(in: text, range: range) != nil
    }

    public enum Claim {
        case claimed(Step)
        case failed(Step, any Error)
    }

    public struct Unclaimed: LocalizedError {
        public let error: any Error
        public init(_ error: any Error) { self.error = error }
        public var errorDescription: String? { error.localizedDescription }
    }

    public static func decide(_ text: String, among steps: Set<Step>) -> Claim? {
        for step in order(for: text) where steps.contains(step) {
            do { if try parses(step, text) { return .claimed(step) } }
            catch is Unclaimed {}
            catch { return .failed(step, error) }
        }
        return nil
    }

    static func claims(_ step: Step, _ text: String) -> Bool {
        (try? parses(step, text)) ?? false
    }

    private static func parses(_ step: Step, _ text: String) throws -> Bool {
        switch step {
        case .workPlan: WorkPlanCommand.parse(text) != nil
        case .textOnly: CodingCommand.isTextOnlyRequest(text)
        case .launchableApp: try LaunchableApp.parse(text) != nil
        case .agentApp:
            if case .match(.newItem(let app, _)) = FastIntent.decide(text) { app.isAgentName } else { false }
        case .agent: try AgentCommand.parse(text) != nil
        case .appControl: try AppControlCommand.parse(text) != nil
        case .calculation: try CalculationCommand.parse(text) != nil
        case .mission: MissionCommand.parse(text) != nil
        case .research: try ResearchCommand.parse(text) != nil
        case .chromeTab: ChromeTabCommand.matches(text)
        case .webRead: try WebReadCommand.parse(text) != nil
        case .browser: try BrowserCommand.parse(text) != nil
        case .coding: CodingCommand.matches(text) && !CodingVariant.asksVersions(text)
        case .fastIntent: FastIntent.match(text) != nil
        }
    }
}
