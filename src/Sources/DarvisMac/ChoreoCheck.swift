import AppKit
import DarvisCore
import DarvisUI

let choreoBaselineStallLimit = 0.1
let choreoAttempts = 3
let choreoStartLimit = 0.06

@MainActor func checkChoreo(to directory: URL) async throws -> Bool {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var inconclusive: [String] = [], failed: [String] = []
    for (name, notch, reduced) in [("hardware", CGSize(width: 180, height: 32), false), ("external", CGSize.zero, false),
                                   ("reduced", CGSize.zero, true)] {
        var conclusive = false
        for attempt in 1...choreoAttempts {
            let stall: Double?
            do { stall = try await checkChoreoRun(name: name, notch: notch, reduced: reduced, directory: directory) }
            catch PanelCheckError.failed(let message) { failed.append(message); conclusive = true; break }
            if let stall {
                print(String(format: "INCONCLUSIVE: %@ attempt %d: the baseline stalled the main thread %.0f ms (limit %.0f ms)",
                             name, attempt, stall * 1000, choreoBaselineStallLimit * 1000))
                try await Task.sleep(for: .seconds(2))
                continue
            }
            if attempt > 1 { print("NOTE: \(name): conclusive on attempt \(attempt)") }
            conclusive = true
            break
        }
        if !conclusive { inconclusive.append(name) }
    }
    guard failed.isEmpty else { throw PanelCheckError.failed(failed.joined(separator: " | ")) }
    guard inconclusive.isEmpty else {
        print("DARVIS_CHOREO_INCONCLUSIVE: the machine stalled the baseline unfold over \(Int(choreoBaselineStallLimit * 1000)) ms in \(choreoAttempts) attempts on \(inconclusive.joined(separator: ", ")); no pass claimed")
        return false
    }
    print("DARVIS_CHOREO_OK: one spring for expand and collapse (moves on the click within 60 ms, blurred mid-way, sharp at rest), mid-way reversal carries velocity with no jump (both directions), mid-unfold click region follows the drawn shell, held press springs on from the pressed size, peek unchanged, Reduce Motion fades only; on hardware/external/Reduce Motion")
    return true
}

@MainActor private final class ChoreoRefreshes: NSObject {
    private(set) var times: [CFTimeInterval] = []
    private var link: CADisplayLink?
    func start(on view: NSView) {
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    func stop() { link?.invalidate(); link = nil }
    @objc private func tick(_ link: CADisplayLink) { times.append(CACurrentMediaTime()) }
}

@MainActor private final class ChoreoExpectations {
    var failures: [String] = []
    func expect(_ condition: Bool, _ message: String) {
        if condition { print("PASS: \(message)") } else { print("FAIL: \(message)"); failures.append(message) }
    }
}

@MainActor private func checkChoreoRun(name: String, notch: CGSize, reduced: Bool, directory: URL) async throws -> Double? {
    let checks = ChoreoExpectations()
    let expect = checks.expect
    let model = DarvisViewModel()
    model.loadPreview("idle")
    model.tasks = []
    let panel = NotchPanelController()
    panel.configure(model: model, forceReduceMotion: reduced, previewNotch: notch)
    panel.setMinimizesWhenIdle(true)
    panel.ignoresSystemPointer = true
    panel.show(activate: false)
    panel.fullscreenOverride = false
    defer { panel.hide() }
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Darvis 패널" }) else {
        throw PanelCheckError.failed("Missing choreography window")
    }
    func settle(_ ms: Int = 900) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    try await settle()
    print("NOTE: \(name) tucked away \(panel.isTuckedAway), display \(panel.displayKind), bar \(panel.bar != nil), speak row \(panel.showsSpeakRow)")
    let folded = panel.visibleRect
    let openWidth = panel.expandedSize.width
    let period = 1 / Double(max(30, window.screen?.maximumFramesPerSecond ?? 60))
    func progress(_ rect: CGRect) -> CGFloat { (rect.width - folded.width) / (openWidth - folded.width) }

