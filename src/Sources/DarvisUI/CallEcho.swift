#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
import OSLog
import SpeexDSP
import os

package enum CallEcho {
    package static let rate = 16_000.0
    package static let frame = 160
    package static let tail = 4096
    package static var lead = 0.0
    package static let activeWindow = 0.6
    package static let convergingAttenuation: Float = 0.03
    package static var convergedVoiceFrames = 600
    package static let referenceVoice: Float = 0.003
    package static var echoSuppress = -60
    package static var echoSuppressActive = -30
    static let log = Logger(subsystem: "app.darvis", category: "HandsFree")
}

package final class EchoReference: @unchecked Sendable {
    package static let shared = EchoReference(seconds: 12)

    private let lock = OSAllocatedUnfairLock()
    private var ring: [Float]
    private let capacity: Int
    private var end: Int64 = 0
    private var lastSound: Int64 = 0
    private var _enabled = false

    package init(seconds: Double = 4) {
        capacity = Int(seconds * CallEcho.rate)
        ring = [Float](repeating: 0, count: capacity)
    }

    package var enabled: Bool {
        get { lock.withLockUnchecked { _enabled } }
        set { lock.withLockUnchecked { _enabled = newValue; if !newValue { clearLocked() } } }
    }

    package static func index(_ host: Double) -> Int64 { Int64((host * CallEcho.rate).rounded()) }

    package func reset() { lock.withLockUnchecked { clearLocked() } }

    private func clearLocked() {
        for index in ring.indices { ring[index] = 0 }
        end = 0; lastSound = 0
    }

    package func write(_ samples: UnsafeBufferPointer<Float>, at host: Double) {
        guard let source = samples.baseAddress, !samples.isEmpty else { return }
        let start = Self.index(host)
        let count = Int64(samples.count)
        var sound = false
        for sample in samples where abs(sample) > 0.0005 { sound = true; break }
        lock.withLockUnchecked {
            guard _enabled else { return }
            let span = Int64(capacity)
            if end == 0 || start - end > span || start < end - span { clearLocked(); end = start }
            ring.withUnsafeMutableBufferPointer { ring in
                let base = ring.baseAddress!
                if start > end {
                    forEachRun(from: end, to: start) { slot, length, _ in (base + slot).update(repeating: 0, count: length) }
                    end = start
                }
                let overlap = min(end, start + count)
                if overlap > start {
                    forEachRun(from: start, to: overlap) { slot, length, offset in
                        let into = base + slot, from = source + Int(offset - start)
                        for index in 0..<length { into[index] += from[index] }
                    }
                }
                let fresh = max(start, end)
                if start + count > fresh {
                    forEachRun(from: fresh, to: start + count) { slot, length, offset in
                        (base + slot).update(from: source + Int(offset - start), count: length)
                    }
                }
            }
            end = max(end, start + count)
            if sound { lastSound = max(lastSound, start + count) }
        }
    }

    @discardableResult
    package func read(into out: UnsafeMutablePointer<Float>, count: Int, at host: Double) -> Bool {
        let start = Self.index(host)
        out.update(repeating: 0, count: count)
        return lock.withLockUnchecked {
            let low = max(start, end - Int64(capacity), 0)
            let high = min(start + Int64(count), end)
            if high > low {
                ring.withUnsafeBufferPointer { ring in
                    forEachRun(from: low, to: high) { slot, length, offset in
                        (out + Int(offset - start)).update(from: ring.baseAddress! + slot, count: length)
                    }
                }
            }
            return lastSound > 0 && lastSound + Int64((CallEcho.activeWindow) * CallEcho.rate) + Int64(CallEcho.tail) >= start
        }
    }

    private func forEachRun(from: Int64, to: Int64, _ body: (Int, Int, Int64) -> Void) {
        var position = from
        while position < to {
            let slot = Int(position % Int64(capacity))
            let length = Int(min(to - position, Int64(capacity - slot)))
            body(slot, length, position)
            position += Int64(length)
        }
    }

    package func active(at host: Double) -> Bool {
        let start = Self.index(host)
        return lock.withLockUnchecked { lastSound > 0 && lastSound + Int64(CallEcho.activeWindow * CallEcho.rate) + Int64(CallEcho.tail) >= start }
    }
}

