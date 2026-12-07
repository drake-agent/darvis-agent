import Foundation
import DarvisCore

#if os(macOS)
@MainActor
package struct LocalVoiceChain {
    package let cortex: CortexSpeechGenerator
    package let voice: CachingSpeechGenerator

    package static func make(prewarm: Bool) -> LocalVoiceChain {
        let cortex = CortexSpeechGenerator()
        let raw = FallbackSpeechGenerator(primary: cortex, fallback: MachineQwenGenerator(),
                                          primaryAvailable: { cortex.isAvailable })
        let voice = CachingSpeechGenerator(
            inner: raw,
            cache: .shared,
            voiceKey: { cortex.isAvailable ? cortex.voiceKey : "qwen" }
        )
        if prewarm, CortexConfig.isEnabled() {
            voice.prewarm(
                texts: Acknowledgement.prewarmCues,
                isBusy: { cortex.isGenerating },
                fetcher: { text in await cortex.fetchBackgroundPCM(text) }
            )
        }
        return LocalVoiceChain(cortex: cortex, voice: voice)
    }
}
#endif
