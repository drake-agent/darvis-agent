import AVFoundation
import Foundation
import Observation
import DarvisCore

@MainActor @Observable
public final class ThoughtPlayer {
    public static let tick: TimeInterval = 0.05

    public let recordID: UUID
    public let timeline: ThoughtTimeline
    public private(set) var time: Double = 0
    public private(set) var isPlaying = false
    public private(set) var problem: String?

    @ObservationIgnored private let urls: [URL]
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var piece: Int?
    @ObservationIgnored private var ticker: Timer?

    public init(record: ThoughtRecord, folder: URL, durations: [Double]) {
        recordID = record.id
        timeline = ThoughtTimeline(record: record, durations: durations)
        urls = record.segments.map { folder.appendingPathComponent($0) }
    }

    public var total: Double { timeline.total }
    public var currentIndex: Int? { timeline.index(at: time) }

    public func toggle() { if isPlaying { pause() } else { play() } }

    public func play() {
        if time >= total { time = 0 }
        start(at: time)
    }

    public func pause() {
        if let player, let piece { time = timeline.offsets[piece] + player.currentTime }
        player?.pause()
        isPlaying = false
        stopTicker()
    }

    public func seek(to target: Double, play: Bool = true) {
        let clamped = min(max(0, target), total)
        player?.stop()
        player = nil
        piece = nil
        time = clamped
        if play { start(at: clamped) } else { isPlaying = false; stopTicker() }
    }

    public func stop() {
        player?.stop()
        player = nil
        piece = nil
        isPlaying = false
        stopTicker()
        time = 0
    }

    private func start(at target: Double) {
        guard let next = playablePiece(from: target) else { stop(); return }
        let inside = max(0, target - timeline.offsets[next])
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let audio = try AVAudioPlayer(contentsOf: urls[next])
            audio.currentTime = min(inside, audio.duration)
            audio.prepareToPlay()
            guard audio.play() else { throw DarvisError.unsupported("소리를 재생하지 못했어요.") }
            player?.stop()
            player = audio
            piece = next
            time = timeline.offsets[next] + audio.currentTime
            isPlaying = true
            problem = nil
            startTicker()
        } catch {
            problem = "녹음 \(next + 1)번째 부분 재생 실패"
            player = nil
            piece = nil
            isPlaying = false
            stopTicker()
        }
    }

    private func playablePiece(from target: Double) -> Int? {
        if let holding = timeline.piece(at: target) { return holding }
        return timeline.durations.indices.first { timeline.durations[$0] > 0 && timeline.offsets[$0] >= target }
    }

    private func advance() {
        guard isPlaying, let player, let piece else { return }
        if player.isPlaying {
            time = min(timeline.offsets[piece] + player.currentTime, timeline.offsets[piece] + timeline.durations[piece])
            return
        }
        let following = timeline.durations.indices.first { $0 > piece && timeline.durations[$0] > 0 }
        guard let following else { stop(); return }
        start(at: timeline.offsets[following])
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }
}
