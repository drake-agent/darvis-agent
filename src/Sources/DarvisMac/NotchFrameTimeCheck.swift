import AppKit
import DarvisCore
import DarvisUI

struct NotchFrame: Equatable {
    var t: Double
    var interval: Double
    var width: Double
    var height: Double
    var phase: String
    var move: Int
}

struct NotchFrameStats: Equatable {
    var refresh: Double
    var frames: Int
    var p50: Double
    var p95: Double
    var p99: Double
    var hitches: Int
    var worst: Double
    var limit: Double { 1.5 * 1000 / refresh }
    var ok: Bool { frames > 0 && hitches == 0 && p99 <= limit }

    init(frames all: [NotchFrame], refresh: Double) {
        let moving = all.filter { $0.phase != "rest" }.map(\.interval).sorted()
        self.refresh = refresh
        frames = moving.count
        func rank(_ p: Double) -> Double {
            guard !moving.isEmpty else { return 0 }
            return moving[max(0, min(moving.count - 1, Int((p * Double(moving.count)).rounded(.up)) - 1))]
        }
        p50 = rank(0.5); p95 = rank(0.95); p99 = rank(0.99)
        worst = moving.last ?? 0
        let limit = 1.5 * 1000 / refresh
        hitches = moving.filter { $0 > limit }.count
    }

    var line: String {
        String(format: "NOTCH_FRAME_TIME refresh=%.0f frames=%d p50=%.2f p95=%.2f p99=%.2f hitches=%d worst=%.2f",
               refresh, frames, p50, p95, p99, hitches, worst)
    }
}

enum NotchMotionCost {
    case unchangedFrame
    case observedWrite
    case geometryReport
}

struct NotchMovingCost: Equatable {
    var setFrames = 0
    var observedWrites = 0
    var geometryReports = 0
    var failed: Bool { setFrames > 0 || observedWrites > 0 }

    mutating func add(_ cost: NotchMotionCost) {
        switch cost {
        case .unchangedFrame: setFrames += 1
        case .observedWrite: observedWrites += 1
        case .geometryReport: geometryReports += 1
        }
    }

    var line: String {
        "NOTCH_MOVING_COST set_frames=\(setFrames) observed_writes=\(observedWrites) geometry_reports=\(geometryReports)"
    }
}

@MainActor func notchFrameRestProblems(_ panel: NotchPanelController) -> [String] {
    var problems: [String] = []
    if panel.isExpanded { problems.append("still expanded") }
    if panel.isPeeking { problems.append("still peeking") }
    if panel.choreoStage != .rest { problems.append("choreography stage \(panel.choreoStage.rawValue)") }
    if panel.choreographing { problems.append("choreography still running") }
    if panel.contentBlurred { problems.append("content still blurred") }
    if let shell = panel.hosting?.clickRegion.shellRect, shell != panel.visibleRect {
        problems.append("click region \(shell) != drawn shell \(panel.visibleRect)")
    }
    return problems
}

enum NotchFrameVerdict: Equatable {
    case ok, slow, costFailed(NotchMovingCost), stateFailed([String]), inconclusive(String)

    init(stats: NotchFrameStats, restProblems: [String], cost: NotchMovingCost = NotchMovingCost()) {
        if !restProblems.isEmpty { self = .stateFailed(restProblems) }
        else if cost.failed { self = .costFailed(cost) }
        else { self = stats.ok ? .ok : .slow }
    }

    var exitCode: Int32 {
        switch self {
        case .ok: 0
        case .slow, .costFailed, .stateFailed: 1
        case .inconclusive: 2
        }
    }

    var line: String {
        switch self {
        case .ok: "DARVIS_NOTCH_FRAME_OK"
        case .slow: "DARVIS_NOTCH_FRAME_SLOW"
        case .costFailed(let cost):
            "DARVIS_NOTCH_FRAME_COST_FAILED: while moving, \(cost.setFrames) unchanged window frame set(s) and \(cost.observedWrites) observed shell write(s)"
        case .stateFailed(let problems): "DARVIS_NOTCH_FRAME_STATE_FAILED: " + problems.joined(separator: "; ")
        case .inconclusive(let reason): "DARVIS_NOTCH_FRAME_INCONCLUSIVE: " + reason
        }
    }
}

let notchFrameSpamSeed: UInt64 = 20_261_108

