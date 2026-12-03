import SwiftUI
import DarvisCore

public struct ThoughtTimedTranscript: View, Equatable {
    public static let scheme = "darvis-word"
    let record: ThoughtRecord
    let timeline: ThoughtTimeline
    let highlighted: Int?
    let ink: Color
    let accent: Color

    public init(record: ThoughtRecord, timeline: ThoughtTimeline, highlighted: Int?, ink: Color, accent: Color) {
        self.record = record; self.timeline = timeline; self.highlighted = highlighted; self.ink = ink; self.accent = accent
    }

    public static func == (lhs: ThoughtTimedTranscript, rhs: ThoughtTimedTranscript) -> Bool {
        lhs.highlighted == rhs.highlighted && lhs.record.id == rhs.record.id && lhs.content == rhs.content
            && lhs.ink == rhs.ink && lhs.accent == rhs.accent
    }

    var content: Content { Content(words: timeline.words, plain: record.segmentTexts, pieces: record.segments.count) }

    struct Content: Equatable {
        let words: [ThoughtTimeline.Word]
        let plain: [String?]
        let pieces: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pieces == rhs.pieces && same(lhs.words, rhs.words) { a, b in
                a.piece == b.piece && a.text.utf8.elementsEqual(b.text.utf8)
            } && same(lhs.plain, rhs.plain) { a, b in (a ?? "").utf8.elementsEqual((b ?? "").utf8) }
        }

        private static func same<T>(_ a: [T], _ b: [T], by equivalent: (T, T) -> Bool) -> Bool {
            guard a.count == b.count else { return false }
            return a.withUnsafeBufferPointer { lhs in
                b.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress || lhs.elementsEqual(rhs, by: equivalent) }
            }
        }
    }

    public static func index(of url: URL, in timeline: ThoughtTimeline) -> Int? {
        guard url.scheme == scheme, let index = Int(url.host() ?? ""), timeline.words.indices.contains(index) else { return nil }
        return index
    }

    public static func hasWords(_ record: ThoughtRecord) -> Bool {
        record.segmentWords?.contains(where: { !($0 ?? []).isEmpty }) == true
    }

    public var body: some View {
        TimedTranscriptTextView(transcript: self)
    }
}