    func record(_ duration: Double, _ action: () -> Void) async throws
        -> (start: CFTimeInterval, frames: [NotchDrawnFrame], refreshes: [CFTimeInterval]) {
        panel.setPointerInside(false)
        panel.drawnFrames = []
        let refreshes = ChoreoRefreshes()
        if let host = panel.hosting { refreshes.start(on: host) }
        defer { panel.drawnFrames = nil; refreshes.stop() }
        try await Task.sleep(for: .milliseconds(50))
        let start = CACurrentMediaTime()
        action()
        try await Task.sleep(for: .seconds(duration))
        return (start, (panel.drawnFrames ?? []).filter { $0.t >= start }, refreshes.times.filter { $0 >= start })
    }
    func startsOnTime(_ first: (ms: Int, refreshes: Int)) -> Bool { Double(first.ms) <= choreoStartLimit * 1000 }
    func firstMove(_ run: (start: CFTimeInterval, frames: [NotchDrawnFrame], refreshes: [CFTimeInterval]), from size: CGSize)
        -> (ms: Int, refreshes: Int)? {
        guard let moved = moves(run.frames, from: size).first else { return nil }
        print("NOTE: \(name) refreshes after the call at " + run.refreshes.prefix(4).map { String(format: "%.1f", ($0 - run.start) * 1000) }.joined(separator: ", ") + " ms; frames at " + run.frames.prefix(3).map { String(format: "%.1f %.0f", ($0.t - run.start) * 1000, $0.rect.width) }.joined(separator: ", "))
        return (Int(((moved.t - run.start) * 1000).rounded()), run.refreshes.filter { $0 < moved.t }.count)
    }
    func recordReversal(_ action: () -> Void, at threshold: (CGFloat) -> Bool, reverse: () -> Void) async throws
        -> (call: CFTimeInterval?, frames: [NotchDrawnFrame]) {
        panel.setPointerInside(false)
        panel.drawnFrames = []
        defer { panel.drawnFrames = nil }
        let start = CACurrentMediaTime()
        action()
        var call: CFTimeInterval?
        while call == nil, CACurrentMediaTime() - start < 1.5 {
            if let last = panel.drawnFrames?.last, threshold(progress(last.rect)) { reverse(); call = CACurrentMediaTime() }
            else { try await Task.sleep(for: .milliseconds(1)) }
        }
        try await settle(1400)
        return (call, panel.drawnFrames ?? [])
    }
    func describe(_ frames: [NotchDrawnFrame], from start: CFTimeInterval) -> String {
        frames.enumerated().filter { $0.offset % 2 == 0 }.map {
            String(format: "%.3f:%.0fx%.0f%@", $0.element.t - start, $0.element.rect.width, $0.element.rect.height,
                   $0.element.blurred ? " B" : "")
        }.joined(separator: " | ")
    }
    func moves(_ frames: [NotchDrawnFrame], from size: CGSize) -> [NotchDrawnFrame] {
        var last = size
        return frames.filter { frame in
            defer { last = frame.rect.size }
            return abs(frame.rect.width - last.width) > 0.5 || abs(frame.rect.height - last.height) > 0.5
        }
    }
    func steps(_ frames: [NotchDrawnFrame]) -> [(t: CFTimeInterval, w: CGFloat, h: CGFloat)] {
        zip(frames, frames.dropFirst()).map { a, b in
            let spans = CGFloat(max(1, ((b.t - a.t) / period).rounded()))
            return (b.t, abs(b.rect.width - a.rect.width) / spans, abs(b.rect.height - a.rect.height) / spans)
        }
    }
    func restProblems(open: Bool) -> [String] {
        var problems: [String] = []
        if panel.isExpanded != open { problems.append(open ? "not expanded" : "still expanded") }
        if panel.choreographing { problems.append("motion still running") }
        if panel.choreoStage != .rest { problems.append("stage \(panel.choreoStage)") }
        if panel.contentBlurred { problems.append("content blurred") }
        let target = open ? openWidth : folded.width
        if abs(panel.visibleRect.width - target) > 1.5 { problems.append("width \(Int(panel.visibleRect.width)) not \(Int(target))") }
        if let shell = panel.hosting?.clickRegion.shellRect, shell != panel.visibleRect {
            problems.append("click region \(shell) != drawn shell \(panel.visibleRect)")
        }
        return problems
    }

    panel.setPointerInside(true)
    try await Task.sleep(for: .milliseconds(30))
    expect(panel.isPeeking && !panel.contentBlurred && panel.choreoStage == .rest, "\(name): hover peeks at once, no blur, no press")
    try await settle(400)
    panel.setPointerInside(false)
    try await settle()
    expect(!panel.isPeeking && abs(panel.visibleRect.width - folded.width) < 2, "\(name): and folds again")