@MainActor func checkNotchFrameTime(arguments: [String]) async -> Int32 {
    guard let flag = arguments.firstIndex(of: "--check-notch-frame-time"), arguments.count > flag + 1,
          !arguments[flag + 1].hasPrefix("--") else {
        print("usage: darvis --check-notch-frame-time <dir> [--load] [--cycles N]")
        return 2
    }
    var cycles = 50
    if let at = arguments.firstIndex(of: "--cycles") {
        guard arguments.count > at + 1, let value = Int(arguments[at + 1]), value > 0 else {
            print("usage: --cycles takes a positive whole number"); return 2
        }
        cycles = value
    }
    let environment = ProcessInfo.processInfo.environment
    let run = NotchFrameRun(directory: URL(fileURLWithPath: arguments[flag + 1]), cycles: cycles,
                            load: arguments.contains("--load"),
                            stallMs: environment["DARVIS_NOTCH_FRAME_INJECT_STALL_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0,
                            leaveOpen: environment["DARVIS_NOTCH_FRAME_LEAVE_OPEN"] == "1")
    return await run.run()
}

@MainActor private final class NotchFrameRun {
    let directory: URL
    let cycles: Int
    let load: Bool
    let stallMs: Int
    let leaveOpen: Bool
    var notes: [String] = []
    var actions: [String: Int] = [:]

    init(directory: URL, cycles: Int, load: Bool, stallMs: Int, leaveOpen: Bool) {
        self.directory = directory; self.cycles = cycles; self.load = load; self.stallMs = stallMs; self.leaveOpen = leaveOpen
    }

    func note(_ text: String) { print("NOTE: " + text); notes.append(text) }

    func finish(_ verdict: NotchFrameVerdict, stats: NotchFrameStats, frames: [NotchFrame],
                cost: NotchMovingCost = NotchMovingCost()) -> Int32 {
        print(stats.line)
        print(cost.line)
        print(verdict.line)
        var report = [stats.line, cost.line, verdict.line, "",
                      String(format: "refresh_hz=%.0f hitch_limit_ms=%.2f cycles=%d load=%@ stall_ms=%d leave_open=%@ seed=%llu",
                             stats.refresh, stats.refresh > 0 ? stats.limit : 0, cycles, load ? "yes" : "no", stallMs,
                             leaveOpen ? "yes" : "no", notchFrameSpamSeed), ""]
        if !frames.isEmpty {
            report.append("phase      frames  hitches  worst_ms")
            for phase in ["expand", "collapse", "peek", "breath", "spam", "rest"] {
                let rows = frames.filter { $0.phase == phase }
                report.append(phase.padding(toLength: 9, withPad: " ", startingAt: 0) + String(format: " %7d %8d %9.2f", rows.count,
                                     rows.filter { $0.interval > stats.limit }.count, rows.map(\.interval).max() ?? 0))
            }
            report.append("(rest frames are listed but not in the verdict)")
            report.append("")
            report.append("actions: " + actions.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        }
        report.append(contentsOf: notes.map { "note: " + $0 })
        do {
            if !frames.isEmpty {
                var csv = [String(format: "# refresh_hz=%.3f seed=%llu cycles=%d load=%d stall_ms=%d leave_open=%d",
                                  stats.refresh, notchFrameSpamSeed, cycles, load ? 1 : 0, stallMs, leaveOpen ? 1 : 0),
                           "t_ms,frame_ms,width,height,phase,move"]
                csv += frames.map { String(format: "%.3f,%.3f,%.2f,%.2f,%@,%d", $0.t, $0.interval, $0.width, $0.height, $0.phase, $0.move) }
                try (csv.joined(separator: "\n") + "\n").write(to: directory.appendingPathComponent("frames.csv"), atomically: true, encoding: .utf8)
            }
            try (report.joined(separator: "\n") + "\n").write(to: directory.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        } catch {
            print("DARVIS_NOTCH_FRAME_INCONCLUSIVE: could not write the results: \(error)")
            return 2
        }
        return verdict.exitCode
    }

    func inconclusive(_ reason: String, refresh: Double = 0) -> Int32 {
        finish(.inconclusive(reason), stats: NotchFrameStats(frames: [], refresh: refresh), frames: [])
    }

    func run() async -> Int32 {
        let files = FileManager.default
        if let existing = try? files.contentsOfDirectory(atPath: directory.path), !existing.isEmpty {
            print(NotchFrameStats(frames: [], refresh: 0).line)
            print("DARVIS_NOTCH_FRAME_INCONCLUSIVE: \(directory.path) already holds files; refusing to overwrite an earlier run")
            return 2
        }
        do { try files.createDirectory(at: directory, withIntermediateDirectories: true) } catch {
            print(NotchFrameStats(frames: [], refresh: 0).line)
            print("DARVIS_NOTCH_FRAME_INCONCLUSIVE: cannot create \(directory.path): \(error)")
            return 2
        }

        let model = DarvisViewModel()
        model.loadPreview("idle")
        model.tasks = []
        let panel = NotchPanelController()
        panel.configure(model: model, forceReduceMotion: false, previewNotch: CGSize(width: 180, height: 32))
        panel.setMinimizesWhenIdle(true)
        panel.ignoresSystemPointer = true
        panel.show(activate: false)
        defer { panel.hide() }
        try? await Task.sleep(for: .milliseconds(900))

        guard let window = panel.panel, let screen = window.screen, let host = panel.hosting else {
            return inconclusive("no screen: the notch panel is not on any display")
        }
        let refresh = Double(screen.maximumFramesPerSecond)
        guard refresh > 0 else { return inconclusive("the panel's screen reports no refresh rate") }
        note(String(format: "screen %@ refresh %.0f Hz (hitch > %.2f ms)", screen.localizedName, refresh, 1.5 * 1000 / refresh))
        guard !panel.reducesMotion else {
            return inconclusive("Reduce Motion is on: the notch does not animate, so there is nothing to time", refresh: refresh)
        }

        var conclusive = false
        for attempt in 1...choreoAttempts {
            let gap = await baselineGap(panel)
            note(String(format: "baseline (no choreography) attempt %d: longest main-thread gap %.0f ms (limit %.0f ms)",
                        attempt, gap * 1000, choreoBaselineStallLimit * 1000))
            if gap <= choreoBaselineStallLimit { conclusive = true; break }
            try? await Task.sleep(for: .seconds(2))
        }
        guard conclusive else {
            return inconclusive("the baseline unfold stalled the main thread over \(Int(choreoBaselineStallLimit * 1000)) ms in \(choreoAttempts) attempts; no pass claimed",
                                refresh: refresh)
        }

        let loader = load ? NotchFrameLoad() : nil
        if let loader { note("load: \(loader.workers) busy background threads") }
        let recorder = NotchFrameRecorder(panel: panel)
        recorder.start(on: host)
        var timeout: String?
        do { try await script(panel, model: model, recorder: recorder) } catch { timeout = "\(error)" }
        recorder.stop()
        loader?.stop()

        let frames = recorder.frames
        guard frames.count >= 10 else {
            return inconclusive("the display link delivered \(frames.count) frames; nothing to judge", refresh: refresh)
        }
        let stats = NotchFrameStats(frames: frames, refresh: refresh)
        var problems = notchFrameRestProblems(panel)
        if let timeout { problems.insert(timeout, at: 0) }
        return finish(NotchFrameVerdict(stats: stats, restProblems: problems, cost: recorder.cost), stats: stats, frames: frames,
                      cost: recorder.cost)
    }

    func baselineGap(_ panel: NotchPanelController) async -> Double {
        panel.choreographyEnabled = false
        defer { panel.choreographyEnabled = true }
        let started = Date()
        panel.expand()
        var last = 0.0, gap = 0.0
        while true {
            let t = Date().timeIntervalSince(started)
            gap = max(gap, t - last); last = t
            if t > 1.2 { break }
            try? await Task.sleep(for: .milliseconds(4))
        }
        panel.collapse()
        try? await Task.sleep(for: .milliseconds(900))
        return gap
    }

    struct Unsettled: Error, CustomStringConvertible { let description: String }

    func settle(_ panel: NotchPanelController, open: Bool, what: String, limit: Double = 3,
                stallAfter: Double? = nil, until extra: () -> Bool = { true }) async throws {
        let started = Date()
        var still = Date(), rect = panel.visibleRect, stalled = false, readySince: Date?
        while true {
            let t = Date().timeIntervalSince(started)
            if let stallAfter, !stalled, t >= stallAfter, stallMs > 0 {
                stalled = true
                usleep(useconds_t(stallMs * 1000))
            }
            let now = panel.visibleRect
            if abs(now.width - rect.width) > 0.25 || abs(now.height - rect.height) > 0.25 { rect = now; still = Date() }
            if panel.isExpanded == open, !panel.choreographing, panel.choreoStage == .rest, extra() {
                if readySince == nil { readySince = Date() }
            } else {
                readySince = nil
            }
            if let readySince, Date().timeIntervalSince(readySince) >= 0.15, Date().timeIntervalSince(still) >= 0.15,
               stalled || stallAfter == nil || stallMs == 0 { return }
            if t > limit { throw Unsettled(description: "\(what) did not settle in \(Int(limit)) s") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func count(_ action: String) { actions[action, default: 0] += 1 }

    func script(_ panel: NotchPanelController, model: DarvisViewModel, recorder: NotchFrameRecorder) async throws {
        func rest(_ ms: Int = 100) async { recorder.phase = "rest"; try? await Task.sleep(for: .milliseconds(ms)) }
        panel.setPointerInside(false)
        await rest(300)

        for _ in 0..<cycles {
            recorder.begin("expand"); count("expand")
            panel.expand()
            try await settle(panel, open: true, what: "expand", stallAfter: 0.2)
            await rest()
            recorder.begin("collapse"); count("collapse")
            panel.collapse()
            try await settle(panel, open: false, what: "collapse")
            await rest()
        }

        for _ in 0..<cycles {
            recorder.begin("peek"); count("peek")
            panel.setPointerInside(true)
            try await settle(panel, open: false, what: "peek in") { panel.isPeeking }
            recorder.begin("peek")
            panel.setPointerInside(false)
            try await settle(panel, open: false, what: "peek out") { !panel.isPeeking }
            await rest()
        }

        var breaths = 0, tries = 0
        while breaths < cycles, tries < cycles * 3 {
            tries += 1
            await rest(Int(DarvisNotchMotion.breatheQuiet * 1000) + 50)
            let before = panel.breathCount
            recorder.begin("breath")
            model.isListening.toggle()
            let asked = Date()
            while panel.breathCount == before, Date().timeIntervalSince(asked) < 0.5 { try await Task.sleep(for: .milliseconds(5)) }
            guard panel.breathCount > before else { continue }
            breaths += 1
            try await settle(panel, open: false, what: "breath") { panel.breath == nil }
        }
        actions["breath"] = breaths
        if breaths < cycles { note("only \(breaths) of \(cycles) state changes breathed in \(tries) tries") }
        if model.isListening {
            model.isListening = false
            try? await Task.sleep(for: .milliseconds(Int(DarvisNotchMotion.breatheQuiet * 1000) + 300))
        }
        await rest(300)

        var random = SplitMix64(seed: notchFrameSpamSeed)
        note("spam seed \(notchFrameSpamSeed)")
        recorder.begin("spam")
        var open = false, toggles = 0
        let spamStart = Date()
        while Date().timeIntervalSince(spamStart) < 10 {
            open.toggle(); toggles += 1
            recorder.move += 1
            if open { panel.expand() } else { panel.collapse() }
            let wait = 30 + Int(random.next() % 91)
            if open, toggles % 8 == 1 {
                count("spam-hover")
                try await Task.sleep(for: .milliseconds(wait / 2))
                recorder.move += 1
                panel.setPointerInside(true)
                try await Task.sleep(for: .milliseconds(wait / 4))
                panel.setPointerInside(false)
                try await Task.sleep(for: .milliseconds(wait - wait / 2 - wait / 4))
            } else {
                try await Task.sleep(for: .milliseconds(wait))
            }
        }
        actions["spam-toggle"] = toggles
        if open { recorder.move += 1; panel.collapse(); actions["spam-toggle", default: 0] += 1 }
        try? await settle(panel, open: false, what: "spam", until: { !panel.isPeeking })
        await rest(300)

        if leaveOpen {
            recorder.begin("expand"); count("expand-left-open")
            panel.expand()
            try? await settle(panel, open: true, what: "last expand")
            await rest(300)
        }
    }
}

@MainActor final class NotchFrameRecorder: NSObject {
    private let panel: NotchPanelController
    private var link: CADisplayLink?
    private var start: CFTimeInterval?
    private var last: CFTimeInterval?
    private(set) var frames: [NotchFrame] = []
    private(set) var cost = NotchMovingCost()
    var phase = "rest"
    var move = 0

    init(panel: NotchPanelController) { self.panel = panel }

    func begin(_ phase: String) { self.phase = phase; move += 1 }

    func start(on view: NSView) {
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        panel.costProbe = { [weak self] in
            guard let self, self.phase != "rest" else { return }
            self.cost.add($0)
        }
    }

    func stop() { link?.invalidate(); link = nil; panel.costProbe = nil }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { last = now }
        guard let last, let start else { start = now; return }
        let rect = panel.visibleRect
        func ms(_ seconds: Double) -> Double { (seconds * 1_000_000).rounded() / 1000 }
        frames.append(NotchFrame(t: ms(now - start), interval: ms(now - last), width: (rect.width * 100).rounded() / 100,
                                 height: (rect.height * 100).rounded() / 100, phase: phase, move: move))
    }
}

final class NotchFrameLoad: @unchecked Sendable {
    let workers = ProcessInfo.processInfo.activeProcessorCount
    private let lock = NSLock()
    private var stopped = false
    private var threads: [Thread] = []

    init() {
        for index in 0..<workers {
            let thread = Thread { [self] in
                var x = UInt64(index + 1)
                while !isStopped {
                    for _ in 0..<200_000 { x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407 }
                }
                if x == 42 { print("") }
            }
            thread.qualityOfService = .default
            thread.name = "notch-frame-load-\(index)"
            threads.append(thread)
            thread.start()
        }
    }

    private var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
