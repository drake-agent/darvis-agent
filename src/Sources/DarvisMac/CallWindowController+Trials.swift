import AppKit
import AVFoundation
import DarvisCore
import DarvisHost
import DarvisUI

extension CallWindowController {
    func openForMeasurement(model: DarvisViewModel, desktop: Bool = false, listen: Bool = false) {
        model.beginCall()
        state.startedAt = Date(); state.since = Date(); state.layout = .call; state.morph = 1
        state.lite = false
        loadAddressee()
        loadTheme(); state.playing = true
        let window = makeWindow(model: model)
        self.window = window
        if state.desktop {
            state.layout = .bubble
            position(window, layout: .bubble, animate: false, screen: NSScreen.main)
        } else {
            position(window, layout: .call, animate: false, screen: NSScreen.main, band: false)
        }
        window.orderFrontRegardless()
        if listen {
            self.model = model
            state.sharesScreen = CallMode.sharesScreen() && MomentContext.settingEnabled()
            startListening(model: model)
            startSync()
            if CommandLine.arguments.contains("--echo-bypass") { listener?.echoBypassForMeasurement = true }
            if CommandLine.arguments.contains("--speak") {
                let player = VoiceAudioPlayer(startFrames: 0)
                measurePlayer = player
                Task { @MainActor in
                    let renderer = CallSpeechRenderer()
                    guard let pcm = await renderer.render("지금 장바구니에 두 개 담겨 있네요. 샌디스크가 만 구천 원 싸요. 다른 것도 비교해 드릴까요?") else { return } // copy:fixture
                    while true {
                        try? player.enqueue(pcm)
                        await withCheckedContinuation { continuation in player.finish { continuation.resume() } }
                    }
                }
            }
            print("DARVIS_CALL_WINDOW_MEASURE_LISTEN mic=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) running=\(listener?.running == true) vp=\(String(describing: listener?.voiceProcessing))")
        }
    }
}
