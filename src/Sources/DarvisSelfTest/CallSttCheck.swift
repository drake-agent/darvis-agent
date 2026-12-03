import Foundation
import DarvisCore
import DarvisHost

func callSttCheck() async throws {
    try require(VoiceActivityDetector.Config.call.endSilence == 0.40, "call end silence is 0.40 s so a line can fit the 2 s desk")
    try require(VoiceActivityDetector.Config().endSilence == 0.8, "hands-free outside a call keeps the 0.8 s end silence")
    try require(CallJobPool.whisperAllowance == 1.6, "whisper keeps 1.6 s inside the 2 s desk")
    try require(CallFrontDesk.deadline == .seconds(2), "the front desk still answers inside 2 s")
}
