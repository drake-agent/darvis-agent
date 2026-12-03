import Foundation
import DarvisCore

extension SelfTest {
    static func traceTimelineCheck() throws {
        let trace = UUID(), approval = UUID(), start = Date(timeIntervalSince1970: 1_800_000_000)
        var seq = 0
        func line(_ at: TimeInterval, _ kind: TraceEvent.Kind, source: String = "codex", name: String? = nil, status: String? = nil,
                  approval: UUID? = nil, ok: Bool? = nil) -> TraceEvent {
            seq += 1
            return TraceEvent(seq: seq, time: start.addingTimeInterval(at), trace: trace, kind: kind, source: source, status: status,
                              approval: approval, name: name, ok: ok)
        }
        let events = [line(0, .acceptPersisted, source: "host"), line(0.1, .acceptAck, source: "host"),
                      line(2, .wireOut, name: "turn/start"), line(2.5, .wireIn),
                      line(9, .toolCall, name: "pytest"), line(26, .toolResult, ok: false),
                      line(59, .approvalAwait, source: "host", approval: approval), line(80, .approvalClaim, source: "host", approval: approval),
                      line(111, .approvalDispatch, source: "host", approval: approval),
                      line(122, .toolCall, name: "pytest"), line(163, .toolCall, name: "swift build"),
                      line(184, .status, source: "host", status: "completed")]
        let timeline = TraceTimeline(events)
        try require(timeline.lines == 12 && timeline.duration == 184, "the clock runs from the first line to the last")
        let tools = timeline.spans.filter { $0.lane == .tool }
        try require(tools.count == 3 && tools[0].start == 9 && tools[0].end == 26 && tools[0].failed && !tools[0].open,
                    "a tool call and its result make one failed bar")
        try require(tools[1].open && tools[1].end == 184 && tools[2].open, "calls without a result stay open to the end")
        let approvals = timeline.spans.filter { $0.lane == .approval }
        try require(approvals.count == 1 && approvals[0].start == 59 && approvals[0].end == 111 && approvals[0].detail.hasPrefix("7→9"),
                    "an approval runs from shown to dispatched")
        try require(timeline.spans.filter { $0.lane == .wire }.map(\.title) == ["→ turn/start"], "only named wire lines are points")
        try require(timeline.spans.contains { $0.lane == .status && $0.title == "completed" }, "the final status is a point")
        try require(TraceTimeline.clock(184) == "3:04", "clock reads minutes and seconds")
        let relaunched = events + [TraceEvent(seq: 1, time: start.addingTimeInterval(200), trace: trace, kind: .status, source: "host", status: "unknown")]
        let afterRelaunch = TraceTimeline(relaunched)
        try require(afterRelaunch.duration == 200 && Set(afterRelaunch.spans.map(\.id)).count == afterRelaunch.spans.count,
                    "a relaunch's restarted seq keeps the clock and the ids")
        let mixed = TraceTimeline([line(0, .toolCall, source: "luna", name: "read_page"), line(1, .toolCall, source: "luna", name: "web_search"),
                                   line(3, .toolResult, source: "luna", name: "web_search", ok: true),
                                   line(9, .toolResult, source: "luna", name: "read_page", ok: false)])
        let mixedTools = mixed.spans.filter { $0.lane == .tool }
        try require(mixedTools.count == 2 && mixedTools.first { $0.title == "read_page" }?.end == 9
                    && mixedTools.first { $0.title == "read_page" }?.failed == true && mixedTools.first { $0.title == "web_search" }?.end == 3,
                    "concurrent calls of different tools pair by name")
        let same = TraceTimeline([line(0, .toolCall, source: "luna", name: "web_search"), line(1, .toolCall, source: "luna", name: "web_search"),
                                  line(3, .toolResult, source: "luna", name: "web_search", ok: true),
                                  line(9, .toolResult, source: "luna", name: "web_search", ok: true)]).spans.filter { $0.lane == .tool }
        try require(same.count == 2 && same.allSatisfy { $0.detail.contains("짝이 확실하지 않아요") },
                    "both overlapping calls of one tool say their pairing is uncertain")
        try require(TraceTimeline([]).spans.isEmpty, "an empty trace draws nothing")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-timeline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let recorder = TraceRecorder()
        recorder.configure(directory: directory, enabled: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let other = TraceEvent(seq: 99, time: start, trace: UUID(), kind: .status, source: "host", status: "failed")
        let body = try (events + [other]).map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
        try Data(body.utf8).write(to: recorder.file(for: trace))
        let loaded = TraceTimeline.load(task: trace, recorder: recorder)
        try require(loaded?.lines == 12, "a file is read for its own task's lines only")
        try require(TraceTimeline.load(task: UUID(), recorder: recorder) == nil, "no file, no timeline")
        print("DARVIS_TRACE_TIMELINE_OK")
    }
}