package final class EchoReferenceFeeder: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var source: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CallEcho.rate, channels: 1, interleaved: false)!
    private var converted: AVAudioPCMBuffer?
    private let reference: EchoReference

    package init(reference: EchoReference = .shared) { self.reference = reference }

    package func feed(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime, latency: Double) {
        guard reference.enabled, buffer.frameLength > 0 else { return }
        let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : HandsFreeClock.now()
        lock.withLock {
            guard let out = Self.convert(buffer, converter: &converter, source: &source, target: target, reusing: &converted) else { return }
            reference.write(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)), at: host + latency)
        }
    }

    package static func convert(_ buffer: AVAudioPCMBuffer, converter: inout AVAudioConverter?, source: inout AVAudioFormat?, target: AVAudioFormat) -> AVAudioPCMBuffer? {
        var output: AVAudioPCMBuffer?
        return convert(buffer, converter: &converter, source: &source, target: target, reusing: &output)
    }

    package static func convert(_ buffer: AVAudioPCMBuffer, converter: inout AVAudioConverter?, source: inout AVAudioFormat?, target: AVAudioFormat,
                                reusing output: inout AVAudioPCMBuffer?) -> AVAudioPCMBuffer? {
        if source != buffer.format || converter == nil {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.downmix = true
            source = buffer.format
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 64
        if output == nil || output!.frameCapacity < capacity || output!.format != target {
            output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)
        }
        guard let out = output else { return nil }
        out.frameLength = 0
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if given { outStatus.pointee = .noDataNow; return nil }
            given = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }
}

package final class CallEchoPipeline {
    private var converter: AVAudioConverter?
    private var source: AVAudioFormat?
    package let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CallEcho.rate, channels: 1, interleaved: false)!
    private var convertedInput: AVAudioPCMBuffer?
    private var pending: [Float] = []
    private var pendingStart = 0.0
    private let reference: EchoReference
    private var canceller: SpeexEchoCanceller?
    private let persistent: Bool
    package var converging: Bool { (persistent ? SpeexEchoCanceller.sharedFarFrames : canceller?.farFrames ?? 0) < CallEcho.convergedVoiceFrames }
    package var cancelling = true
    package private(set) var cancelledFrames = 0
    package private(set) var energyIn = 0.0
    package private(set) var energyOut = 0.0
    private var mic = [Int16](repeating: 0, count: CallEcho.frame)
    private var ref = [Int16](repeating: 0, count: CallEcho.frame)
    private var cleaned = [Int16](repeating: 0, count: CallEcho.frame)
    private var refFloat = [Float](repeating: 0, count: CallEcho.frame)
    private var framesSinceVoice = Int.max / 2

    package init(reference: EchoReference = .shared, persistent: Bool = false) { self.reference = reference; self.persistent = persistent }

    package func process(_ buffer: AVAudioPCMBuffer, host: Double) -> AVAudioPCMBuffer? {
        guard let converted = EchoReferenceFeeder.convert(buffer, converter: &converter, source: &source, target: format, reusing: &convertedInput),
              let samples = converted.floatChannelData?[0] else { return nil }
        append(UnsafeBufferPointer(start: samples, count: Int(converted.frameLength)), host: host)
        return drain()
    }

    package func append(_ samples: UnsafeBufferPointer<Float>, host: Double) {
        let expected = pendingStart + Double(pending.count) / CallEcho.rate
        if pending.isEmpty || abs(expected - host) > 0.05 { pending.removeAll(keepingCapacity: true); pendingStart = host }
        pending.append(contentsOf: samples)
    }

    package func drain() -> AVAudioPCMBuffer? {
        let frames = pending.count / CallEcho.frame
        guard frames > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames * CallEcho.frame)),
              let channel = out.floatChannelData?[0] else { return nil }
        out.frameLength = AVAudioFrameCount(frames * CallEcho.frame)
        for index in 0..<frames {
            let offset = index * CallEcho.frame
            let time = pendingStart + Double(offset) / CallEcho.rate
            pending.withUnsafeBufferPointer { input in
                processFrame(input.baseAddress! + offset, time: time, into: channel + offset)
            }
        }
        pending.removeFirst(frames * CallEcho.frame)
        pendingStart += Double(frames * CallEcho.frame) / CallEcho.rate
        return out
    }

    private func processFrame(_ input: UnsafePointer<Float>, time: Double, into output: UnsafeMutablePointer<Float>) {
        guard cancelling, reference.active(at: time) else {
            output.update(from: input, count: CallEcho.frame)
            return
        }
        refFloat.withUnsafeMutableBufferPointer { reference.read(into: $0.baseAddress!, count: CallEcho.frame, at: time - CallEcho.lead) }
        for index in 0..<CallEcho.frame {
            mic[index] = Self.int16(input[index])
            ref[index] = Self.int16(refFloat[index])
        }
        let canceller = self.canceller ?? (persistent ? SpeexEchoCanceller.shared : SpeexEchoCanceller())
        self.canceller = canceller
        canceller.process(mic: mic, ref: ref, out: &cleaned)
        var refEnergy: Float = 0
        for index in 0..<CallEcho.frame { refEnergy += refFloat[index] * refFloat[index] }
        if (refEnergy / Float(CallEcho.frame)).squareRoot() > CallEcho.referenceVoice {
            framesSinceVoice = 0
            canceller.farFrames += 1
        } else { framesSinceVoice += 1 }
        let duck: Float = converging && framesSinceVoice <= CallEcho.tail / CallEcho.frame ? CallEcho.convergingAttenuation : 1
        var inSum = 0.0, outSum = 0.0
        for index in 0..<CallEcho.frame {
            let value = Float(cleaned[index]) / 32768 * duck
            output[index] = value
            inSum += Double(input[index] * input[index]); outSum += Double(value * value)
        }
        cancelledFrames += 1; energyIn += inSum; energyOut += outSum
    }

    static func int16(_ value: Float) -> Int16 { Int16(max(-32768, min(32767, (value * 32768).rounded()))) }
}

