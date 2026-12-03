import AVFoundation
import os

package final class MicLevel: @unchecked Sendable {
    package static let shared = MicLevel()

    private let lock = OSAllocatedUnfairLock(initialState: 0.0)

    package var value: Double { lock.withLock { $0 } }

    package func feed(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        feed(rms: (sum / Float(count)).squareRoot())
    }

    package func feed(rms: Float) {
        let decibels = 20 * log10(max(rms, 1e-7))
        let level = Double(min(1, max(0, (decibels + 55) / 43)))
        lock.withLock { $0 = level }
    }

    package func reset() { lock.withLock { $0 = 0 } }

    package func hold(_ level: Double) { lock.withLock { $0 = min(1, max(0, level)) } }
}
