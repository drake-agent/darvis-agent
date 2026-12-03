import AppKit
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func renderThoughtMemo(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date()
        var written: [String] = []

        for (name, notch) in [("camera", CGSize(width: 180, height: 32)), ("menubar", CGSize.zero)] {
            let model = DarvisViewModel()
            model.loadPreview("idle")
            model.tasks = []
            let panel = NotchPanelController()
            panel.configure(model: model, previewNotch: notch)
            panel.setMinimizesWhenIdle(true)
            panel.show(activate: false)
            defer { panel.hide() }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Darvis 패널" }) else {
                throw PanelCheckError.failed("Missing panel window")
            }
            try await Task.sleep(for: .milliseconds(700))
            let folded = panel.visibleRect
            let id = UUID()
            panel.setThoughtRecording(id, startedAt: now.addingTimeInterval(-185))
            try await Task.sleep(for: .milliseconds(900))
            guard panel.shownLive?.recording == true, panel.visibleRect.width > folded.width + 20 else {
                throw PanelCheckError.failed("\(name): the recording line did not widen the folded notch (\(Int(folded.width)) → \(Int(panel.visibleRect.width)))")
            }
            let crop = CGRect(x: max(0, panel.visibleRect.midX - 300), y: 0, width: 600, height: 64)
            try await captureNativeWindow(window, to: directory.appendingPathComponent("notch-recording-\(name).png"), crop: crop)
            written.append("notch-recording-\(name)")
            panel.setThoughtRecording(id, startedAt: now.addingTimeInterval(-1_265), meeting: true)
            try await Task.sleep(for: .milliseconds(900))
            guard panel.shownLive?.recording == true, panel.thoughtIsMeeting else {
                throw PanelCheckError.failed("\(name): the meeting recording line did not show")
            }
            try await captureNativeWindow(window, to: directory.appendingPathComponent("notch-meeting-recording-\(name).png"),
                                          crop: CGRect(x: max(0, panel.visibleRect.midX - 300), y: 0, width: 600, height: 64))
            written.append("notch-meeting-recording-\(name)")
            panel.setThoughtRecording(nil)
            guard !panel.thoughtIsMeeting else { throw PanelCheckError.failed("\(name): the meeting mark stays after the recording ended") }
            panel.showThoughtNote(id, text: "메모 4개 정리됨", failed: false)
            try await Task.sleep(for: .milliseconds(900))
            guard panel.shownLive?.thought == .done else { throw PanelCheckError.failed("\(name): the done note did not show") }
            try await captureNativeWindow(window, to: directory.appendingPathComponent("notch-done-\(name).png"),
                                          crop: CGRect(x: max(0, panel.visibleRect.midX - 300), y: 0, width: 600, height: 64))
            written.append("notch-done-\(name)")
            panel.showThoughtNote(id, text: "메모 저장 실패", failed: true)
            try await Task.sleep(for: .milliseconds(900))
            try await captureNativeWindow(window, to: directory.appendingPathComponent("notch-unsaved-\(name).png"),
                                          crop: CGRect(x: max(0, panel.visibleRect.midX - 300), y: 0, width: 600, height: 64))
            written.append("notch-unsaved-\(name)")
            panel.setThoughtRecording(nil)
            try await Task.sleep(for: .milliseconds(900))
            guard panel.shownLive == nil else { throw PanelCheckError.failed("\(name): the line stays after the recording ended") }
        }

        let center = ThoughtCenter.shared
        let done = sampleDone(now: now)
        var failed = ThoughtRecord(startedAt: now.addingTimeInterval(-86_400))
        failed.duration = 1_204; failed.status = .transcribeFailed; failed.endedAt = failed.startedAt.addingTimeInterval(1_204)
        failed.segments = (0..<41).map { String(format: "segment-%03d.caf", $0) }
        failed.segmentTexts = failed.segments.indices.map { $0 < 12 ? "…" : nil }
        failed.error = "13/41 부분을 받아쓰지 못했어요. Mac mini에서 받아쓰기를 완료하지 못했어요."
        var interrupted = ThoughtRecord(startedAt: now.addingTimeInterval(-3 * 86_400))
        interrupted.duration = 95; interrupted.status = .interrupted; interrupted.segments = ["segment-000.caf", "segment-001.caf", "segment-002.caf"]
        interrupted.error = "녹음이 끊겼어요. 남은 소리로 정리할 수 있어요."
        var organizing = ThoughtRecord(startedAt: now.addingTimeInterval(-600))
        organizing.duration = 312; organizing.status = .organizing; organizing.transcript = "…"
        var unsaved = sampleDone(now: now.addingTimeInterval(-60))
        unsaved.saveError = "저장하지 못했어요: 디스크에 남은 공간이 없어요."
        let meeting = sampleMeeting(now: now)
        let records = [organizing, meeting, done, failed, interrupted]
        let recordingID = UUID()
        var meetingLive = ThoughtRecord(id: recordingID, startedAt: now.addingTimeInterval(-1_265))
        meetingLive.kind = ThoughtKind.meeting
        meetingLive.recordingProblem = ThoughtCenter.systemStoppedProblem
        let scenes: [(String, () -> Void, CGFloat)] = [
            ("memo-empty", { center.loadPreview([], selected: nil) }, 300),
            ("memo-list", { center.loadPreview(records, selected: nil) }, 420),
            ("memo-list-recording", { center.loadPreview(records, selected: nil, recording: (recordingID, now.addingTimeInterval(-185))) }, 520),
            ("memo-detail", { center.loadPreview(records, selected: done.id) }, 1_100),
            ("memo-detail-failed", { center.loadPreview(records, selected: failed.id) }, 300),
            ("memo-detail-unsaved", { center.loadPreview([unsaved], selected: unsaved.id) }, 1_100),
            ("meeting-recording", { center.loadPreview(records, selected: nil, recording: (recordingID, now.addingTimeInterval(-1_265)), meeting: true) }, 560),
            ("meeting-recording-system-stopped", {
                center.loadPreview(records + [meetingLive], selected: nil, recording: (recordingID, now.addingTimeInterval(-1_265)), meeting: true)
            }, 560),
            ("meeting-detail", { center.loadPreview(records, selected: meeting.id) }, 1_100),
            ("meeting-refused", { center.loadPreview(records, selected: nil, screenRefused: true) }, 600),
            ("meeting-confirm", { center.loadPreview(records, selected: nil) }, 640),
            ("meeting-confirm-mac", { center.loadPreview(records, selected: nil) }, 640)
        ]
        for (name, setUp, height) in scenes {
            setUp()
            let confirm = name == "meeting-confirm" ? ThoughtEngine.whisper : name == "meeting-confirm-mac" ? ThoughtEngine.mac : nil
            try await snapshot(AnyView(ThoughtMemoScreen(center: center, onClose: {}, meetingConfirm: confirm)
                .padding(.horizontal, DarvisTheme.notchInset - 12).padding(.top, 8)), size: CGSize(width: 636, height: height),
                               to: directory.appendingPathComponent("\(name).png"))
            written.append(name)
        }
        let timed = sampleTimed(now: now)
        center.loadPreview([timed], selected: timed.id)
        try await Task.sleep(for: .milliseconds(500))
        center.previewPlayback(timed, at: 3.2)
        try await snapshot(AnyView(ThoughtMemoScreen(center: center, onClose: {}, expandsTranscript: true)
            .padding(.horizontal, DarvisTheme.notchInset - 12).padding(.top, 8)), size: CGSize(width: 636, height: 640),
                           to: directory.appendingPathComponent("memo-detail-words.png"))
        written.append("memo-detail-words")
        center.loadPreview([], selected: nil)
        center.screenRecordingRefused = false

        for recording in [false, true] {
            let model = DarvisViewModel()
            model.loadPreview("idle")
            model.onThoughtRecord = {}
            model.isRecordingThought = recording
            let name = recording ? "composer-recording" : "composer"
            try await snapshot(AnyView(VStack(spacing: 0) {
                DarvisPanelHeader(model: model, expanded: true, onExpand: {}, onConversation: {}, onCollapse: {}, onClose: {})
                DarvisConversationView(model: model, showsHeader: false, presentsPrompts: true)
            }.environment(\.darvisNotch, true).environment(\.colorScheme, .dark).background(DarvisNotchStyle.canvas)),
                               size: CGSize(width: 636, height: 620),
                               to: directory.appendingPathComponent("\(name).png"))
            written.append(name)
        }

        ThoughtShortcutCenter.shared.preview(registered: true)
        TextGrabShortcutCenter.shared.registered = true
        let model = DarvisViewModel()
        let sharing = HostSharing()
        try await snapshot(AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true,
                                                      embedded: true, initialPage: "단축키", forceSettings: true)),
                           size: CGSize(width: 636, height: 900), to: directory.appendingPathComponent("settings-shortcuts.png"))
        written.append("settings-shortcuts")
        try await snapshot(AnyView(DarvisSettingsView(model: model, sharing: sharing, host: nil, shortcutAvailable: true,
                                                      embedded: true, initialPage: "모양", forceSettings: true, initialSearch: "생각")),
                           size: CGSize(width: 636, height: 400), to: directory.appendingPathComponent("settings-search-thought.png"))
        written.append("settings-search-thought")
        print("RENDER_THOUGHT_MEMO_OK: \(written.joined(separator: ", "))")
    } catch {
        print("RENDER_THOUGHT_MEMO_FAILED: \(error)")
    }
    NSApp.terminate(nil)
}

