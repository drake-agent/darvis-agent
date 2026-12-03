import AppKit
import ScreenCaptureKit
import DarvisCore

@MainActor public enum NativeWindowReader {
    private static var busy = false

    public static func read(step: Int, artifacts: WorkArtifacts) async throws -> ScreenEvidence {
        guard !busy else { throw DarvisError.unsupported("다른 창 읽는 중 · 끝난 뒤 다시") }
        busy = true
        defer { busy = false }
        let selection = WindowSelection()
        defer { selection.stop() }
        let filter = try await selection.select()
        try Task.checkCancellation()
        guard filter.style == .window, filter.includedWindows.count == 1,
              let window = filter.includedWindows.first, window.isOnScreen,
              window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier else {
            throw DarvisError.unsupported("다른 앱 창 하나 고르기 (화면 전체 아님)")
        }
        let title = (window.owningApplication?.applicationName ?? "Mac 앱") + " · " + (window.title ?? "선택한 창")
        let image = try await capture(filter)
        selection.stop()
        var evidence = try await extract(image, title: title, step: step, requireConfident: false)
        let focus = NativeReadingFocus.body(of: window, image: image)
        evidence = try await NativeReadingFocus.readBody(evidence, image: image, body: focus.area, step: step)
        evidence.readingAreaIssue = focus.issue
        evidence = try await NativeRegionReader.read(evidence, image: image)
        guard !SecretText.containsCredentials(evidence.modelText) else {
            throw DarvisError.unsupported("다시 읽은 글자에 인증정보 의심 · 저장 안 됨")
        }
        while evidence.regions.contains(where: { !$0.isReadable }) {
            let choice = try await WindowReadPreview().show(image: image, evidence: evidence, canUse: false)
            if choice == .retryUncertain {
                evidence = try await NativeRegionReader.retry(evidence, image: image)
                continue
            }
            guard choice == .excludeUncertain else {
                throw DarvisError.unsupported("확인 필요 영역 있음 · 저장 안 됨 · 확대나 제외 후 다시 읽기")
            }
            evidence = try excludingUncertainRegions(evidence)
        }
        return try await approveAndSave(image, evidence: evidence, step: step, artifacts: artifacts) {
            try await WindowReadPreview().show(image: image, evidence: evidence, canUse: true) == .use
        }
    }

    package static func excludingUncertainRegions(_ evidence: ScreenEvidence) throws -> ScreenEvidence {
        var selected = evidence
        selected.excludedRegionIDs = evidence.regions.filter { !$0.isReadable }.map(\.id)
        selected.regions.removeAll { !$0.isReadable }
        guard !selected.regions.isEmpty else { throw DarvisError.unsupported("제외 후 읽을 글자 없음 · 창 확대 후 다시 읽기") }
        selected.scope = "windowViewportSelection"
        return selected
    }

