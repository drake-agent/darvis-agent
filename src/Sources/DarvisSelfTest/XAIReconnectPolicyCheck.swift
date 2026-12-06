import Foundation
import DarvisCore
import DarvisUI

#if os(macOS)
@MainActor func xaiReconnectPolicyCheck() async throws {
    func expect(_ ok: Bool, _ note: String) throws {
        guard ok else { throw DarvisError.transport("xai reconnect policy: " + note) }
        print("PASS: \(note)")
    }
    let chunk = { (value: Int) in Data(repeating: UInt8(value % 256), count: 4_800) }

    let low = XAIReconnectPolicy.jittered(XAIReconnectPolicy.baseWaits, unit: { 0 })
    let high = XAIReconnectPolicy.jittered(XAIReconnectPolicy.baseWaits, unit: { 1 })
    try expect(low == [.zero, .milliseconds(400), .milliseconds(800), .milliseconds(1600), .milliseconds(3200)]
               && high == [.zero, .milliseconds(600), .milliseconds(1200), .milliseconds(2400), .milliseconds(4800)],
               "reconnect waits: at once, then 0.5/1/2/4 s with ±20% jitter")

    var tracker = XAIUtteranceTracker()
    for value in 1...10 { tracker.uploaded(chunk(value)) }
    try expect(tracker.openUtterance.count == 10, "a reply created but never heard answers nothing: all 10 chunks go up again")
    tracker.answered()
    for value in 11...13 { tracker.uploaded(chunk(value)) }
    try expect(tracker.openUtterance == [chunk(11), chunk(12), chunk(13)], "after Grok's first sound only the newer words are open")

    var early = XAIUtteranceTracker()
    for value in 1...4 { early.uploaded(chunk(value)) }
    try expect(early.openUtterance.count == 4, "words sent before speech_started arrived are kept for the new session")

    var overlap = XAIUtteranceTracker()
    for value in 1...10 { overlap.uploaded(chunk(value)) }
    overlap.answered()
    overlap.speechStarted(audioStartMs: 800)
    try expect(overlap.openUtterance == (6...10).map(chunk), "speech that began before the answer point is kept from its start less the pad")

    var buffer = XAIReconnectBuffer()
    for index in 0..<120 { buffer.append(chunk(index), epoch: 1) }
    try expect(buffer.chunks.count == 100 && buffer.dropped == 20, "the reconnect buffer keeps the newest 10 s")
    var stale = XAIReconnectBuffer()
    stale.append(chunk(1), epoch: 1)
    stale.putBack(chunk(2), epoch: 1)
    try expect(stale.next(epoch: 2) == nil, "audio captured before a mute is never sent after it, put back or not")
    var order = XAIReconnectBuffer()
    order.append(chunk(3), epoch: 0)
    order.putBack(chunk(2), epoch: 0)
    order.prepend([chunk(1)], epoch: 0)
    try expect([order.next(epoch: 0), order.next(epoch: 0), order.next(epoch: 0)] == [chunk(1), chunk(2), chunk(3)],
               "unanswered words, then the failed chunk, then the newer audio")

    let turns = [XAIRealtimeTurn(.heard, "내일 날씨 알려줘"), XAIRealtimeTurn(.said, "내일은 맑아요."),
                 XAIRealtimeTurn(.note, "[Darvis 알림] 빌드 끝"), XAIRealtimeTurn(.heard, "그럼 우산은?")] // copy:fixture
    let items = XAIReconnectPolicy.replay(turns, resendingAudio: true)
    let texts = items.compactMap { (($0["item"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String }
    let roles = items.compactMap { ($0["item"] as? [String: Any])?["role"] as? String }
    try expect(texts == ["내일 날씨 알려줘", "내일은 맑아요.", "[Darvis 알림] 빌드 끝"] && roles == ["user", "assistant", "user"]
               && !items.contains { $0["type"] as? String != "conversation.item.create" },
               "history replays as conversation items, Grok's turns as assistant; the re-sent question's transcript is left out")
    let key = "sk-" + String(repeating: "a1B2", count: 12)
    let held = XAIReconnectPolicy.replay([XAIRealtimeTurn(.said, "키는 \(key) 예요")], resendingAudio: false)
    try expect(!XAIRealtimeAPI.frame(held[0]).contains(key), "a replayed turn holding a key goes as the held text")

    let amount = "금액은 199999999원이에요. 오늘 보내세요." // copy:fixture
    try expect(QwenSpeechOutput.unsaid(amount, spokenSeconds: 5)?.hasPrefix("금액은") == true,
               "5 s into a number-heavy sentence, the rest starts at that sentence")
    try expect(QwenSpeechOutput.unsaid(amount, spokenSeconds: 60) == nil, "a stream that broke after everything was said leaves nothing")
}
#endif
