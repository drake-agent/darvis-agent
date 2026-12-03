import Foundation
import DarvisCore
import DarvisUI

@MainActor
func viewModelFaultsCheck() async throws {
    let points = ["ui.refresh", "ui.replay"]
    func firstDraws(_ seed: UInt64) -> [String: Duration]? {
        var firsts: [String: Duration] = [:]
        for point in points {
            let probe = TimingFaults()
            probe.configure(seed: seed)
            guard let first = probe.delay(point) else { return nil }
            for _ in 1...20 where probe.delay(point) == first { return nil }
            firsts[point] = first
        }
        return firsts
    }
    guard let seed = (UInt64(1)...1_000).first(where: { firstDraws($0) != nil }), let firsts = firstDraws(seed) else {
        throw CheckError.failed("vm-faults: no usable seed in 1...1000")
    }
    func settle(_ label: String, _ done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        try require(done(), label)
    }

    TimingFaults.shared.configure(seed: nil)
    let faults = TimingFaults()
    faults.configure(seed: seed)
    let output = FaultsSpeechOutput()
    let model = DarvisViewModel(client: PhoneCallFakeMac(), speech: FaultsSpeechInput(), speechOutput: output,
                                timingFaults: faults)
    model.refresh()
    try await settle("vm-faults: injected model connects") { model.isConnected }
    output.onSpeakingChange?(true)
    output.onSpeakingChange?(false)
    for _ in 0..<40 { try await Task.sleep(for: .milliseconds(5)) }
    for point in points {
        try require(faults.delay(point) != firsts[point], "vm-faults: \(point) drew from the injected TimingFaults")
    }
    try require(!TimingFaults.shared.isOn, "vm-faults: the shared TimingFaults stayed off")

    TimingFaults.shared.configure(seed: seed)
    defer { TimingFaults.shared.configure(seed: nil) }
    let sharedOutput = FaultsSpeechOutput()
    let plain = DarvisViewModel(client: PhoneCallFakeMac(), speech: FaultsSpeechInput(), speechOutput: sharedOutput)
    plain.refresh()
    try await settle("vm-faults: default model connects") { plain.isConnected }
    sharedOutput.onSpeakingChange?(true)
    sharedOutput.onSpeakingChange?(false)
    for _ in 0..<40 { try await Task.sleep(for: .milliseconds(5)) }
    for point in points {
        try require(TimingFaults.shared.delay(point) != firsts[point], "vm-faults: default model drew \(point) from shared")
    }
    print("DARVIS_VM_FAULTS_OK seed=\(seed)")
}

@MainActor private final class FaultsSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

private final class FaultsSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    func speak(_ text: String) -> Bool { true }
    func stop() {}
}