@MainActor private func snapshot(_ view: AnyView, size: CGSize, to url: URL) async throws {
    let content = view.frame(width: size.width, height: size.height, alignment: .top)
        .background(DarvisNotchStyle.canvas)
        .environment(\.colorScheme, .dark)
    let hosting = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(700))
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw PanelCheckError.failed("no bitmap") }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PanelCheckError.failed("no png") }
    try png.write(to: url)
}

private func sampleTimed(now: Date) -> ThoughtRecord {
    var record = ThoughtRecord(startedAt: now.addingTimeInterval(-900))
    record.duration = 38
    record.status = .done
    record.engine = ThoughtEngine.whisper
    record.endedAt = record.startedAt.addingTimeInterval(38)
    record.segments = ["segment-000.caf", "segment-001.caf"]
    let first: [(String, Double, Double)] = [("오늘은", 0.4, 0.9), ("노치", 1.0, 1.4), ("앱에서", 1.5, 2.1), ("길게", 2.3, 2.7),
                                             ("말한", 2.8, 3.1), ("생각을", 3.15, 3.7), ("메모로", 3.8, 4.3), ("바꿔", 4.4, 4.8),
                                             ("보는", 4.9, 5.2), ("시험이야.", 5.3, 6.0)]
    let second: [(String, Double, Double)] = [("그리고", 0.3, 0.8), ("단어를", 0.9, 1.4), ("누르면", 1.5, 2.0), ("거기부터", 2.1, 2.7),
                                              ("다시", 2.8, 3.1), ("들려줘.", 3.2, 3.9)]
    record.segmentWords = [first.map { ThoughtWord(text: $0.0, start: $0.1, end: $0.2) },
                           second.map { ThoughtWord(text: $0.0, start: $0.1, end: $0.2) }]
    record.segmentTexts = [first.map(\.0).joined(separator: " "), second.map(\.0).joined(separator: " ")]
    record.segmentDurations = [30, 8]
    record.transcript = ThoughtTranscript.join(record.segmentTexts)
    record.organized = ThoughtOrganized(echo: "노치 앱에서 길게 말한 생각을 메모로 바꿔 보는 시험.",
                                        memos: [ThoughtMemo(title: "단어 따라 듣기", body: "누른 단어부터 다시 들린다.", tag: "tech")])
    return record
}