    package static func capture(_ filter: SCContentFilter) async throws -> CGImage {
        let size = filter.contentRect.size
        guard size.width >= 80, size.height >= 80, size.width <= 5000, size.height <= 5000 else {
            throw DarvisError.unsupported("창 크기 범위 밖 · 창 크기 조절")
        }
        let scale = min(2, 4096 / max(size.width, size.height))
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width * scale); configuration.height = Int(size.height * scale)
        configuration.showsCursor = false; configuration.capturesAudio = false
        configuration.ignoreShadowsSingleWindow = true; configuration.includeChildWindows = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    package static func extract(_ image: CGImage, title: String, step: Int, requireConfident: Bool = true) async throws -> ScreenEvidence {
        guard image.width > 0, image.height > 0, image.width * image.height <= 20_000_000 else { throw DarvisError.invalidRequest }
        var observations: [(text: String, box: CGRect, confidence: Double)] = []
        let stripHeight = min(900, image.height), overlap = 180
        var top = 0
        while top < image.height {
            try Task.checkCancellation()
            let height = min(stripHeight, image.height - top)
            guard let crop = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height)) else { throw DarvisError.invalidRequest }
            for (text, normalized, confidence) in try await ScreenPageReader.recognize(crop) {
                let localY = (1 - normalized.maxY) * Double(height)
                let box = CGRect(x: normalized.minX * Double(image.width), y: Double(top) + localY,
                                 width: normalized.width * Double(image.width), height: normalized.height * Double(height))
                guard !(top > 0 && localY < 4), !(top + height < image.height && localY + box.height > Double(height) - 4) else { continue }
                let item = (text, box, confidence)
                if let index = observations.firstIndex(where: { existing in
                    let intersection = existing.box.intersection(box)
                    let ratio = intersection.isNull ? 0 : intersection.width * intersection.height / max(1, min(existing.box.width * existing.box.height, box.width * box.height))
                    return ratio > 0.65 && (existing.text == text || abs(existing.box.midY - box.midY) < 5)
                }) {
                    if confidence > observations[index].confidence { observations[index] = item }
                } else { observations.append(item) }
            }
            if top + height == image.height { break }
            top += stripHeight - overlap
        }
        observations.sort { lhs, rhs in lhs.box.minY == rhs.box.minY ? lhs.box.minX < rhs.box.minX : lhs.box.minY < rhs.box.minY }
        guard !observations.isEmpty, observations.count <= 1200 else { throw DarvisError.unsupported("읽을 글자 없음 또는 한 화면 읽기 한도 초과") }
        var evidence = ScreenEvidence(url: "darvis-screen://window/" + UUID().uuidString, title: title,
            regions: observations.enumerated().map { index, item in
                ScreenRegion(id: "S\(step)R\(index + 1)", text: item.text, method: "OCR · 화면 픽셀", viewport: 1,
                             x: item.box.minX, y: item.box.minY, width: item.box.width, height: item.box.height, confidence: item.confidence)
            }, viewports: 1, complete: true)
        evidence.scope = "windowViewport"
        evidence.regions = NativeReadingFocus.orderedRows(evidence.regions)
        guard evidence.modelText.utf8.count <= 80_000, !SecretText.containsCredentials(evidence.modelText) else {
            throw DarvisError.unsupported("인증정보 의심·글자 한도 초과 · 저장 안 됨 · 민감한 내용 닫고 다시")
        }
        guard !requireConfident || observations.allSatisfy({ $0.confidence >= 0.65 }) else {
            throw DarvisError.unsupported("부정확한 글자 있음 · 저장·초안 중단됨 · 글자 확대 후 다시")
        }
        return evidence
    }

    package static func approveAndSave(_ image: CGImage, evidence: ScreenEvidence, step: Int, artifacts: WorkArtifacts,
                                      approve: () async throws -> Bool) async throws -> ScreenEvidence {
        try Task.checkCancellation()
        guard try await approve() else { throw DarvisError.unsupported("미리보기 취소됨 · 화면·글자 저장 안 됨") }
        guard evidence.regions.allSatisfy(\.isReadable) else { throw DarvisError.unsupported("확인 필요 영역은 저장·초안 사용 불가") }
        try Task.checkCancellation()
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw DarvisError.invalidRequest }
        var result = evidence
        result.frames = [try artifacts.saveScreen(data, step: step)]; result.scrollOffsets = [0]
        return result
    }
}

@MainActor private final class WindowSelection: NSObject, SCContentSharingPickerObserver {
    private var continuation: CheckedContinuation<SCContentFilter, Error>?
    private var timeout: Task<Void, Never>?
    func select() async throws -> SCContentFilter {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                guard !Task.isCancelled else { finish(.failure(CancellationError())); return }
                let picker = SCContentSharingPicker.shared
                var configuration = SCContentSharingPickerConfiguration()
                configuration.allowedPickerModes = [.singleWindow]
                configuration.allowsChangingSelectedContent = false
                configuration.excludedBundleIDs = [Bundle.main.bundleIdentifier ?? "app.darvis", "com.apple.SecurityAgent", "com.apple.keychainaccess", "com.apple.Passwords"]
                picker.defaultConfiguration = configuration
                picker.add(self); picker.isActive = true; picker.present(using: .window)
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(240)); self?.finish(.failure(DarvisError.unsupported("창 선택 시간 지남"))) } catch {}
                }
            }
        } onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } }
    }
    private func finish(_ result: Result<SCContentFilter, Error>) {
        guard let continuation else { return }
        self.continuation = nil; timeout?.cancel(); timeout = nil
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        if case .failure = result { picker.isActive = false }
        continuation.resume(with: result)
    }
    func stop() { SCContentSharingPicker.shared.isActive = false }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.finish(.failure(DarvisError.unsupported("창 선택 취소됨"))) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in self.finish(.success(filter)) }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.finish(.failure(DarvisError.unsupported("macOS 창 선택 열기 실패: " + error.localizedDescription))) }
    }
}

private enum WindowPreviewChoice { case use, excludeUncertain, retryUncertain, cancel }

