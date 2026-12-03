import Foundation

public struct AgentArrivalCue: Equatable, Sendable {
    public let animate: Bool
    public let sound: Bool
    public init(animate: Bool, sound: Bool) { self.animate = animate; self.sound = sound }

    public static func plan(reduceMotion: Bool, outputMuted: Bool, soundEnabled: Bool) -> AgentArrivalCue {
        AgentArrivalCue(animate: !reduceMotion, sound: soundEnabled && !outputMuted)
    }
}

public enum AgentArrivalChime {
    public static let sampleRate = 44_100
    public static let duration = 0.52
    public static let peak = 0.22

    public static func notes(for provider: AgentProvider) -> (Double, Double) {
        let root = 659.25
        switch provider {
        case .claude: return (root, root * 4 / 3)
        case .chatGPT: return (root, root * 3 / 2)
        case .grok: return (root, root * 5 / 3)
        }
    }

    public static func samples(for provider: AgentProvider) -> [Int16] {
        let (first, second) = notes(for: provider)
        let count = Int(duration * Double(sampleRate))
        let secondStart = 0.11
        var out = [Int16](repeating: 0, count: count)
        for index in 0..<count {
            let t = Double(index) / Double(sampleRate)
            var value = tone(first, at: t, start: 0, length: 0.36)
            value += tone(second, at: t, start: secondStart, length: duration - secondStart)
            out[index] = Int16(max(-1, min(1, value * peak)) * Double(Int16.max))
        }
        return out
    }

    private static func tone(_ frequency: Double, at t: Double, start: Double, length: Double) -> Double {
        let local = t - start
        guard local >= 0, local < length else { return 0 }
        let attack = min(1, local / 0.006)
        let release = min(1, (length - local) / 0.03)
        let envelope = attack * release * exp(-local * 7)
        let phase = 2 * Double.pi * frequency * local
        return envelope * (0.82 * sin(phase) + 0.18 * sin(2 * phase)) * 0.62
    }

    public static func wav(for provider: AgentProvider) -> Data {
        let pcm = samples(for: provider)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(pcm.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for sample in pcm { append(sample) }
        return data
    }
}
