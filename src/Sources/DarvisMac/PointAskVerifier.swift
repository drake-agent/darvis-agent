import AppKit
import ScreenCaptureKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
final class PointAskVerifier {
    struct Failure: Error { let step: String; let reason: String }

    private let model: DarvisViewModel
    private let shortcut: PushToTalkShortcut
    private let hideOverlays: () -> Void
    private let outdir: URL
    private let fixture: URL
    private let speech = ScriptedSpeechInput()
    private var spoken: [(at: Date, text: String, acknowledgement: Bool)] = []
    private var checks: [[String: Any]] = []
    private var scenarios: [[String: Any]] = []
    private var startCursor: CGPoint?
    private var info: [String: Any] = [:]

    init(model: DarvisViewModel, shortcut: PushToTalkShortcut, outdir: URL, fixture: URL?, hideOverlays: @escaping () -> Void) {
        self.model = model
        self.shortcut = shortcut
        self.outdir = outdir
        self.fixture = fixture ?? outdir.appendingPathComponent("darvis-point-ask-fixture.png")
        self.hideOverlays = hideOverlays
    }

    func run() async {
        let started = Date()
        var failure: Failure?
        let recordsBefore = model.tasks.count
        do {
            try FileManager.default.createDirectory(at: outdir, withIntermediateDirectories: true)
            try await prepare()
            let target = try await locateTarget()
            startCursor = PointingController.global(NSEvent.mouseLocation)
            model.replaceSpeechInputForVerification(speech)
            model.spokenSentences.listen("point-ask-verifier") { [weak self] sentence in
                guard let self else { return }
                self.spoken.append((Date(), sentence, sentence == self.model.lastAcknowledgement))
            }
            try check("modifier-holds", TalkShortcut.Role.allCases.allSatisfy { shortcut.current[$0]?.isModifierOnly == true },
                      "both holds are modifier-only pairs here (talk \(shortcut.current[.voice]?.display ?? "-"), point \(shortcut.current[.point]?.display ?? "-"))")
            try await scenario(0, transcript: "지금 몇 시야", target: target, role: .voice)
            try await Task.sleep(for: .seconds(1.5))
            try await quickStopTap()
            try await scenario(1, transcript: "이거 숫자 뭐야", target: target)
            try await Task.sleep(for: .seconds(1.5))
            try await scenario(2, transcript: "클로드한테 이 숫자가 뭔지 물어봐", target: target, named: true)
        } catch let error as Failure {
            failure = error
        } catch {
            failure = Failure(step: "unexpected", reason: error.localizedDescription)
        }
        releaseModifiers(TalkShortcut.allModifiers)
        shortcut.release()
        if let startCursor { CGWarpMouseCursorPosition(startCursor) }
        hideOverlays()
        try? await Task.sleep(for: .milliseconds(800))
        var result: [String: Any] = info
        result["ok"] = failure == nil
        if let failure { result["failure"] = ["step": failure.step, "reason": failure.reason] }
        result["checks"] = checks
        result["scenarios"] = scenarios
        result["recordsAdded"] = model.tasks.count - recordsBefore
        result["startedAt"] = ISO8601DateFormatter().string(from: started)
        result["finishedAt"] = ISO8601DateFormatter().string(from: Date())
        do {
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: outdir.appendingPathComponent("result.json"))
        } catch { failure = failure ?? Failure(step: "result.json", reason: "not written: \(error.localizedDescription)") }
        print(failure == nil ? "VERIFY_POINT_ASK_OK" : "VERIFY_POINT_ASK_FAILED: \(failure!.step): \(failure!.reason)")
        exit(failure == nil ? 0 : 1)
    }

    private func save(_ data: Data, to url: URL) throws {
        do { try data.write(to: url, options: .atomic) }
        catch { throw Failure(step: "evidence", reason: "\(url.lastPathComponent) not written: \(error.localizedDescription)") }
    }

    private func check(_ name: String, _ ok: Bool, _ detail: String = "") throws {
        checks.append(["step": name, "ok": ok, "detail": detail])
        if !ok { throw Failure(step: name, reason: detail) }
    }

    private func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = Deadline(seconds: seconds)
        while !end.expired {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func prepare() async throws {
        let mine = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "app.darvis")
            .filter { $0.processIdentifier != mine }
        try check("single-instance", others.isEmpty, others.isEmpty ? "only this Darvis runs" :
                  "another Darvis is running (pid \(others.map { String($0.processIdentifier) }.joined(separator: ","))); quit it first")
        try check("screen-recording", CGPreflightScreenCaptureAccess(), "Darvis needs Screen Recording")
        try check("accessibility", AXIsProcessTrusted(), "Darvis needs Accessibility to move the cursor")
        try check("connected", await wait(15) { model.isConnected && !model.isBusy }, "the view model connected to this Mac's host")
        info["conversationModel"] = ModelPreferences.current.conversation.rawValue
        info["voiceReplies"] = model.voiceRepliesEnabled
        info["speaksOpeningOnly"] = model.speaksOpeningOnly
    }

    private func locateTarget() async throws -> (center: CGPoint, radius: CGFloat) {
        let sidecar = fixture.deletingPathExtension().appendingPathExtension("json")
        guard let data = try? Data(contentsOf: sidecar), let layout = try? JSONDecoder().decode(PointAskFixture.self, from: data) else {
            throw Failure(step: "fixture", reason: "no layout at \(sidecar.path); run scripts/verify-point-ask-fixture.py <outdir>")
        }
        let name = fixture.deletingPathExtension().lastPathComponent
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let index = windows.firstIndex(where: {
            ($0[kCGWindowOwnerPID as String] as? pid_t).flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } == "com.apple.Preview"
                && (($0[kCGWindowName as String] as? String) ?? "").contains(name)
                && ($0[kCGWindowLayer as String] as? Int) == 0
        }), let id = windows[index][kCGWindowNumber as String] as? CGWindowID,
              let boundsInfo = windows[index][kCGWindowBounds as String], let bounds = CGRect(dictionaryRepresentation: boundsInfo as! CFDictionary) else {
            throw Failure(step: "preview-window", reason: "no on-screen Preview window titled \(name); open the fixture in Preview first")
        }
        info["previewWindow"] = rect(bounds)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw Failure(step: "preview-window", reason: "window not capturable") }
        let scale = NSScreen.screens.first { $0.frame.intersects(CGRect(x: bounds.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - bounds.maxY,
                                                                           width: bounds.width, height: bounds.height)) }?.backingScaleFactor ?? 2
        let configuration = SCStreamConfiguration()
        configuration.width = Int(bounds.width * scale)
        configuration.height = Int(bounds.height * scale)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
        let width = image.width, height = image.height, bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard let markers = PointAskFixture.markerBounds(rgba: pixels, width: width, height: height, bytesPerRow: bytesPerRow) else {
            throw Failure(step: "fixture-visible", reason: "the four magenta corners are not all visible in Preview; use View → Zoom to Fit")
        }
        let perPointX = CGFloat(width) / bounds.width, perPointY = CGFloat(height) / bounds.height
        let displayed = CGRect(x: bounds.minX + markers.minX / perPointX, y: bounds.minY + markers.minY / perPointY,
                               width: markers.width / perPointX, height: markers.height / perPointY)
        let target = layout.target(in: displayed)
        let area = CGRect(x: target.center.x - target.radius * 1.3, y: target.center.y - target.radius * 1.3,
                          width: target.radius * 2.6, height: target.radius * 2.6)
        let mine = ProcessInfo.processInfo.processIdentifier
        let inFront = windows[..<index].compactMap { entry -> CGRect? in
            let owner = (entry[kCGWindowOwnerPID as String] as? pid_t).flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
            guard (entry[kCGWindowLayer as String] as? Int ?? 0) >= 0, (entry[kCGWindowOwnerPID as String] as? pid_t) != mine,
                  owner != "com.apple.dock", (entry[kCGWindowOwnerName as String] as? String) != "Window Server",
                  ((entry[kCGWindowAlpha as String] as? Double) ?? 1) > 0, let info = entry[kCGWindowBounds as String] else { return nil }
            return CGRect(dictionaryRepresentation: info as! CFDictionary)
        }
        info["displayedImage"] = rect(displayed)
        info["target"] = ["x": target.center.x, "y": target.center.y, "radius": target.radius]
        try check("preview-uncovered", !PointAskFixture.covered(area, byWindowsInFront: inFront) && bounds.contains(area),
                  "the circled area \(rect(area)) must be inside the Preview window and not under another window")
        return target
    }

    private func scenario(_ number: Int, transcript: String, target: (center: CGPoint, radius: CGFloat), named: Bool = false,
                          role: TalkShortcut.Role = .point) async throws {
        var record: [String: Any] = ["name": role == .voice ? "voice-only" : named ? "named-claude-turn" : "conversation",
                                     "transcript": transcript, "keys": shortcut.current[role]?.display ?? "-"]
        let pair = shortcut.current[role]?.modifiers ?? role.standard.modifiers
        defer { scenarios.append(record) }
        speech.transcript = transcript
        let previousSubmitted = model.lastSubmittedTaskID
        try check("\(number).idle", await wait(10) { !model.isBusy && !model.isListening }, "the previous request settled")
        let path = PointAskFixture.circle(center: target.center, radius: target.radius)
        post(path[0])
        try? await Task.sleep(for: .milliseconds(150))
        let pressed = Date()
        pressModifiers(pair)
        try check("\(number).push-to-talk", await wait(5) { model.isListening }, "holding \(shortcut.current[role]?.display ?? "") started listening")
        record["pressToListeningMs"] = Int(Date().timeIntervalSince(pressed) * 1000)
        try? await Task.sleep(for: .milliseconds(200))
        for point in path {
            post(point)
            try? await Task.sleep(for: .milliseconds(16))
        }
        let stopped = Date()
        let ink = outdir.appendingPathComponent("ink-\(number).png")
        var evidenceFiles: [(URL, Data)] = []
        if let data = try? await screenshot(around: target.center) { evidenceFiles.append((ink, data)) }
        let thumbnail = await wait(role.points ? 5 : 1.5) { !model.pointingThumbnails.isEmpty }
        let thumbnailAt = Date()
        let evidence = outdir.appendingPathComponent(number == 1 ? "ink-and-thumbnail.png" : "ink-and-thumbnail-\(number).png")
        if let data = try? await screenshot(around: target.center) { evidenceFiles.append((evidence, data)) }
        record["screenshots"] = [ink.path, evidence.path]
        if role.points {
            record["strokeEndToCropMs"] = thumbnail ? Int(thumbnailAt.timeIntervalSince(stopped) * 1000) : NSNull()
            try check("\(number).stroke-picture", thumbnail, "a dwell-ended stroke was captured, saved and shown in the notch")
        } else {
            let inkShown = NSApp.windows.contains { $0.title == "Darvis 가리키기" && $0.isVisible }
            try check("\(number).no-pointing", !thumbnail && !inkShown, "the talk-only hold drew no ink and saved no picture while the cursor circled")
        }
        try? await Task.sleep(for: .milliseconds(300))
        let spokenBefore = spoken.count
        record["beforeRelease"] = state()
        releaseModifiers(pair)
        let released = Date()
        record["atRelease"] = state()
        for (url, data) in evidenceFiles { try save(data, to: url) }
        let sent = await wait(15) { model.lastSubmittedTaskID != previousSubmitted && model.lastSubmittedTaskID != nil }
        if !sent {
            record["afterWait"] = state()
            record["speechTrace"] = model.speechTrace
        }
        try check("\(number).submitted", sent, "release sent the transcript with its pictures"
                  + (sent ? "" : "; see this scenario's atRelease / afterWait / speechTrace"))
        let submitted = Date()
        let id = model.lastSubmittedTaskID!
        record["taskID"] = id.uuidString
        record["releaseToSubmitMs"] = Int(submitted.timeIntervalSince(released) * 1000)
        let finished = await wait(90) { model.tasks.first { $0.id == id }?.status.isTerminal == true }
        let done = Date()
        guard let task = model.tasks.first(where: { $0.id == id }) else { throw Failure(step: "\(number).task", reason: "task vanished") }
        let heard = spoken.dropFirst(spokenBefore)
        let acknowledgement = heard.first { $0.acknowledgement }
        let firstAnswer = heard.first { !$0.acknowledgement }
        record["acknowledgement"] = acknowledgement.map { ["spoken": true, "text": $0.text, "submitToMs": Int($0.at.timeIntervalSince(submitted) * 1000)] }
            ?? ["spoken": false]
        record["submitToFirstSentenceMs"] = firstAnswer.map { Int($0.at.timeIntervalSince(submitted) * 1000) } ?? NSNull()
        record["submitToDoneMs"] = finished ? Int(done.timeIntervalSince(submitted) * 1000) : NSNull()
        record["status"] = task.status.rawValue
        record["kind"] = task.kind.rawValue
        record["prompt"] = task.prompt
        record["answer"] = task.result ?? task.error ?? ""
        record["answeredBy"] = task.answeredBy?.label ?? NSNull()
        let pictures = task.attachments ?? []
        record["attachments"] = pictures.map(\.path)
        if let first = pictures.first {
            let crop = outdir.appendingPathComponent(number == 1 ? "crop-1.png" : "crop-\(number)-1.png")
            try? FileManager.default.removeItem(at: crop)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: first.path), to: crop)
            record["crop"] = crop.path
        }
        try check("\(number).done", finished && task.status == .completed, "completed within 90 s (status \(task.status.rawValue), \(task.error ?? ""))")
        if !role.points {
            try check("\(number).no-picture", pictures.isEmpty && PointingMarkers.markers(in: task.prompt).isEmpty && task.kind == .conversation,
                      "talk only: a conversation without pictures or markers (\(task.prompt))")
            record["ok"] = true
            return
        }
        try check("\(number).pictures", !pictures.isEmpty && PointingMarkers.markers(in: task.messages.first?.text ?? task.prompt).count == pictures.count,
                  "the request carries \(pictures.count) picture(s) and matching [이미지 N] markers: \(task.messages.first?.text ?? task.prompt)")
        try check("\(number).routing", task.kind == .conversation && task.agentConversation != true,
                  "went to the conversation (kind \(task.kind.rawValue))")
        if named {
            try check("\(number).named", task.answeredBy?.model == "claude", "Claude answered this one turn (\(task.answeredBy?.model ?? "-"))")
        }
        let answer = task.result ?? ""
        let opening = answer.replacingOccurrences(of: "**", with: "").split(whereSeparator: { ".?!\n".contains($0) }).first.map(String.init) ?? ""
        try check("\(number).answer", opening.range(of: "(^|[^0-9])7([^0-9]|$)", options: .regularExpression) != nil || opening.contains("칠"),
                  "the first sentence names the circled 7: \(answer)")
        record["ok"] = true
    }

    private func state() -> [String: Any] {
        [
            "at": ISO8601DateFormatter().string(from: Date()),
            "isListening": model.isListening, "isPreparingSpeech": model.isPreparingSpeech, "isFinishingSpeech": model.isFinishingSpeech,
            "speechPending": model.isSpeechPending, "isSpeaking": model.isSpeaking, "isBusy": model.isBusy,
            "pendingAttachments": model.pendingAttachmentCount, "thumbnails": model.pointingThumbnails.count,
            "errorMessage": model.errorMessage ?? NSNull(), "draft": model.draft,
            "transcriptDelivered": speech.delivered, "speechStopCalls": speech.stopCalls,
            "lastSubmittedTaskID": model.lastSubmittedTaskID?.uuidString ?? NSNull(),
            "appActive": NSApp.isActive, "keyWindow": NSApp.keyWindow?.title ?? NSNull(),
            "firstResponder": NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? NSNull()
        ]
    }

    private func quickStopTap() async throws {
        let before = model.lastSubmittedTaskID
        let pair = shortcut.current[.voice]?.modifiers ?? TalkShortcut.standard.modifiers
        pressModifiers(pair)
        try? await Task.sleep(for: .milliseconds(50))
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 1, keyDown: down)
            event?.flags = Self.flags(pair)
            event?.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(for: .milliseconds(80))
        releaseModifiers(pair)
        let started = await wait(0.8) { model.isListening || model.isPreparingSpeech }
        try check("quick-tap", !started && model.lastSubmittedTaskID == before,
                  "\(shortcut.current[.voice]?.display ?? "")+S tapped quickly started nothing (it is the stop shortcut)")
    }

    private static let modifierKeys: [(mask: UInt32, code: CGKeyCode, flag: CGEventFlags)] = [
        (TalkShortcut.control, 59, .maskControl), (TalkShortcut.option, 58, .maskAlternate),
        (TalkShortcut.shift, 56, .maskShift), (TalkShortcut.command, 55, .maskCommand)]

    private static func flags(_ mask: UInt32) -> CGEventFlags {
        modifierKeys.filter { mask & $0.mask != 0 }.reduce(into: CGEventFlags()) { $0.insert($1.flag) }
    }

    private func pressModifiers(_ mask: UInt32) {
        var held: UInt32 = 0
        for key in Self.modifierKeys where mask & key.mask != 0 {
            held |= key.mask
            postFlags(key.code, held)
        }
    }

    private func releaseModifiers(_ mask: UInt32) {
        var held = mask
        for key in Self.modifierKeys.reversed() where mask & key.mask != 0 {
            held &= ~key.mask
            postFlags(key.code, held)
        }
    }

    private func postFlags(_ code: CGKeyCode, _ held: UInt32) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: held != 0) else { return }
        event.type = .flagsChanged
        event.flags = Self.flags(held)
        event.post(tap: .cghidEventTap)
    }

    private func post(_ point: CGPoint) {
        if let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            event.post(tap: .cghidEventTap)
        } else { CGWarpMouseCursorPosition(point) }
    }

    private func screenshot(around point: CGPoint) async throws -> Data? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id = CGMainDisplayID()
        let screenID = NSScreen.screens.first { NSMouseInRect(NSPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y), $0.frame, false) }
            .flatMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value } ?? id
        guard let display = content.displays.first(where: { $0.displayID == screenID }) else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = display.width * 2
        configuration.height = display.height * 2
        configuration.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []),
                                                               configuration: configuration)
        return try PointingImage.png(image)
    }

    private func rect(_ value: CGRect) -> [String: Double] {
        ["x": value.minX, "y": value.minY, "width": value.width, "height": value.height]
    }
}

@MainActor
final class ScriptedSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    var transcript = ""
    private(set) var stopCalls = 0
    private(set) var delivered = false
    func start() async throws { isCapturing = true; delivered = false }
    func stop() {
        stopCalls += 1
        guard isCapturing else { return }
        isCapturing = false
        let text = transcript
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.onText?(text)
            self?.onFinish?(text, nil)
            self?.delivered = true
        }
    }
    func cancel() { isCapturing = false }
}
