#if os(iOS)
import SwiftUI
import DarvisCore

extension PhoneCallPresenter {
    func debugLaunch() async {
        guard !debugStarted else { return }
        debugStarted = true
        let defaults = UserDefaults.standard
        if let state = defaults.string(forKey: "darvisCallPreview") {
            if state == "ended" {
                model.loadPreview(.result)
                PhoneCallRecord.shared.last = PhoneCallSummary(endedAt: Date().addingTimeInterval(3600), duration: 252, // pattern-ok:
                                                               ignored: ["여보 저녁 뭐 먹을까?", "민수야 이거 봐"])
                return
            }
            lightPreview = state == "light"
            let call = PhoneCallController.preview(state == "light" ? "listening" : state, model: model)
            self.call = call
            isPresented = true
            return
        }
        if let path = defaults.string(forKey: "darvisCallFile") {
            await PhoneCallFileRun.start(path: path, model: model, transcripts: defaults.string(forKey: "darvisCallTranscripts"),
                                         present: { call in self.call = call; isPresented = true })
        }
    }
}
#endif
