#if os(macOS)
import Foundation
import DarvisCore

@MainActor
package final class SwitchingSpeechInput: SpeechInput {
    package var onText: ((String) -> Void)?
    package var onFinish: ((String, String?) -> Void)?
    package var onNote: ((String) -> Void)?
    package var isCapturing: Bool { active?.isCapturing ?? false }
    private var remote: (any SpeechInput)?
    private let mac: any SpeechInput
    private var xai: (any SpeechInput)?
    private let choice: () -> ModelPreferences.Speech
    private var active: (any SpeechInput)?
    private var pendingNote: String?
    private var onDeviceOnly = false

    package init(remote: (any SpeechInput)? = nil, mac: (any SpeechInput)? = nil, xai: (any SpeechInput)? = nil,
                 choice: @escaping () -> ModelPreferences.Speech = { ModelPreferences.current.speech }) {
        let mac = mac ?? LocalSpeechInput()
        let remote: (any SpeechInput)? = remote ?? (DarvisProfile.hearsOnThisMacOnly ? nil : RemoteSpeechInput() as any SpeechInput)
        self.remote = remote
        self.mac = mac
        self.xai = xai
        self.choice = choice
        for input in [mac] + (remote.map { [$0] } ?? []) + (xai.map { [$0] } ?? []) { wire(input) }
    }

    private func wire(_ input: any SpeechInput) {
        input.onText = { [weak self, weak input] text in
            guard let self, let input, self.active === input else { return }
            self.onText?(text)
        }
        input.onFinish = { [weak self, weak input] text, error in
            guard let self, let input, self.active === input else { return }
            self.onFinish?(text, error)
            if let note = self.pendingNote { self.pendingNote = nil; if error == nil { self.onNote?(note) } }
        }
    }

    private func remoteInput() -> any SpeechInput {
        if let remote { return remote }
        if DarvisProfile.hearsOnThisMacOnly { return mac }
        let input = RemoteSpeechInput()
        wire(input)
        remote = input
        return input
    }

    private func xaiInput() -> any SpeechInput {
        if let xai { return xai }
        let input: any SpeechInput
        if DarvisProfile.hearsOnThisMacOnly {
            return mac
        } else {
            let fallback = FallbackTranscriber.app()
            fallback.onNote = { [weak self] note in self?.pendingNote = note }
            input = RemoteSpeechInput(transcriber: fallback)
            wire(input)
        }
        xai = input
        return input
    }

    private func choose() -> any SpeechInput {
        let next: any SpeechInput
        switch onDeviceOnly ? .mac : choice() {
        case .mac: next = mac
        case .remote: next = remoteInput()
        case .xai: next = xaiInput()
        }
        if let active, active !== next { active.cancel() }
        active = next
        pendingNote = nil
        return next
    }

    package func lockOnDevice(_ locked: Bool) {
        onDeviceOnly = locked
        if locked, let active, active !== mac { active.cancel(); self.active = nil }
    }
    package func start() async throws { try await choose().start() }
    package func stop() { active?.stop() }
    package func cancel() { active?.cancel() }
    package func startEarly() { choose().startEarly() }
    package func discardEarlyStart() { active?.discardEarlyStart() }
    package func captureSummary() -> String? { active?.captureSummary() }
}
#endif
