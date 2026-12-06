import Foundation

public struct TraceTimeline: Sendable, Equatable {
    public enum Lane: String, CaseIterable, Sendable { case status = "상태", wire = "통신", tool = "도구", approval = "승인" }
    public struct Span: Sendable, Equatable, Identifiable {
        public var id: Int
        public var lane: Lane
        public var start: TimeInterval
        public var end: TimeInterval
        public var title: String
        public var detail: String
        public var failed: Bool
        public var open: Bool
    }
    public let duration: TimeInterval
    public let spans: [Span]
    public let lines: Int
    public let violations: [TraceCheck.Violation]

    public static let pointLimit = 200

    public init(_ events: [TraceEvent]) {
        let ordered = events
        lines = ordered.count
        violations = TraceCheck.check(ordered)
        guard let first = ordered.map(\.time).min() else { duration = 0; spans = []; return }
        let last = ordered.map(\.time).max() ?? first
        duration = max(0, last.timeIntervalSince(first))
        func at(_ event: TraceEvent) -> TimeInterval { max(0, event.time.timeIntervalSince(first)) }
        var spans: [Span] = []
        var openTools: [String: [(line: Int, event: TraceEvent)]] = [:]
        var overlapping: Set<Int> = []
        var openApprovals: [UUID: (line: Int, event: TraceEvent)] = [:]
        var points: [Lane: Int] = [:]
        func point(_ lane: Lane, _ line: Int, _ event: TraceEvent, _ title: String, failed: Bool = false) {
            guard points[lane, default: 0] < Self.pointLimit else { return }
            points[lane, default: 0] += 1
            let time = at(event)
            spans.append(Span(id: line, lane: lane, start: time, end: time, title: title,
                              detail: "\(line) \(event.kind.rawValue) · \(Self.clock(time))" + Self.note(event), failed: failed, open: false))
        }
        for (index, event) in ordered.enumerated() {
            let line = index + 1
            let toolKey = event.source + "\u{1F}" + (event.name ?? "")
            switch event.kind {
            case .toolCall:
                if let queue = openTools[toolKey], !queue.isEmpty { overlapping.formUnion(queue.map(\.line)); overlapping.insert(line) }
                openTools[toolKey, default: []].append((line, event))
            case .toolResult:
                let key = event.name != nil ? toolKey
                    : openTools.filter { $0.key.hasPrefix(event.source + "\u{1F}") && !$0.value.isEmpty }.min { $0.value[0].line < $1.value[0].line }?.key
                guard let key, var queue = openTools[key], !queue.isEmpty else { point(.tool, line, event, event.name ?? "결과"); continue }
                let call = queue.removeFirst(); openTools[key] = queue
                let ambiguous = overlapping.contains(call.line)
                var span = Self.pair(call.event, event, lines: (call.line, line), lane: .tool, title: call.event.name ?? "도구",
                                     start: at(call.event), end: at(event), failed: event.ok == false)
                if ambiguous { span.detail += "\n같은 도구가 동시에 돌아 짝이 확실하지 않아요" }
                spans.append(span)
            case .agentStep: point(.tool, line, event, event.name ?? "단계")
            case .approvalAwait:
                if let approval = event.approval { openApprovals[approval] = (line, event) } else { point(.approval, line, event, "승인 대기") }
            case .approvalDispatch, .approvalCleared, .approvalAuto:
                guard let approval = event.approval, let shown = openApprovals.removeValue(forKey: approval) else {
                    point(.approval, line, event, event.kind == .approvalAuto ? "자동 허용" : "승인"); continue
                }
                let title = event.kind == .approvalCleared ? "승인 닫힘" : event.kind == .approvalAuto ? "자동 허용" : "승인"
                spans.append(Self.pair(shown.event, event, lines: (shown.line, line), lane: .approval, title: title,
                                       start: at(shown.event), end: at(event), failed: false))
            case .approvalClaim, .approvalSent: continue
            case .wireOut, .wireIn:
                if let name = event.name { point(.wire, line, event, (event.kind == .wireOut ? "→ " : "← ") + name) }
            case .status: point(.status, line, event, event.status ?? "상태", failed: event.status == TaskStatus.failed.rawValue)
            case .acceptPersisted, .acceptAck, .generation, .cancel, .truncated:
                point(.status, line, event, event.kind.rawValue, failed: event.kind == .truncated)
            case .timerFired: point(.status, line, event, "타이머 · " + (event.name ?? ""))
            case .launch: point(.status, line, event, "시작 · " + (event.name ?? ""))
            case .steerClaim: point(.status, line, event, "한마디")
            case .inputAnswer: point(.status, line, event, "답변")
            }
        }
        let end = duration
        for call in openTools.values.flatMap({ $0 }) {
            var span = Self.pair(call.event, nil, lines: (call.line, nil), lane: .tool, title: call.event.name ?? "도구",
                                 start: at(call.event), end: end, failed: false)
            span.open = true
            spans.append(span)
        }
        for shown in openApprovals.values {
            var span = Self.pair(shown.event, nil, lines: (shown.line, nil), lane: .approval, title: "승인 대기",
                                 start: at(shown.event), end: end, failed: false)
            span.open = true
            spans.append(span)
        }
        self.spans = spans.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    public static func load(task: UUID, recorder: TraceRecorder = .shared) -> TraceTimeline? {
        let file = recorder.file(for: task)
        guard FileManager.default.fileExists(atPath: file.path), let read = try? TraceRecorder.read(file), !read.events.isEmpty else { return nil }
        return TraceTimeline(read.events.filter { $0.trace == task })
    }

    public static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded(.down))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    private static func pair(_ open: TraceEvent, _ close: TraceEvent?, lines numbers: (open: Int, close: Int?), lane: Lane, title: String,
                             start: TimeInterval, end: TimeInterval, failed: Bool) -> Span {
        let lines = "\(numbers.open)→" + (numbers.close.map(String.init) ?? "")
        let length = max(0, end - start)
        var detail = "\(lines) \(open.kind.rawValue) \(title) · \(clock(start))–\(close == nil ? "끝나지 않음" : clock(end)) · \(Int(length.rounded()))초"
        detail += note(open)
        if let close { detail += note(close) }
        return Span(id: numbers.open, lane: lane, start: start, end: max(start, end), title: title, detail: detail, failed: failed, open: false)
    }

    private static func note(_ event: TraceEvent) -> String {
        var parts: [String] = []
        if let status = event.status { parts.append("status=\(status)") }
        if let ok = event.ok { parts.append("ok=\(ok)") }
        if let approval = event.approval { parts.append("approval=" + approval.uuidString.prefix(8)) }
        if let text = event.text, !text.isEmpty { parts.append(String(text.prefix(160))) }
        return parts.isEmpty ? "" : "\n" + parts.joined(separator: " · ")
    }
}
