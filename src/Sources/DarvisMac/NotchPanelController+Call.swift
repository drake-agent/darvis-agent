import AppKit
import SwiftUI
import Observation
import DarvisCore
import DarvisUI

extension NotchPanelController {

    var shellScreenRect: CGRect? {
        guard isVisible, let panel, let hosting, visibleRect.width > 0 else { return nil }
        let inWindow = hosting.convert(visibleRect, to: nil)
        return panel.convertToScreen(inWindow)
    }

    var faceScreenRect: CGRect? {
        guard let shell = shellScreenRect else { return nil }
        let side = min(shell.height, 44) * 0.8
        let center = isMinimal || !isExpanded ? CGPoint(x: shell.midX, y: shell.midY)
            : CGPoint(x: shell.minX + DarvisPanelHeader.characterCenter.x, y: shell.maxY - DarvisPanelHeader.characterCenter.y)
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    func coverForCall(_ covered: Bool) {
        guard coveredByCall != covered else { return }
        coveredByCall = covered
        panel?.alphaValue = covered ? 0 : 1
        if covered { panel?.ignoresMouseEvents = true } else { updateMouseAccess() }
    }

    func updateMouseAccess() {
        guard isVisible, let panel, let hosting, !coveredByCall else { return }
        let point = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = hosting.convert(point, from: nil)
        let ignores = pullPress == nil
            && hosting.clickRegion.ignoresMouse(at: local, tuckedAway: isTuckedAway, sheetAttached: panel.attachedSheet != nil)
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }

    func reveal() {
        guard isVisible, minimizesWhenIdle, !isExpanded, !isPeeking else { return }
        hoverExit?.cancel()
        isPeeking = true; position()
    }

    func setMinimizesWhenIdle(_ enabled: Bool) {
        minimizesWhenIdle = enabled
        hoverExit?.cancel(); isPeeking = false
        position()
    }

    func breathe(from old: DarvisCharacterState) {
        let now = Date()
        defer { lastStateChange = now }
        guard isVisible, isMinimal, !reducesMotion, breath == nil, strip == nil, live == nil, bar == nil,
              now.timeIntervalSince(lastStateChange) >= DarvisNotchMotion.breatheQuiet else { return }
        breathCount += 1
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: DarvisNotchMotion.breatheDuration)
            guard let self else { return }
            self.breath = nil; self.position()
        }
        breath = Breath(heldFace: old, timer: timer)
        position()
    }

    func responsePhaseChanged() {
        if isPeeking { pointerMoved() }
    }

    func pointerMoved() {
        pointer = NSEvent.mouseLocation
        publishPointerMove()
        updateMouseAccess()
        guard let panel, let hosting else { return }
        let local = hosting.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        guard !ignoresSystemPointer else { return }
        if bar != nil { setBarPointerInside(hosting.isOnShell(local)) }
        setPointerInside(isPeeking ? hosting.isOnChrome(local) : hosting.isOnShell(local))
    }

    private func publishPointerMove() {
        guard isVisible, pointerPublish == nil else { return }
        let wait = 1.0 / 30 + pointerPublishedAt.timeIntervalSinceNow
        guard wait > 0 else { pointerPublishedAt = Date(); pointerMovedAt = pointerPublishedAt; return }
        pointerPublish = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self else { return }
            self.pointerPublish = nil
            self.pointerPublishedAt = Date()
            self.pointerMovedAt = self.pointerPublishedAt
        }
    }

    func gaze(fromShellPoint point: CGPoint) -> DarvisCharacterGaze? {
        guard let pointer, let panel, let hosting else { return nil }
        let shell = hosting.clickRegion.shellRect
        let center = CGPoint(x: panel.frame.minX + shell.minX + point.x, y: panel.frame.maxY - shell.minY - point.y)
        return DarvisCharacterGaze(offset: CGSize(width: pointer.x - center.x, height: center.y - pointer.y),
                                   age: Date().timeIntervalSince(pointerPublishedAt))
    }

    func setPointerInside(_ inside: Bool) {
        hoverExit?.cancel()
        guard !isPulling else { return }
        guard isVisible, minimizesWhenIdle, !isExpanded, !isTuckedAway else { return }
        if SpeakingRow.hoverShowsRow(speaking: model?.isSpeaking == true, folded: !isPeeking, bar: bar != nil) || speakHover {
            setSpeakHover(inside && model?.isSpeaking == true)
            if speakHover || inside { return }
        }
        if inside {
            guard !isPeeking, strip == nil, shownLive == nil, bar == nil else { return }
            isPeeking = true; position()
        } else if isPeeking {
            hoverExit = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self, !self.isExpanded,
                      self.model?.isListening != true, self.model?.isPreparingSpeech != true,
                      self.model?.isFinishingSpeech != true, self.model?.showCodexPrompt != true, self.model?.showWorkPlan != true else { return }
                self.isPeeking = false; self.position()
            }
        }
    }

    func capture(to url: URL, dark: Bool, prompt: Bool = false) async throws {
        guard let panel else { throw PanelCheckError.failed("Missing panel") }
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        try await Task.sleep(for: .milliseconds(700))
        guard let content: NSView = prompt ? panel.attachedSheet?.contentView : hosting else {
            throw PanelCheckError.failed("Missing panel or prompt sheet")
        }
        content.layoutSubtreeIfNeeded(); content.displayIfNeeded()
        try await captureNativeWindow(prompt ? (panel.attachedSheet ?? panel) : panel, to: url, crop: prompt ? nil : visibleRect)
    }

    func snapshotHost(to url: URL, crop: CGRect) throws {
        guard let hosting, let bitmap = hosting.bitmapImageRepForCachingDisplay(in: crop) else {
            throw PanelCheckError.failed("Missing host bitmap")
        }
        hosting.cacheDisplay(in: crop, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PanelCheckError.failed("Missing host PNG") }
        try png.write(to: url)
    }

    func captureMotion(to directory: URL, recordsImages: Bool = true) async throws {
        guard let hosting else { throw PanelCheckError.failed("Missing motion host") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        collapse()
        try await Task.sleep(for: .milliseconds(700))
        motionFrames = []
        defer { motionFrames = nil }
        let started = Date()
        var samples = ["frame,seconds,x,y,width,height"]
        for index in 0..<66 {
            if index == 6 { expand() }
            if index == 38 { collapse() }
            try await Task.sleep(for: .milliseconds(25))
            let rect = visibleRect
            guard abs(rect.minY) < 0.5 else { throw PanelCheckError.failed("Animated notch left top edge") }
            if recordsImages {
                guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                    throw PanelCheckError.failed("Missing motion bitmap")
                }
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw PanelCheckError.failed("Missing motion PNG")
                }
                try png.write(to: directory.appendingPathComponent(String(format: "frame-%03d.png", index)))
            }
            samples.append("\(index),\(Date().timeIntervalSince(started)),\(rect.minX),\(rect.minY),\(rect.width),\(rect.height)")
        }
        try samples.joined(separator: "\n").write(to: directory.appendingPathComponent("frames.csv"), atomically: true, encoding: .utf8)
        let intermediateFrames = motionFrames?.filter { $0.width > 382 && $0.width < expandedSize.width - 2 }.count ?? 0
        let reduced = forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard reduced ? intermediateFrames == 0 : intermediateFrames > 2 else {
            throw PanelCheckError.failed("No intermediate spring frames observed")
        }
        guard let panel else { return }
        let outside = CGPoint(x: 4, y: hosting.bounds.height - 4)
        guard !hosting.isOnChrome(outside), panel.frame.maxY == panel.screen?.frame.maxY else {
            throw PanelCheckError.failed("Notch hit=\(hosting.isOnChrome(outside)) top=\(panel.frame.maxY) screen=\(String(describing: panel.screen?.frame.maxY))")
        }
        print("DARVIS_NOTCH_MOTION_OK: \(intermediateFrames) intermediate frames, fixed top anchor, transparent padding excluded")
        expand()
        try await Task.sleep(for: .milliseconds(45))
        collapse()
        try await Task.sleep(for: .milliseconds(45))
        expand()
        try await Task.sleep(for: .milliseconds(700))
        guard isExpanded, abs(visibleRect.width - expandedSize.width) < 1, abs(visibleRect.minY) < 0.5 else {
            throw PanelCheckError.failed("Rapid toggle did not settle on last requested state")
        }
        print("DARVIS_NOTCH_TOGGLE_OK: last state retained; reduced motion=\(reduced)")
    }
}