package final class SpeexEchoCanceller {
    nonisolated(unsafe) package static let shared = SpeexEchoCanceller()
    package static var sharedFarFrames: Int { shared.farFrames }
    package var farFrames = 0
    private let echo: OpaquePointer
    private let preprocess: OpaquePointer

    package init(frame: Int = CallEcho.frame, tail: Int = CallEcho.tail, rate: Int = Int(CallEcho.rate)) {
        echo = speex_echo_state_init(Int32(frame), Int32(tail))
        var sampleRate = Int32(rate)
        speex_echo_ctl(echo, SPEEX_ECHO_SET_SAMPLING_RATE, &sampleRate)
        preprocess = speex_preprocess_state_init(Int32(frame), Int32(rate))
        var off: Int32 = 0
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_AGC, &off)
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_DEREVERB, &off)
        var on: Int32 = 1
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_DENOISE, &on)
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_ECHO_STATE, UnsafeMutableRawPointer(echo))
        var suppress = Int32(CallEcho.echoSuppress), active = Int32(CallEcho.echoSuppressActive)
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_ECHO_SUPPRESS, &suppress)
        speex_preprocess_ctl(preprocess, SPEEX_PREPROCESS_SET_ECHO_SUPPRESS_ACTIVE, &active)
    }

    deinit {
        speex_preprocess_state_destroy(preprocess)
        speex_echo_state_destroy(echo)
    }

    package func process(mic: [Int16], ref: [Int16], out: inout [Int16]) {
        mic.withUnsafeBufferPointer { m in
            ref.withUnsafeBufferPointer { r in
                out.withUnsafeMutableBufferPointer { o in
                    speex_echo_cancellation(echo, m.baseAddress, r.baseAddress, o.baseAddress)
                    speex_preprocess_run(preprocess, o.baseAddress)
                }
            }
        }
    }

    package func reset() { speex_echo_state_reset(echo) }
}

package enum EchoOutputRoute: String, Sendable, Equatable {
    case speakers, headphones

    package static func decide(transport: UInt32, dataSource: UInt32?) -> EchoOutputRoute {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .headphones
        case kAudioDeviceTransportTypeBuiltIn:
            return dataSource == 0x6864_706E ? .headphones : .speakers
        default: return .speakers
        }
    }

    package static func current() -> EchoOutputRoute {
        guard let device = defaultOutput() else { return .speakers }
        let transport: UInt32 = property(device, kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal) ?? 0
        let source: UInt32? = property(device, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
        return decide(transport: transport, dataSource: source)
    }

    static func defaultOutput() -> AudioObjectID? {
        property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
    }

    static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.load(as: T.self)
    }
}

@MainActor
package final class EchoRouteMonitor {
    private var device: AudioObjectID?
    private let queue = DispatchQueue(label: "darvis.echo-route")
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var sourceListener: AudioObjectPropertyListenerBlock?
    private let onChange: (EchoOutputRoute) -> Void
    package private(set) var route: EchoOutputRoute

    package init(onChange: @escaping (EchoOutputRoute) -> Void) {
        self.onChange = onChange
        route = EchoOutputRoute.current()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        systemListener = block
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        watchDevice()
        CallEcho.log.notice("echo: \(self.route == .speakers ? "speakers → AEC" : "headphones → off", privacy: .public)")
    }

    package func stop() {
        if let systemListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, systemListener)
        }
        systemListener = nil
        unwatchDevice()
    }

    private func watchDevice() {
        unwatchDevice()
        guard let device = EchoOutputRoute.defaultOutput() else { return }
        self.device = device
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        sourceListener = block
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioObjectHasProperty(device, &address) { AudioObjectAddPropertyListenerBlock(device, &address, queue, block) }
    }

    private func unwatchDevice() {
        if let device, let sourceListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(device, &address, queue, sourceListener)
        }
        device = nil; sourceListener = nil
    }

    private func refresh() {
        if EchoOutputRoute.defaultOutput() != device { watchDevice() }
        let now = EchoOutputRoute.current()
        guard now != route else { return }
        route = now
        CallEcho.log.notice("echo: \(now == .speakers ? "speakers → AEC" : "headphones → off", privacy: .public)")
        onChange(now)
    }
}
#endif