    func snapshots(_ frames: [(Double, String)], _ action: () -> Void, reverse: (Double, () -> Void)? = nil) async throws {
        panel.setPointerInside(false)
        var pending = frames
        let started = Date()
        var reversed = reverse == nil
        action()
        while let next = pending.first {
            let t = Date().timeIntervalSince(started)
            if !reversed, let reverse, t >= reverse.0 { reverse.1(); reversed = true }
            if t >= next.0 {
                pending.removeFirst()
                let crop = CGRect(x: 0, y: 0, width: panel.expandedSize.width, height: min(panel.expandedSize.height, 260))
                try panel.snapshotHost(to: directory.appendingPathComponent("\(name)-\(next.1).png"), crop: crop)
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        try await settle()
    }
    try await snapshots(reduced ? [(0.05, "open-start"), (0.3, "open-end")]
                        : [(0.05, "open-1"), (0.12, "open-2"), (0.25, "open-3"), (0.6, "open-4-sharp")]) { panel.expand() }
    try await snapshots(reduced ? [] : [(0.04, "close-1"), (0.1, "close-2"), (0.5, "close-3-sharp")]) { panel.collapse() }
    if !reduced {
        try await snapshots([(0.12, "reverse-open-1"), (0.18, "reverse-open-2"), (0.3, "reverse-open-3")], { panel.expand() },
                            reverse: (0.1, { panel.collapse() }))
        panel.expand()
        try await settle(1200)
        try await snapshots([(0.07, "reverse-close-1"), (0.13, "reverse-close-2"), (0.3, "reverse-close-3")], { panel.collapse() },
                            reverse: (0.05, { panel.expand() }))
        panel.collapse()
        try await settle()
    }

    if !reduced {
        panel.choreographyEnabled = false
        let started = Date()
        panel.expand()
        var last = Date().timeIntervalSince(started), gap = last
        while last < 1.2 {
            try await Task.sleep(for: .milliseconds(4))
            let t = Date().timeIntervalSince(started)
            gap = max(gap, t - last); last = t
        }
        print(String(format: "NOTE: %@ baseline longest main-thread gap while opening: %.0f ms", name, gap * 1000))
        panel.collapse()
        try await settle()
        panel.choreographyEnabled = true
        if gap > choreoBaselineStallLimit { return gap }
    }

    let open = try await record(1.4) { panel.expand() }
    print("NOTE: \(name) expand: \(describe(open.frames, from: open.start))")
    let openMoves = moves(open.frames, from: folded.size)
    let openProblems = restProblems(open: true)
    expect(openProblems.isEmpty, "\(name): the panel ends open at \(Int(panel.visibleRect.width)) pt, sharp, at rest, click region = drawn shell \(openProblems)")
    if reduced {
        let between = open.frames.filter { $0.rect.width > folded.width + 2 && $0.rect.width < openWidth - 2 }
        expect(between.isEmpty && open.frames.allSatisfy { !$0.blurred },
               "\(name): Reduce Motion opens with no in-between size (\(between.count) frames) and no blur")
    } else {
        let first = firstMove(open, from: folded.size)
        print("NOTE: \(name) expand first move \(first.map { "\($0.ms) ms after \($0.refreshes) refreshes" } ?? "never")")
        expect(first.map(startsOnTime) == true && (openMoves.first?.rect.width ?? 0) > folded.width + 0.5,
               "\(name): the drawn width grows \(first.map { "\($0.ms) ms after expand(), by refresh \($0.refreshes)" } ?? "never") (target 20 ms, limit \(Int(choreoStartLimit * 1000)) ms)")
        let middle = open.frames.filter { (0.3...0.7).contains(progress($0.rect)) }
        expect(!middle.isEmpty && middle.allSatisfy(\.blurred),
               "\(name): the content is blurred mid-way through the unfold (\(middle.filter(\.blurred).count) of \(middle.count) frames at 30–70 %)")
        let back = zip(openMoves, openMoves.dropFirst()).first { $1.rect.width < $0.rect.width - 0.5 && progress($1.rect) < 0.9 }
        expect(back == nil, "\(name): the unfold never steps back before it nears the open width (no press or hold beat)")
    }
    try await captureNativeWindow(window, to: directory.appendingPathComponent("\(name)-open.png"),
                                  crop: CGRect(x: 0, y: 0, width: panel.expandedSize.width, height: 200))
    let openSize = panel.visibleRect.size

    let close = try await record(1.4) { panel.collapse() }
    print("NOTE: \(name) collapse: \(describe(close.frames, from: close.start))")
    let closeMoves = moves(close.frames, from: openSize)
    let closeProblems = restProblems(open: false)
    expect(closeProblems.isEmpty, "\(name): the panel ends folded at \(Int(panel.visibleRect.width)) pt, sharp, at rest, click region = drawn shell \(closeProblems)")
    if reduced {
        let between = close.frames.filter { $0.rect.width > folded.width + 2 && $0.rect.width < openWidth - 2 }
        expect(between.isEmpty && close.frames.allSatisfy { !$0.blurred },
               "\(name): Reduce Motion folds with no in-between size (\(between.count) frames) and no blur")
    } else {
        let first = firstMove(close, from: openSize)
        print("NOTE: \(name) collapse first move \(first.map { "\($0.ms) ms after \($0.refreshes) refreshes" } ?? "never")")
        expect(first.map(startsOnTime) == true && (closeMoves.first?.rect.width ?? .infinity) < openSize.width - 0.5,
               "\(name): the drawn width shrinks \(first.map { "\($0.ms) ms after collapse(), by refresh \($0.refreshes)" } ?? "never") (target 20 ms, limit \(Int(choreoStartLimit * 1000)) ms)")
        let middle = close.frames.filter { (0.3...0.7).contains(progress($0.rect)) }
        expect(!middle.isEmpty && middle.allSatisfy(\.blurred),
               "\(name): the content is blurred mid-way through the collapse (\(middle.filter(\.blurred).count) of \(middle.count) frames at 30–70 %)")
        let firstFold = closeMoves.first { progress($0.rect) < 0.9 }.map { $0.t - close.start }
        expect(firstFold.map { $0 <= 0.08 } == true,
               "\(name): the collapse folds below 90 % at \(firstFold.map { "\(Int($0 * 1000)) ms" } ?? "never") (no shrink-and-hold)")
    }

    if !reduced {
        for (label, expanding) in [("expand→collapse", true), ("collapse→expand", false)] {
            if !expanding { panel.expand(); try await settle(1400) }
            let from = panel.visibleRect.size
            let run = try await recordReversal({ expanding ? panel.expand() : panel.collapse() },
                                               at: { expanding ? $0 >= 0.4 : $0 <= 0.6 },
                                               reverse: { expanding ? panel.collapse() : panel.expand() })
            guard let call = run.call else {
                expect(false, "\(name): reversal \(label): the drawn width never reached \(expanding ? "40" : "60") %")
                continue
            }
            let old: CGFloat = expanding ? 1 : -1
            let lastBefore = run.frames.last { $0.t < call }
            let atCall = progress(lastBefore?.rect ?? .zero)
            let start = lastBefore?.rect.width ?? from.width
            let after = moves(run.frames.filter { $0.t >= call }, from: lastBefore?.rect.size ?? from)
            let carried = (after.first?.rect.width ?? start) - start
            var onward = 0
            var previous = start
            for frame in after {
                guard (frame.rect.width - previous) * old > 0 else { break }
                onward += 1; previous = frame.rect.width
            }
            let turned = after.dropFirst(onward).contains { ($0.rect.width - previous) * old < 0 }
            let all = steps(run.frames)
            let prior = all.filter { $0.t < call && $0.t >= call - 0.05 }
            let beforeW = prior.map(\.w).max() ?? 0, beforeH = prior.map(\.h).max() ?? 0
            let afterSteps = all.filter { $0.t >= call }
            let afterW = afterSteps.map(\.w).max() ?? 0, afterH = afterSteps.map(\.h).max() ?? 0
            let limitW = max(2 * beforeW, 1), limitH = max(2 * beforeH, 1)
            let problems = restProblems(open: !expanding)
            let midAfter = run.frames.filter { $0.t >= call && (0.25...0.75).contains(progress($0.rect)) }
            let blurHeld = !midAfter.isEmpty && midAfter.allSatisfy(\.blurred)
            print("NOTE: \(name) reversal \(label) at \(Int(atCall * 100)) %: \(describe(run.frames, from: call))")
            expect(prior.count >= 2 && carried * old > 0 && onward >= 1 && turned
                   && afterW <= limitW && afterH <= limitH && blurHeld && problems.isEmpty,
                   String(format: "%@: reversal %@ called at %.0f %%: kept moving the old way %d frame(s) (%+.1f pt), turned %@; largest step after %.1f × %.1f pt ≤ 2 × the 50 ms before (%.1f × %.1f pt, %d steps); blurred through the turn %d of %d mid-way frames; settled %@, sharp, at rest %@",
                          name, label, atCall * 100, onward, carried, turned ? "yes" : "no", afterW, afterH, beforeW, beforeH,
                          prior.count, midAfter.filter(\.blurred).count, midAfter.count, expanding ? "folded" : "open",
                          problems.description))
        }

        if let host = panel.hosting {
            if panel.isExpanded { panel.collapse(); try await settle(1200) }
            panel.setPointerInside(false)
            panel.drawnFrames = []
            let started = CACurrentMediaTime()
            panel.expand()
            let foldedRegion = NotchClickRegion(shellRect: folded)
            var sample: (r: CGRect, inside: Bool, below: Bool)?
            while sample == nil, CACurrentMediaTime() - started < 1.5 {
                if let r = panel.drawnFrames?.last?.rect, progress(r) > 0.5, r.height < panel.openShellSize.height - 6,
                   r.maxY + 8 < host.bounds.height {
                    let inside = CGPoint(x: r.midX, y: r.maxY - 4), below = CGPoint(x: r.midX, y: r.maxY + 6)
                    if !foldedRegion.isOnShell(inside) {
                        sample = (r, host.hitTest(host.convert(inside, to: host.superview)) != nil,
                                  host.hitTest(host.convert(below, to: host.superview)) != nil)
                        break
                    }
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            panel.drawnFrames = nil
            expect(sample.map { $0.inside && !$0.below } == true,
                   "\(name): mid-unfold the hosting view's hit test follows the drawn shell \(sample.map { "(at \(Int(progress($0.r) * 100)) %, \(Int($0.r.width))×\(Int($0.r.height)) pt: inside \($0.inside ? "hit" : "missed"), below \($0.below ? "hit" : "passed through"))" } ?? "(no mid-way sample below the open height)")")
            try await settle(1400)
            panel.collapse()
            try await settle(1200)
        }

        panel.expand()
        try await Task.sleep(for: .milliseconds(45))
        panel.collapse()
        try await Task.sleep(for: .milliseconds(45))
        panel.expand()
        try await settle(1400)
        let toggled = restProblems(open: true)
        expect(toggled.isEmpty, "\(name): rapid toggles settle on the last request (open) \(toggled)")
        panel.collapse()
        try await settle(1200)
    }

    let center = CGPoint(x: folded.midX, y: folded.minY + folded.height / 2)
    func mouse(_ type: NSEvent.EventType) {
        let location = NSPoint(x: center.x, y: window.frame.height - center.y)
        if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            window.sendEvent(event)
        }
    }
    mouse(.leftMouseDown)
    try await settle(450)
    if reduced {
        expect(panel.choreoStage == .rest && abs(panel.visibleRect.height - folded.height) < 1, "\(name): Reduce Motion: no press look while held")
        mouse(.leftMouseUp)
    } else {
        let pressed = panel.visibleRect.size
        expect(panel.choreoStage == .press && pressed.height >= folded.height * 1.2 && pressed.width >= folded.width * 1.02 && !panel.isExpanded,
               "\(name): held 0.45 s, the notch stays pressed (\(Int(folded.width))×\(Int(folded.height)) → \(Int(pressed.width))×\(Int(pressed.height)) pt), not open")
        try await captureNativeWindow(window, to: directory.appendingPathComponent("\(name)-held.png"),
                                      crop: CGRect(x: max(0, folded.midX - 200), y: 0, width: 400, height: 80))
        let release = try await record(1.2) { mouse(.leftMouseUp) }
        print("NOTE: \(name) release: \(describe(release.frames, from: release.start))")
        let released = moves(release.frames, from: pressed)
        let first = released.first
        let laterStep = steps(Array(released.prefix(4))).map { max($0.w, $0.h) }.max() ?? 0
        let firstStep = first.map { max(abs($0.rect.width - pressed.width), abs($0.rect.height - pressed.height)) } ?? .infinity
        expect(first.map { $0.rect.width >= pressed.width - 1 && $0.rect.height >= pressed.height - 1 && $0.t - release.start <= choreoStartLimit } == true
               && firstStep <= max(2 * laterStep, 2),
               String(format: "%@: the release springs on from the pressed size: first frame %@ at %.0f ms, step %.1f pt (next steps up to %.1f pt)",
                      name, first.map { "\(Int($0.rect.width))×\(Int($0.rect.height))" } ?? "none",
                      ((first?.t ?? release.start) - release.start) * 1000, firstStep, laterStep))
    }
    try await settle(600)
    expect(panel.isExpanded && !panel.contentBlurred, "\(name): the click on the folded notch opened the panel")
    panel.collapse()
    try await settle(1200)

    if !reduced {
        panel.pressBegan(at: center)
        expect(panel.choreoStage == .press, "\(name): a press shows the press look")
        panel.pressEnded()
        try await settle(400)
        expect(panel.choreoStage == .rest && !panel.contentBlurred && abs(panel.visibleRect.height - folded.height) < 1,
               "\(name): released without opening, it springs back")
    }
    if !checks.failures.isEmpty {
        throw PanelCheckError.failed("\(name): \(checks.failures.count) expectation(s) failed: \(checks.failures.joined(separator: "; "))")
    }
    return nil
}
