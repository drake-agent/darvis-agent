import Foundation
import DarvisCore
import DarvisUI

@MainActor
func voiceRouteCheck() throws {
    typealias Row = (picked: String, cloud: Bool, cortex: Bool, guest: Bool, expected: ReplyVoiceSelection)
    let qwen = QwenSpeechOutput.voiceID, cloud = CloudVoice.voiceID, system = ReplyVoices.system
    let rows: [Row] = [
        (cloud, true, false, false, .cloud),
        (cloud, true, true, true, .cloud),
        (cloud, false, true, false, .none),
        (qwen, false, false, false, .qwen),
        (qwen, true, true, false, .qwen),
        (qwen, false, true, true, .none),
        (system, false, false, false, .system),
        (system, true, true, true, .system),
        ("", false, true, false, .qwen),
        ("", true, true, false, .qwen),
        ("", false, false, false, .none),
        ("", false, true, true, .none),
        ("com.apple.voice.premium.ko-KR.Yuna", false, true, false, .none),
        ("unknown", true, true, false, .none),
    ]
    var failure: String?
    for (index, row) in rows.enumerated() {
        let got = ReplyVoiceSelection.resolve(picked: row.picked, cloudAvailable: row.cloud, cortexEnabled: row.cortex, guest: row.guest)
        if got != row.expected, failure == nil { failure = "row \(index) \(row): got \(got)" }
    }
    try requireAll("voice-route: ReplyVoiceSelection.resolve table", rows.count, failure)

    let suite = "app.darvis.selftest.voice-route.\(UUID().uuidString)"
    guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
    defer { ScratchDefaults.discard(suite) }
    let guest = DarvisProfile.isGuest
    defaults.removeObject(forKey: ReplyVoices.key("ko-KR"))
    try require(!ReplyVoiceRouter.handles("안녕하세요", defaults: defaults) || CortexConfig.isEnabled(defaults),
                "voice-route: automatic Korean without Cortex stays on the Mac voice")
    defaults.set(system, forKey: ReplyVoices.key("ko-KR"))
    try require(!ReplyVoiceRouter.handles("안녕하세요", defaults: defaults), "voice-route: an explicit system pick stays on the Mac voice")
    defaults.set(qwen, forKey: ReplyVoices.key("ko-KR"))
    try require(ReplyVoiceRouter.handles("안녕하세요", defaults: defaults) == !guest, "voice-route: a Korean Qwen pick takes the local chain (not in a guest build)")
    print("PASS: voice-route")
}
