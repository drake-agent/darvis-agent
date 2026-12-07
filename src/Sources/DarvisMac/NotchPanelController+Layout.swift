import AppKit
import SwiftUI
import Observation
import DarvisCore
import DarvisUI

extension NotchPanelController {

    static let stripFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)  // design-ok:
    static let stripTextLimit: CGFloat = 420

    static func stripWidth(text: String, hardwareWidth: CGFloat, failed: Bool = false) -> CGFloat {
        if hardwareWidth > 0 {
            return wingedWidth(hardwareWidth: hardwareWidth, left: cameraFaceWing,
                               right: wingGap + wingWidth(AnswerStrip.wing(for: text, measuredWidth: textWidth(text), failed: failed)) + stripTrailing)
        }
        let mark = failed ? textWidth(AnswerStrip.failedMark) + 4 : 0
        return max(164, stripTextLeading(width: 0, hardwareWidth: 0) + stripMeasure(text) + mark + stripTrailing)
    }

    static func stripMeasure(_ text: String) -> CGFloat { min(textWidth(text), stripTextLimit) }
    static func textWidth(_ text: String) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: stripFont]).size().width)
    }

    static let stripShoulder: CGFloat = 16
    static let stripTrailing: CGFloat = stripShoulder + 12
    static let stripFaceCenter: CGFloat = stripShoulder + 4 + 12

    static let cameraFaceCenter: CGFloat = 28
    static let cameraFaceWing: CGFloat = 56
    static let wingGap: CGFloat = 10
    static let wingFaceGap: CGFloat = 8

    static func wingedWidth(hardwareWidth: CGFloat, left: CGFloat, right: CGFloat) -> CGFloat {
        hardwareWidth + 2 * max(cameraFaceWing, left, right)
    }

    static func wingWidth(_ wing: AnswerStrip.Wing) -> CGFloat {
        switch wing {
        case .text(let text, let failed):
            return (failed ? textWidth(AnswerStrip.failedMark) + 4 : 0) + textWidth(text)
        case .clipped(_, let failed):
            return (failed ? textWidth(AnswerStrip.failedMark) + 4 : 0) + AnswerStrip.wingTextLimit
        }
    }

    static func stripTextLeading(width: CGFloat, hardwareWidth: CGFloat) -> CGFloat {
        hardwareWidth > 0 ? (width + hardwareWidth) / 2 + wingGap : stripFaceCenter + 12 + 10
    }
    var stripTextLeading: CGFloat { Self.stripTextLeading(width: size.width, hardwareWidth: hardwareNotchWidth) }
    var stripWing: AnswerStrip.Wing? {
        guard hardwareNotchWidth > 0, let strip else { return nil }
        return AnswerStrip.wing(for: strip.text, measuredWidth: Self.textWidth(strip.text), failed: strip.failed)
    }
    var stripTextWidth: CGFloat {
        if let stripWing { return Self.wingWidth(stripWing) }
        guard let strip else { return 0 }
        let mark = strip.failed ? Self.textWidth(AnswerStrip.failedMark) + 4 : 0
        return Self.stripMeasure(strip.text) + mark
    }

    var foldedLine: SpeakingRow.Line {
        SpeakingRow.line(breathing: isBreathing, bar: bar != nil, speaking: model?.isSpeaking == true, hovered: speakHover,
                         strip: strip != nil, live: live != nil)
    }
    var shownLive: AgentLiveLine.Line? { foldedLine == .live ? live : nil }
    var shownStrip: AnswerStrip.Line? { foldedLine == .strip ? strip : nil }
    var shownBar: BubbleBar.Bar? { isBreathing ? nil : bar }
    var showsSpeakRow: Bool { isMinimal && foldedLine == .speaking }
    var showsFoldedLine: Bool { isMinimal && (shownStrip != nil || shownLive != nil || shownBar != nil || showsSpeakRow) }
    var showsLiveLine: Bool { isMinimal && shownLive != nil }

    func foldedLineWidth(hardwareWidth: CGFloat) -> CGFloat? {
        if let bar, !isBreathing {
            var width = Self.barWidth(bar, verb: barVerb, hardwareWidth: hardwareWidth)
            if let floor = barFloor, floor.taskID == bar.taskID { width = max(width, floor.width) }
            barFloor = (bar.taskID, width)
            return width
        }
        if showsSpeakRow { return Self.speakRowWidth(hardwareWidth: hardwareWidth, canMute: model?.canMuteSpeech == true) }
        if let strip, !isBreathing { return Self.stripWidth(text: strip.text, hardwareWidth: hardwareWidth, failed: strip.failed) }
        guard let live, !isBreathing else { return nil }
        var width = Self.liveWidth(live, hardwareWidth: hardwareWidth)
        if let floor = liveFloor, floor.taskID == live.taskID { width = max(width, floor.width) }
        liveFloor = (live.taskID, width)
        return width
    }

    static let barButtonFont = NSFont.systemFont(ofSize: DarvisTextSize.callout.value, weight: .semibold)
    static let barButtonHeight: CGFloat = 22
    static let barButtonSpacing: CGFloat = 6
    static let barButtonGap: CGFloat = 12
    static let barWingTextLimit: CGFloat = 260
    static let barRowTextLimit: CGFloat = 360

    static func barButtons(_ bar: BubbleBar.Bar) -> [String] {
        guard bar.phase == .asking else { return [] }
        switch bar.content {
        case .approve, .agentAsk: return ["거절", "허용"]
        case .open: return ["열기"]
        case .running: return ["■ 멈춤", "열기"]
        case .reply(_, let mode, _, _):
            if case .chips(let labels) = mode { return labels }
            return []
        }
    }

    static let replyFieldWidth: CGFloat = 170
    static let replySendSize: CGFloat = 24
    static var replyFieldControlsWidth: CGFloat { replyFieldWidth + barButtonSpacing + replySendSize }
    static let replyWingTextLimit: CGFloat = 220
    static let replyRowTextLimit: CGFloat = 240

    static func isFieldReply(_ bar: BubbleBar.Bar) -> Bool {
        if bar.phase == .asking, case .reply(_, .field, _, _) = bar.content { return true }
        return false
    }

    static func barButtonWidth(_ title: String) -> CGFloat {
        max(40, ceil((title as NSString).size(withAttributes: [.font: barButtonFont]).width) + 20)
    }

    static func barButtonsWidth(_ bar: BubbleBar.Bar) -> CGFloat {
        if isFieldReply(bar) { return replyFieldControlsWidth }
        let titles = barButtons(bar)
        return titles.map(barButtonWidth).reduce(0, +) + barButtonSpacing * CGFloat(max(0, titles.count - 1))
    }

    static func barTextWidth(_ bar: BubbleBar.Bar, verb: String, hardwareWidth: CGFloat) -> CGFloat {
        if bar.content == .running && bar.phase == .asking { return textWidth(verb) + liveTimerGap + liveTimerWidth }
        if case .reply = bar.content, bar.phase == .asking {
            return min(textWidth(BubbleBar.text(bar)), hardwareWidth > 0 ? replyWingTextLimit : replyRowTextLimit)
        }
        return min(textWidth(BubbleBar.text(bar)), hardwareWidth > 0 ? barWingTextLimit : barRowTextLimit)
    }

    static func barWidth(_ bar: BubbleBar.Bar, verb: String, hardwareWidth: CGFloat) -> CGFloat {
        let text = barTextWidth(bar, verb: verb, hardwareWidth: hardwareWidth)
        let buttons = barButtonsWidth(bar)
        if hardwareWidth > 0 {
            let left = cameraFaceCenter + 12 + wingFaceGap + liveGlyphSize + liveSpacing + text + wingGap
            return wingedWidth(hardwareWidth: hardwareWidth, left: left, right: wingGap + buttons + stripTrailing)
        }
        let row = liveGlyphSize + liveSpacing + text + (buttons > 0 ? barButtonGap + buttons : 0)
        return max(164, stripTextLeading(width: 0, hardwareWidth: 0) + row + stripTrailing)
    }

    var barTextWidth: CGFloat { bar.map { Self.barTextWidth($0, verb: barVerb, hardwareWidth: hardwareNotchWidth) } ?? 0 }

    static let speakButtonHit: CGFloat = 28
    static let speakButtonSize: CGFloat = 22
    static let speakButtonSpacing: CGFloat = 2
    static let speakWaveWidth: CGFloat = 26
    static func speakButtonsWidth(canMute: Bool) -> CGFloat {
        let count = CGFloat(SpeakingRow.actions(canMute: canMute).count)
        return speakButtonHit * count + speakButtonSpacing * (count - 1)
    }

    static func speakRowWidth(hardwareWidth: CGFloat, canMute: Bool = true) -> CGFloat {
        let buttons = speakButtonsWidth(canMute: canMute)
        if hardwareWidth > 0 {
            let left = cameraFaceCenter + 12 + wingFaceGap + speakWaveWidth + wingGap
            return wingedWidth(hardwareWidth: hardwareWidth, left: left, right: wingGap + buttons + stripTrailing)
        }
        return max(164, stripTextLeading(width: 0, hardwareWidth: 0) + speakWaveWidth + barButtonGap + buttons + stripTrailing)
    }

    var speakActions: [SpeakingRow.Action] { SpeakingRow.actions(canMute: model?.canMuteSpeech == true) }

    func setSpeakHover(_ inside: Bool) {
        if inside {
            speakLeave?.cancel(); speakLeave = nil
            guard !speakHover else { return }
            speakHover = true
            position()
        } else if speakHover, speakLeave == nil {
            speakLeave = Task { @MainActor [weak self] in
                try? await Task.sleep(for: SpeakingRow.leaveDelay)
                guard !Task.isCancelled, let self else { return }
                self.speakLeave = nil
                self.endSpeakHover()
                self.position()
            }
        }
    }

    func endSpeakHover() {
        speakLeave?.cancel(); speakLeave = nil
        if speakHover { speakHover = false }
    }

    func speakButtonsChanged() {
        guard showsSpeakRow else { return }
        position()
    }

    func speakingChanged() {
        guard model?.isSpeaking != true, speakHover else { return }
        endSpeakHover()
        position()
    }

    func setSpeakPointerInside(_ inside: Bool) { setPointerInside(inside) }

    func speakAction(_ action: SpeakingRow.Action) {
        speakHook?(action)
        guard let model else { return }
        switch action {
        case .mute: model.toggleSpeechMute()
        case .stop:
            model.stopSpeaking()
            endSpeakHover()
            position()
        case .replay: model.replayLastAnswer()
        }
    }

    static let liveTimerFont = NSFont.monospacedDigitSystemFont(ofSize: DarvisTextSize.callout.value, weight: .medium)
    static let liveGlyphSize: CGFloat = 15
    static let liveSpacing: CGFloat = 6
    static let liveTimerGap: CGFloat = 12
    static var liveTimerWidth: CGFloat { ceil(("88:88" as NSString).size(withAttributes: [.font: liveTimerFont]).width) }

    static func liveCountsWidth(_ line: AgentLiveLine.Line) -> CGFloat {
        guard let added = line.added, let removed = line.removed else { return 0 }
        let font = NSFont.monospacedDigitSystemFont(ofSize: DarvisTextSize.callout.value, weight: .semibold)
        let runs = ["+\(added)", "−\(removed)"].map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
        return runs.reduce(0, +) + 4 + liveSpacing
    }

    static let liveWingTextLimit: CGFloat = 150

    static func liveContentWidth(_ line: AgentLiveLine.Line) -> CGFloat {
        liveGlyphSize + liveSpacing + stripMeasure(line.text) + liveCountsWidth(line) + liveTimerGap + liveTimerWidth
    }

    static func liveWingTextWidth(_ line: AgentLiveLine.Line) -> CGFloat {
        min(textWidth(line.text), liveWingTextLimit)
    }

    static func liveWidth(_ line: AgentLiveLine.Line, hardwareWidth: CGFloat) -> CGFloat {
        if hardwareWidth > 0 {
            let left = cameraFaceCenter + 12 + wingFaceGap + liveGlyphSize + liveSpacing + liveWingTextWidth(line) + wingGap
            let right = wingGap + liveCountsWidth(line) + liveTimerWidth + stripTrailing
            return wingedWidth(hardwareWidth: hardwareWidth, left: left, right: right)
        }
        return max(164, stripTextLeading(width: 0, hardwareWidth: 0) + liveContentWidth(line) + stripTrailing)
    }

    var liveContentWidth: CGFloat {
        hardwareNotchWidth > 0 ? (size.width - hardwareNotchWidth) / 2
            : size.width - Self.stripTextLeading(width: 0, hardwareWidth: 0) - Self.stripTrailing
    }
    var liveLeading: CGFloat { hardwareNotchWidth > 0 ? 0 : Self.stripTextLeading(width: 0, hardwareWidth: 0) }

    func syncLiveLine() {
        guard let model else { return }
        if let thoughtLine { liveTimer?.cancel(); liveTimer = nil; setLive(thoughtLine); return }
        let mode = AgentLiveLine.Mode.stored
        let next = AgentLiveLine.line(in: model.tasks, mode: mode)
        liveTimer?.cancel(); liveTimer = nil
        if next == nil, let current = live, mode != .bubble,
           let task = model.tasks.first(where: { $0.id == current.taskID }), task.status == .completed || task.status == .failed,
           AnswerStrip.setting.value(), strip == nil {
            liveTimer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self else { return }
                self.liveTimer = nil
                self.setLive(nil)
            }
            return
        }
        setLive(next)
        if mode == .brief, let next {
            let left = AgentLiveLine.briefWindow - Date().timeIntervalSince(next.startedAt)
            liveTimer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(max(0.05, left)))
                guard !Task.isCancelled, let self else { return }
                self.liveTimer = nil
                self.syncLiveLine()
            }
        }
    }

    func setThoughtRecording(_ id: UUID?, startedAt: Date = Date(), meeting: Bool = false) {
        thoughtNoteTimer?.cancel(); thoughtNoteTimer = nil
        thoughtIsMeeting = id != nil && meeting
        thoughtLine = id.map { AgentLiveLine.recording(id: $0, startedAt: startedAt) }
        if thoughtLine == nil, live?.thought != nil { live = nil; liveFloor = nil }
        syncLiveLine()
        position()
    }

    func showThoughtNote(_ id: UUID, text: String, failed: Bool) {
        guard thoughtLine?.recording != true else { return }
        thoughtNoteTimer?.cancel()
        thoughtLine = AgentLiveLine.thoughtNote(id: id, text: text, failed: failed)
        syncLiveLine()
        position()
        thoughtNoteTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.thoughtNoteDuration)
            guard !Task.isCancelled, let self, self.thoughtLine?.taskID == id, self.thoughtLine?.recording != true else { return }
            self.thoughtNoteTimer = nil
            self.thoughtLine = nil
            if self.live?.thought != nil { self.live = nil; self.liveFloor = nil }
            self.syncLiveLine()
            self.position()
        }
    }
    static let thoughtNoteDuration: Duration = .seconds(8)

    private func setLive(_ line: AgentLiveLine.Line?) {
        guard line != live else { return }
        if line == nil || line?.taskID != live?.taskID { liveFloor = nil }
        live = line
        position()
    }

    func offerAnswerStrip() {
        guard let model, let line = AnswerStrip.latest(in: ResultCard.announced(model.tasks, mode: ResultCard.mode), shown: stripShown) else { return }
        stripShown.insert(line.taskID)
        guard AnswerStrip.setting.value(), isVisible, isMinimal else { return }
        if notchShowsStrip { stripTaken.insert(line.taskID) }
        stripTask?.cancel()
        dropWaitingStrip()
        stripWaiting = line.taskID
        stripTask = Task { @MainActor [weak self] in
            while self?.breath != nil || self?.bar != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(40)) }
            guard let self, !Task.isCancelled else { return }
            guard self.isVisible, self.isMinimal, AnswerStrip.setting.value() else { self.dropWaitingStrip(); return }
            self.stripWaiting = nil
            if !self.notchShowsStrip { self.handStripToCard(line.taskID) }
            self.strip = line; self.position()
            try? await Task.sleep(for: AnswerStrip.duration)
            guard !Task.isCancelled else { return }
            self.stripTask = nil
            self.strip = nil
            if self.live != nil { self.liveTimer?.cancel(); self.liveTimer = nil }
            self.syncLiveAfterStrip()
        }
    }

    private func syncLiveAfterStrip() {
        if let live, let model, AgentLiveLine.task(in: model.tasks)?.id != live.taskID { self.live = nil; liveFloor = nil }
        syncLiveLine()
        position()
    }

    func endStrip() {
        stripTask?.cancel(); stripTask = nil
        dropWaitingStrip()
        if strip != nil { strip = nil }
    }

    private func dropWaitingStrip() {
        guard let id = stripWaiting else { return }
        stripWaiting = nil
        handStripToCard(id)
    }

    private func handStripToCard(_ id: UUID) {
        guard stripTaken.remove(id) != nil else { return }
        if let tasks = model?.tasks, let task = tasks.first(where: { $0.id == id }), task.kind.isCodingAgent,
           !CodingFanIn.grouped(task, in: tasks) { showResultCard(for: task) }
    }

    func openStrip() {
        if strip == nil, let line = shownLive, let mark = line.thought {
            if let note = boardNote, line.taskID == note.id { note.open(); return }
            if mark == .recording { onStopThought?() } else { onOpenThought?(line.taskID) }
            return
        }
        guard let id = strip?.taskID ?? shownLive?.taskID else { expand(); return }
        openTask(id)
    }

    func updateVisibleRect(_ rect: CGRect) {
        costProbe?(.geometryReport)
        visibleRect = rect
        if satellitesFollowShell { setSatelliteNotchRect(rect) }
        motionFrames?.append(rect)
        drawnFrames?.append(NotchDrawnFrame(t: CACurrentMediaTime(), rect: rect, blurred: contentBlurred))
        hosting?.clickRegion.shellRect = rect
        updateMouseAccess()
    }

    func setSatellitesFollowShell(_ follow: Bool) {
        satellitesFollowShell = follow
        if follow { setSatelliteNotchRect(visibleRect) }
    }

    private func setSatelliteNotchRect(_ rect: CGRect) {
        guard satelliteNotchRect != rect else { return }
        satelliteNotchRect = rect
        costProbe?(.observedWrite)
    }

    static let satelliteGap: CGFloat = 6
    var satelliteDiameter: CGFloat { max(18, min(26, foldedHeight - 4)) }

    static func satelliteCenter(notch: CGRect, diameter: CGFloat, side: CGFloat, progress: Double, foldedHeight: CGFloat) -> CGPoint {
        let edge = side < 0 ? notch.minX : notch.maxX
        let inside = edge - side * diameter / 2
        let outside = edge + side * (satelliteGap + diameter / 2)
        let y = min(notch.height, foldedHeight) / 2
        return CGPoint(x: inside + (outside - inside) * progress, y: notch.minY + y)
    }

    private var satelliteRects: [CGRect] { satelliteFrames.values.sorted { $0.minX < $1.minX } }

    func setSatelliteFrame(_ frame: CGRect?, side: CGFloat) {
        guard satelliteFrames[side] != frame else { return }
        satelliteFrames[side] = frame
        hosting?.clickRegion.bubbleRects = satelliteRects
        updateMouseAccess()
    }

    func hitTest(_ point: CGPoint) -> (chrome: Bool, shell: Bool) {
        (hosting?.isOnChrome(point) ?? false, hosting?.isOnShell(point) ?? false)
    }
    var satelliteHitRects: [CGRect] { satelliteRects }

    func openTask(_ id: UUID) {
        selectedTaskID = id
        if resultCard.card?.taskID == id { resultCard.dismiss(animated: false) }
        openConversation()
    }

    func syncResultCard() {
        guard let model else { return }
        let now = ResultCard.statuses(model.tasks), reviews = ResultCard.reviewStates(model.tasks), unjudged = ResultCard.unjudged(model.tasks)
        let reviewedBefore = seenReviewStates, unjudgedBefore = seenUnjudged, mode = ResultCard.mode
        defer { seenAgentStatuses = now; seenReviewStates = reviews; seenUnjudged = unjudged }
        if let refreshed = ResultCard.refreshed(resultCard.card, in: model.tasks) { resultCard.update(refreshed) }
        var showedSingle = false
        if let previous = seenAgentStatuses {
            let own = ResultCard.ungrouped(model.tasks, in: model.tasks)
            let judged = ResultCard.judged(in: own, previous: unjudgedBefore, mode: mode)
            for task in judged where task.attention?.kind == .spot { spotWaiting.insert(task.id) }
            if let task = ResultCard.finished(in: own, previous: previous, mode: mode).last {
                showedSingle = showResultCard(for: task)
            } else if let task = judged.last(where: { $0.id != resultCard.card?.taskID }) {
                showedSingle = showResultCard(for: task, afterReview: true)
                if showedSingle { spotWaiting.remove(task.id) }
            } else if let task = ResultCard.reviewed(in: own, previous: reviewedBefore, mode: mode).last(where: { $0.id != resultCard.card?.taskID }) {
                showedSingle = showResultCard(for: task, afterReview: true)
            }
        }
        syncFanInSummary(model.tasks, after: showedSingle)
    }

    func syncFanInSummary(_ tasks: [TaskRecord], after single: Bool = false) {
        let waiting = ResultCard.summaries(in: tasks).filter { !fanInHandled.contains($0.turn) }
        guard let group = waiting.first else { syncCompareSummary(tasks, after: single); return }
        if swallowQuietFanIn(group, hasMore: waiting.count > 1, tasks: tasks, after: single) { return }
        guard ResultCard.enabled else {
            for group in waiting { fanInHandled.insert(group.turn); onFanInShown?(group.turn) }
            return
        }
        guard ResultCard.shows(enabled: true, panelVisible: isVisible, panelExpanded: isExpanded) else { return }
        if single || resultCard.card?.isSummary == true {
            fanInRetry?.cancel()
            fanInRetry = Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: self.resultCard.duration + .seconds(1))
                guard !Task.isCancelled, let tasks = self.model?.tasks else { return }
                self.syncFanInSummary(tasks)
            }
            return
        }
        fanInHandled.insert(group.turn)
        let card = ResultCard.Card(group: group, turnExists: tasks.contains { $0.id == group.turn })
        let screen = panel?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        resultCard.show(card, on: screen, reduceMotion: reducesMotion) { [weak self] id in self?.openTask(id) }
        onFanInShown?(group.turn)
    }

    func syncCompareSummary(_ tasks: [TaskRecord], after single: Bool = false) {
        let waiting = CompareRun.groups(tasks).filter { $0.awaitsCard && !compareHandled.contains($0.id) }
        guard let run = waiting.first else { return }
        guard ResultCard.enabled else {
            for run in waiting { compareHandled.insert(run.id); onCompareShown?(run.id) }
            return
        }
        guard ResultCard.shows(enabled: true, panelVisible: isVisible, panelExpanded: isExpanded) else { return }
        if single || resultCard.card?.isSummary == true {
            fanInRetry?.cancel()
            fanInRetry = Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: self.resultCard.duration + .seconds(1))
                guard !Task.isCancelled, let tasks = self.model?.tasks else { return }
                self.syncFanInSummary(tasks)
            }
            return
        }
        compareHandled.insert(run.id)
        let card = ResultCard.Card(compare: run, turnExists: tasks.contains { $0.id == run.turn })
        let screen = panel?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        resultCard.show(card, on: screen, reduceMotion: reducesMotion) { [weak self] id in self?.openTask(id) }
        onCompareShown?(run.id)
    }

    @discardableResult
    private func showResultCard(for task: TaskRecord, afterReview: Bool = false) -> Bool {
        guard ResultCard.shows(enabled: ResultCard.enabled, panelVisible: isVisible, panelExpanded: isExpanded,
                               stripShowsTask: !afterReview && stripTakes(task)) else { return false }
        let screen = panel?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        resultCard.show(ResultCard.Card(task), on: screen, reduceMotion: reducesMotion, onOpen: { [weak self] id in
            self?.openTask(id)
        }, onAnswer: { [weak self] id, answer in
            self?.answerSpot(id, answer)
        })
        return true
    }

    func showWaitingSpot() {
        guard let model, !spotWaiting.isEmpty else { return }
        let asking = model.tasks.filter { spotWaiting.contains($0.id) && $0.attention?.kind == .spot && $0.attention?.answer == nil }
        spotWaiting = Set(asking.map(\.id))
        guard resultCard.card == nil, let task = asking.last, showResultCard(for: task, afterReview: true) else { return }
        spotWaiting.remove(task.id)
    }

    func answerSpot(_ id: UUID, _ answer: AttentionVerdict.Answer) {
        onSpotAnswer?(id, answer)
        guard answer == .problem else { return }
        openTask(id)
        model?.focusComposer()
    }

    private func stripTakes(_ task: TaskRecord) -> Bool {
        if stripTaken.contains(task.id) { return true }
        guard let model, !stripShown.contains(task.id), AnswerStrip.setting.value(), isVisible, isMinimal, notchShowsStrip else { return false }
        return AnswerStrip.latest(in: ResultCard.announced(model.tasks, mode: ResultCard.mode), shown: stripShown)?.taskID == task.id
    }

    func bubbleClicked(_ id: UUID, side: CGFloat) {
        guard BubbleBar.enabled, isVisible, isMinimal, let model, let task = model.tasks.first(where: { $0.id == id }),
              let found = BubbleBar.bar(for: task, side: side > 0 ? 1 : -1) else { openTask(id); return }
        var next = found
        if next.content == .running, model.isStopping(task) { next.phase = .stopping }
        presentBar(next, idleTimeout: nil)
    }

    func bubbleAskClicked(_ ask: AgentInbox.Ask) {
        guard BubbleBar.enabled, isVisible, isMinimal, let found = BubbleBar.bar(for: ask) else {
            expand()
            return
        }
        presentBar(found, idleTimeout: nil)
    }

    func offerDecisionAutoPeek(now: Date = Date()) {
        guard BubbleBar.enabled, BubbleBar.autoPeekEnabled,
              isVisible, isMinimal, !isTuckedAway, !coveredByCall,
              bar == nil, strip == nil, !showsSpeakRow,
              let model, !model.isSpeaking, !model.isListening, !model.callLive else { return }

        if let ask = AgentInboxModel.shared.asks.first(where: { $0.expiresAt > now }),
           let found = BubbleBar.bar(for: ask, now: now) {
            let key = "ask:\(ask.id):\(ask.digest)"
            if autoPeekedKeys.insert(key).inserted {
                presentBar(found, idleTimeout: BubbleBar.autoPeekTimeout)
            }
            return
        }

        if let task = model.tasks.last(where: { DecisionTray.taskNeedsHuman($0, now: now) }),
           let found = BubbleBar.bar(for: task, side: -1) {
            switch found.content {
            case .approve(_, let approvalID, let digest):
                let key = "task-approval:\(task.id.uuidString):\(approvalID.uuidString):\(digest ?? "")"
                if autoPeekedKeys.insert(key).inserted {
                    presentBar(found, idleTimeout: BubbleBar.autoPeekTimeout)
                }
            case .reply(_, _, let inputID, let questionID):
                let key = "task-reply:\(task.id.uuidString):\(inputID.uuidString):\(questionID)"
                if autoPeekedKeys.insert(key).inserted {
                    presentBar(found, idleTimeout: BubbleBar.autoPeekTimeout)
                }
            case .open, .running, .agentAsk:
                break
            }
        }
    }

    private func presentBar(_ next: BubbleBar.Bar, idleTimeout: Duration?) {
        endStrip()
        hoverExit?.cancel(); isPeeking = false
        clearBar()
        barCustomIdleTimeout = idleTimeout
        bar = next
        position()
        panel?.refusesKey = true
        panel?.giveBackKey()
        if barKeyMonitor == nil {
            barKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                MainActor.assumeIsolated { self?.barEscape() }
            }
        }
        if barLocalKeyMonitor == nil {
            barLocalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                let folded = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.bar != nil else { return false }
                    self.barEscape()
                    return true
                }
                return folded ? nil : event
            }
        }
        touchBar()
    }

    func barEscape() {
        guard bar != nil else { return }
        closeBar()
    }

    func closeBar() {
        guard bar != nil else { return }
        clearBar()
        syncLiveLine()
        position()
        returnKeyFocus()
    }

    private func returnKeyFocus() {
        guard isVisible, !isExpanded else { return }
        panel?.giveBackKey()
    }

    func clearBar() {
        barIdle?.cancel(); barIdle = nil
        barLeave?.cancel(); barLeave = nil
        barDone?.cancel(); barDone = nil
        barFloor = nil
        barCustomIdleTimeout = nil
        if replyTyping { replyTyping = false }
        if !replyText.isEmpty { replyText = "" }
        if let barKeyMonitor { NSEvent.removeMonitor(barKeyMonitor); self.barKeyMonitor = nil }
        if let barLocalKeyMonitor { NSEvent.removeMonitor(barLocalKeyMonitor); self.barLocalKeyMonitor = nil }
        panel?.refusesKey = false
        if bar != nil { bar = nil }
    }

    var clicksTakeKey: Bool {
        get { panel?.clicksTakeKey ?? false }
        set { panel?.clicksTakeKey = newValue }
    }

    func clickedElsewhere(windowNumber: Int, fromCheck: Bool = false) {
        guard bar != nil, fromCheck || !ignoresSystemPointer, windowNumber != panel?.windowNumber else { return }
        closeBar()
    }
    var windowNumber: Int { panel?.windowNumber ?? -1 }

    func touchBar() {
        barTouchedAt = Date()
        barIdle?.cancel()
        let timeout = replyTyping ? BubbleBar.typingIdleTimeout : (barCustomIdleTimeout ?? BubbleBar.idleTimeout)
        barIdle = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.closeBar()
        }
    }

    func setBarPointerInside(_ inside: Bool) {
        guard bar != nil else { return }
        if inside {
            barLeave?.cancel(); barLeave = nil
            if Date().timeIntervalSince(barTouchedAt) > 0.5 { touchBar() }
        } else if barLeave == nil, !replyTyping {
            barLeave = Task { @MainActor [weak self] in
                try? await Task.sleep(for: BubbleBar.leaveTimeout)
                guard !Task.isCancelled else { return }
                self?.barLeave = nil
                self?.closeBar()
            }
        }
    }

    func syncBar() {
        guard let bar, let model else { return }
        let task = model.tasks.first(where: { $0.id == bar.taskID })
        guard let next = BubbleBar.synced(bar, task: task, asks: AgentInboxModel.shared.asks, stopping: task.map(model.isStopping) ?? false) else { closeBar(); return }
        if next != bar { self.bar = next; position(); touchBar() }
    }

    var barVerb: String {
        guard let bar, let task = model?.tasks.first(where: { $0.id == bar.taskID }) else { return "" }
        return AgentLiveLine.line(for: task).verb
    }
    var barStartedAt: Date { bar.flatMap { bar in model?.tasks.first(where: { $0.id == bar.taskID })?.createdAt } ?? Date() }

    func barPrimary() {
        guard let bar, bar.phase == .asking else { return }
        if case .approve = bar.content { return }
        if case .agentAsk = bar.content { return }
        if case .reply = bar.content {
            if replyTyping { barSendReply() }
            return
        }
        barOpen()
    }

    func barOpen() {
        guard let bar else { return }
        let id = bar.taskID
        let isAsk: Bool
        if case .agentAsk = bar.content { isAsk = true } else { isAsk = false }
        panel?.keepsKeyAfterClick()
        clearBar()
        if isAsk { expand() } else { openTask(id) }
    }

    func barDecide(_ decision: CodexApprovalDecision) {
        guard decision == .accept || decision == .decline, var bar, bar.phase == .asking else { return }
        if case .agentAsk(let ask) = bar.content {
            if ask.isQuestion {
                barOpen()
                return
            }
            let allow = decision == .accept
            let barID = bar.taskID
            barIdle?.cancel(); barLeave?.cancel(); barLeave = nil
            Task { @MainActor [weak self] in
                let taken = await AgentInboxModel.shared.answer(ask, allow ? .allow : .deny)
                guard let self, var current = self.bar, current.taskID == barID else { return }
                guard taken else {
                    current.content = .open(title: BubbleBar.shortTitle(ask.title ?? ask.tool))
                    self.bar = current; self.position(); self.touchBar()
                    return
                }
                current.phase = .done(allow ? "✓ 허용됨" : "거절됨")
                self.bar = current; self.position()
                self.barDone = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: BubbleBar.doneDuration)
                    guard !Task.isCancelled else { return }
                    self?.closeBar()
                }
            }
            return
        }
        guard case .approve(_, let shownID, let shownDigest) = bar.content,
              let model, let task = model.tasks.first(where: { $0.id == bar.taskID }) else { return }
        guard task.status == .awaitingApproval, let pending = task.pendingApproval, pending.id == shownID, pending.proposalDigest == shownDigest,
              BubbleBar.isSafe(pending, project: task.projectPath) else {
            bar.content = .open(title: BubbleBar.shortTitle(task.title))
            self.bar = bar; position(); touchBar()
            return
        }
        let sent: Bool
        if let decisionHook { sent = decisionHook(task, decision) }
        else { model.decideApproval(task: task, decision: decision); sent = model.decidingTaskID == task.id }
        guard sent else {
            bar.content = .open(title: BubbleBar.shortTitle(task.title))
            self.bar = bar; position(); touchBar()
            return
        }
        bar.phase = .done(decision == .accept ? "✓ 허용됨" : "거절됨")
        self.bar = bar; position()
        barIdle?.cancel(); barLeave?.cancel(); barLeave = nil
        barDone = Task { @MainActor [weak self] in
            try? await Task.sleep(for: BubbleBar.doneDuration)
            guard !Task.isCancelled else { return }
            self?.closeBar()
        }
    }

    func barStartTyping() {
        guard let bar, bar.phase == .asking, Self.isFieldReply(bar), !replyTyping else { return }
        replyTyping = true
        panel?.keepsKeyAfterClick()
        panel?.refusesKey = false
        panel?.makeKey()
        touchBar()
    }

    func barReplyEdited() {
        guard bar != nil else { return }
        touchBar()
    }

    func barSendReply(_ choice: String? = nil) {
        guard var bar, bar.phase == .asking, case .reply(_, _, let inputID, _) = bar.content,
              let answers = BubbleBar.replyAnswers(bar.content, typed: choice ?? replyText),
              let model, let task = model.tasks.first(where: { $0.id == bar.taskID }) else { return }
        let typing = replyTyping
        guard BubbleBar.replyStillPending(bar.content, task: task) else {
            endTyping(); bar.content = .open(title: BubbleBar.shortTitle(task.title))
            self.bar = bar; position(); touchBar()
            if typing { panel?.giveBackKey() }
            return
        }
        let sent: Bool
        if let answerHook { sent = answerHook(task, answers) }
        else { model.answer(task: task, answers: answers); sent = model.answeringTaskID == task.id }
        guard sent else {
            endTyping(); bar.content = .open(title: BubbleBar.shortTitle(task.title))
            self.bar = bar; position(); touchBar()
            if typing { panel?.giveBackKey() }
            return
        }
        replyFlights += 1
        endTyping()
        bar.phase = .done(BubbleBar.replySentText)
        self.bar = bar; position()
        if typing { panel?.giveBackKey() }
        barIdle?.cancel(); barLeave?.cancel(); barLeave = nil
        barDone = Task { @MainActor [weak self] in
            try? await Task.sleep(for: BubbleBar.doneDuration)
            guard !Task.isCancelled else { return }
            self?.closeBar()
        }
    }

    private func endTyping() {
        guard replyTyping else { return }
        replyTyping = false
        replyText = ""
        panel?.refusesKey = true
    }

    func barStop() {
        guard var bar, bar.phase == .asking, bar.content == .running,
              let model, let task = model.tasks.first(where: { $0.id == bar.taskID }) else { return }
        let sent: Bool
        if let cancelHook { sent = cancelHook(task) }
        else { model.cancel(task: task); sent = model.isCancelling(task.id) }
        guard sent else { barOpen(); return }
        bar.phase = .stopping
        self.bar = bar; position(); touchBar()
    }
}

struct NotchDrawnFrame {
    let t: CFTimeInterval
    let rect: CGRect
    let blurred: Bool
}