private func sampleMeeting(now: Date) -> ThoughtRecord {
    var record = ThoughtRecord(startedAt: now.addingTimeInterval(-3_600))
    record.kind = ThoughtKind.meeting
    record.duration = 2_710
    record.status = .done
    record.engine = ThoughtEngine.whisper
    record.endedAt = record.startedAt.addingTimeInterval(2_710)
    record.transcript = "네 그럼 시작할게요. 출시일은 12월 1일로 가죠. 가격은 아직 못 정했고요. 민수 님이 시안을 금요일까지 공유해 주시고…"
    record.organized = ThoughtOrganized(
        echo: "출시 일정: 12월 1일 출시로 정했다. 베타는 11월 셋째 주.\n\n가격: 두 안을 놓고 이야기했지만 정하지 못했다.\n\n디자인: 첫 화면 시안을 금요일까지 다시 본다.",
        memos: [ThoughtMemo(title: "출시일 12월 1일", body: "베타는 11월 셋째 주, 정식 출시는 12월 1일.", tag: "tech"),
                ThoughtMemo(title: "첫 화면 시안 다시", body: "첫 화면은 글을 줄이고 버튼 하나만 남기는 쪽으로 다시 그린다.", tag: "side")],
        openQuestions: ["가격은 월 구독인가 한 번 결제인가?"],
        nextActions: ["민수: 첫 화면 시안 금요일까지 공유", "베타 참가자 명단 정리"],
        notes: [])
    return record
}

