import SwiftUI
import DarvisCore

extension RunningSessions {
    package static func openAsks(tasks: [TaskRecord]) -> [String] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var keys = Set<UUID>(), asks: [(at: Date, title: String)] = []
        for task in tasks.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard task.reviewOf == nil, task.traceOf == nil, !task.status.isTerminal, task.status != .cancelling else { continue }
            var root = task, seen: Set<UUID> = [task.id]
            while root.kind != .conversation, let parent = root.parentTaskID.flatMap({ byID[$0] }), parent.kind != .conversation,
                  seen.insert(parent.id).inserted { root = parent }
            let key = root.dispatchedBy ?? root.workPlanStep?.plan ?? root.id
            if keys.insert(key).inserted { asks.append((root.createdAt, root.title)) }
        }
        return asks.sorted { $0.at < $1.at }.map(\.title)
    }
}

struct OpenAsksCount: View {
    let titles: [String]

    var body: some View {
        if !titles.isEmpty {
            Text(verbatim: "남은 일 \(titles.count)")
                .darvisFont(.callout)
                .foregroundStyle(.white.opacity(0.45))
                .help(titles.joined(separator: "\n"))
                .accessibilityLabel("남은 일 \(titles.count): \(titles.joined(separator: ", "))")
        }
    }
}
