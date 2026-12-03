import Foundation
import DarvisCore

func aliasCorpusRun(_ path: String) throws {
    let text = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
    var seen = Set<String>()
    print(["phrase", "route", "agent", "app", "fast"].joined(separator: "\t"))
    for line in text.split(separator: "\n") where !line.hasPrefix("#") && !line.trimmingCharacters(in: .whitespaces).isEmpty {
        let phrase = String(line)
        guard seen.insert(phrase).inserted else { continue }
        print([phrase, finalRoute(phrase), agentResult(phrase), appResult(phrase), fastResult(phrase)].joined(separator: "\t"))
    }
}

private func finalRoute(_ text: String) -> String {
    switch RequestRoute.decide(text, among: Set(RequestRoute.Step.allCases)) {
    case .claimed(let step): "\(step)"
    case .failed(let step, let error): "\(step) failed: \(oneLine(error))"
    case nil: "none"
    }
}

private func agentResult(_ text: String) -> String {
    describe {
        try AgentCommand.parse(text).map {
            "\($0.kind.rawValue)\($0.isConversation ? " conversation" : " task")\($0.startsNewSession ? " new" : "")"
                + "\($0.mode.map { " \($0.rawValue)" } ?? ""): \($0.instruction)"
        }
    }
}

private func appResult(_ text: String) -> String {
    describe {
        if let app = try LaunchableApp.parse(text) { return "launch \(app.rawValue)" }
        return try AppControlCommand.parse(text).map {
            ["control", $0.operation.rawValue, $0.app?.rawValue, $0.payload].compactMap { $0 }.joined(separator: " ")
        }
    }
}

private func fastResult(_ text: String) -> String {
    switch FastIntent.decide(text) {
    case .match(let intent): "match \(intent.logName)"
    case .abstain(let reason): "abstain \(reason)"
    }
}

private func describe(_ parse: () throws -> String?) -> String {
    do { return try parse() ?? "none" }
    catch is RequestRoute.Unclaimed { return "none" }
    catch { return "failed: \(oneLine(error))" }
}

private func oneLine(_ error: any Error) -> String {
    error.localizedDescription.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
}