private func sampleDone(now: Date) -> ThoughtRecord {
    var record = ThoughtRecord(startedAt: now.addingTimeInterval(-7_200))
    record.duration = 1_385
    record.status = .done
    record.engine = ThoughtEngine.whisper
    record.endedAt = record.startedAt.addingTimeInterval(1_385)
    record.transcript = "음 그러니까 오늘 생각한 건 노치 앱에서 길게 말하면 그걸 메모로 바꿔 주는 거야. 그리고 메모는 나중에 다시 꺼내 쓸 수 있어야 하고…"
    record.organized = ThoughtOrganized(
        echo: "노치 앱에서 길게 말한 생각을 그대로 흘려보내지 않고 메모로 남기고 싶다.\n\n메모는 한 덩어리가 아니라 다시 꺼내 쓸 수 있는 카드여야 한다. 태그로 나중에 찾기 쉽게.\n\n아침마다 어제 메모를 훑어보는 습관도 붙이면 좋겠다.",
        memos: [ThoughtMemo(title: "생각 녹음 → 메모 카드", body: "길게 말한 생각은 통째로 두지 말고, 다시 쓸 수 있는 카드로 나눠 남긴다.", tag: "tech"),
                ThoughtMemo(title: "태그로 찾기", body: "카드마다 estate·tech 같은 태그를 붙여 나중에 바로 찾는다.", tag: "estate"),
                ThoughtMemo(title: "아침 메모 훑기", body: "아침에 어제 메모를 2분만 훑어보는 습관을 만든다.", tag: "personal"),
                ThoughtMemo(title: "긴 글은 싫다", body: "화면 글은 짧게. 길면 접어 둔다.", tag: "side")],
        openQuestions: ["메모를 휴대폰에서도 볼까?"],
        nextActions: ["노치 녹음 버튼 시안 보기", "일주일 써 보고 태그 다시 정하기"],
        notes: [])
    return record
}

@MainActor func thoughtPlayCheck(root: URL, output: URL) async -> Int32 {
    func fail(_ reason: String) -> Int32 { print("DARVIS_THOUGHT_PLAY_CHECK_FAILED: \(reason)"); return 1 }
    let store = ThoughtStore(root: root)
    guard let record = store.all().first else { return fail("no thought under \(root.path)") }
    do { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) } catch { return fail("\(error)") }
    let center = ThoughtCenter.shared
    center.loadCheck(store: store)
    guard center.canPlay(record) else { return fail("the record has no piece with sound") }
    let size = CGSize(width: 636, height: 640)
    let hosting = NSHostingView(rootView: ThoughtMemoScreen(center: center, onClose: {}, expandsTranscript: true)
        .padding(.horizontal, DarvisTheme.notchInset - 12).padding(.top, 8)
        .frame(width: size.width, height: size.height, alignment: .top)
        .background(DarvisNotchStyle.canvas).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Darvis 메모 재생 확인"
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    try? await Task.sleep(for: .milliseconds(700))
    center.togglePlay(record)
    guard let player = center.player(for: record), player.isPlaying else {
        return fail("playback did not start (\(center.player(for: record)?.problem ?? "no player"))")
    }
    let timeline = ThoughtTimeline(record: record, durations: center.durations(record))
    var lines: [String] = []
    var previous = -1
    var highlighted = 0
    var problem: String?
    for step in 0...50 {
        let t = player.time
        let index = player.currentIndex
        let expected = timeline.index(at: t)
        var row: [String: Any] = ["t": (t * 1000).rounded() / 1000, "step": step, "playing": player.isPlaying]
        row["index"] = index ?? NSNull()
        row["word"] = index.map { timeline.words[$0].text } ?? NSNull()
        if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) { lines.append(String(decoding: data, as: UTF8.self)) }
        if index != expected, problem == nil { problem = "at \(t) s the screen's index \(index.map(String.init) ?? "nil") ≠ timeline \(expected.map(String.init) ?? "nil")" }
        if let index {
            if index < previous, problem == nil { problem = "the index went back at \(t) s (\(previous) → \(index))" }
            previous = index
            highlighted += 1
        }
        if step == 30 {
            hosting.layoutSubtreeIfNeeded()
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                do { try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("frame-3s.png")) }
                catch { if problem == nil { problem = "frame-3s.png not written: \(error.localizedDescription)" } }
            }
        }
        if step < 50 { try? await Task.sleep(for: .milliseconds(100)) }
    }
    let last = player.time
    center.stopPlayback()
    do { try (lines.joined(separator: "\n") + "\n").write(to: output.appendingPathComponent("play.jsonl"), atomically: true, encoding: .utf8) }
    catch { return fail("play.jsonl: \(error)") }
    if let problem { return fail(problem) }
    guard last > 4 else { return fail("the time did not move on with the audio (\(last) s after 5 s)") }
    guard highlighted > 0 else { return fail("no word was highlighted") }
    guard FileManager.default.fileExists(atPath: output.appendingPathComponent("frame-3s.png").path) else { return fail("no frame-3s.png") }
    print("DARVIS_THOUGHT_PLAY_CHECK_OK \(output.path) words \(timeline.words.count) highlighted \(highlighted)/51 last \(String(format: "%.2f", last)) s")
    return 0
}