@MainActor private final class WindowReadPreview: NSObject {
    private var host: NSWindow?
    private var alert: NSAlert?
    private var continuation: CheckedContinuation<WindowPreviewChoice, Error>?
    private var timeout: Task<Void, Never>?
    private var sourceImage: CGImage?
    private var uncertainRegions: [ScreenRegion] = []
    private var cropView: NSImageView?
    private var regionPicker: NSPopUpButton?
    func show(image: CGImage, evidence: ScreenEvidence, canUse: Bool) async throws -> WindowPreviewChoice {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                guard !Task.isCancelled else { finish(.failure(CancellationError())); return }
                let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
                host.title = "Darvis · 읽은 화면 확인"; host.isReleasedWhenClosed = false
                self.host = host
                let alert = NSAlert(); self.alert = alert
                alert.messageText = canUse ? "이 화면과 읽은 글자를 사용할까요?" : "다시 확인할 글자가 있어요"
                alert.informativeText = "현재 보이는 부분만 읽었습니다. 누락·오독과 민감한 정보가 없는지 확인하세요. 허용하면 화면과 글자가 이 Mac의 작업 기록에 저장되고, 연결된 초안 작성에 아래 글자가 Codex로 전달됩니다. 이미지는 전송하지 않습니다."
                alert.addButton(withTitle: "이 화면과 글자 사용"); alert.addButton(withTitle: "취소")
                if !canUse {
                    alert.informativeText = "확인된 부분은 유지하고, 같은 캡처에서 확인이 필요한 부분만 다시 읽을 수 있어요. 아래에서 원본 조각과 두 읽기 결과를 비교하세요. 제외한 부분은 요약에서도 제외되며, 최종 허용 전에는 화면과 글자를 저장하거나 전송하지 않습니다."
                    alert.buttons[0].isEnabled = false
                    alert.buttons[1].title = "닫기"
                    alert.addButton(withTitle: "확인 필요 영역 제외")
                    alert.addButton(withTitle: "확인 필요 부분 다시 읽기")
                    alert.buttons[3].isEnabled = (evidence.readingRetryCount ?? 0) < NativeRegionReader.retryLimit
                }
                let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 490))
                let view = NSImageView(frame: NSRect(x: 0, y: 220, width: 700, height: 270))
                view.image = NSImage(cgImage: image, size: .zero); view.imageScaling = .scaleProportionallyUpOrDown
                accessory.addSubview(view)
                if !canUse {
                    sourceImage = image; uncertainRegions = evidence.regions.filter { !$0.isReadable }; cropView = view
                    view.frame = NSRect(x: 0, y: 240, width: 700, height: 205)
                    let picker = NSPopUpButton(frame: NSRect(x: 0, y: 455, width: 700, height: 28), pullsDown: false)
                    picker.addItems(withTitles: uncertainRegions.map { "[\($0.id)] \($0.text)" })
                    picker.target = self; picker.action = #selector(selectRegion)
                    picker.setAccessibilityLabel("확인할 화면 부분")
                    regionPicker = picker; accessory.addSubview(picker); selectRegion()
                }
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 210))
                scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
                let text = NSTextView(frame: scroll.bounds)
                text.isEditable = false; text.isSelectable = true; text.font = .systemFont(ofSize: 14)
                text.isVerticallyResizable = true; text.autoresizingMask = [.width]
                text.textContainer?.widthTracksTextView = true
                let uncertain = evidence.regions.filter { !$0.isReadable }.map(\.readingDetails)
                let progress = "확인된 영역 \(evidence.regions.filter(\.isReadable).count)개 유지 · 부분 재확인 \(evidence.readingRetryCount ?? 0)/\(NativeRegionReader.retryLimit)회\n\n"
                text.string = progress + (uncertain.isEmpty ? "" : uncertain.joined(separator: "\n\n") + "\n\n") + evidence.modelText
                scroll.documentView = text; accessory.addSubview(scroll); alert.accessoryView = accessory
                host.center(); host.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
                alert.beginSheetModal(for: host) { response in
                    let choice: WindowPreviewChoice = response == .alertFirstButtonReturn && canUse ? .use :
                        (response == .alertThirdButtonReturn && !canUse ? .excludeUncertain :
                            (response.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3 && !canUse && (evidence.readingRetryCount ?? 0) < NativeRegionReader.retryLimit ? .retryUncertain : .cancel))
                    self.finish(.success(choice))
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(600)); self?.finish(.success(.cancel)) } catch {}
                }
            }
        } onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } }
    }
    @objc private func selectRegion() {
        guard let sourceImage, let regionPicker, uncertainRegions.indices.contains(regionPicker.indexOfSelectedItem) else { return }
        let region = uncertainRegions[regionPicker.indexOfSelectedItem]
        let rect = CGRect(x: region.x, y: region.y, width: region.width, height: region.height)
            .insetBy(dx: -8, dy: -8).integral.intersection(CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height))
        cropView?.image = sourceImage.cropping(to: rect).map { NSImage(cgImage: $0, size: .zero) }
        cropView?.setAccessibilityLabel("원본 화면 조각 \(region.id)")
    }
    private func finish(_ result: Result<WindowPreviewChoice, Error>) {
        guard let continuation else { return }
        self.continuation = nil; timeout?.cancel(); timeout = nil
        if let host, let alert { host.endSheet(alert.window, returnCode: .cancel); alert.window.orderOut(nil); host.orderOut(nil) }
        self.host = nil; self.alert = nil
        sourceImage = nil; uncertainRegions = []; cropView = nil; regionPicker = nil
        continuation.resume(with: result)
    }
}
