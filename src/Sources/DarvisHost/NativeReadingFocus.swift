import AppKit
import ApplicationServices
import ScreenCaptureKit
import DarvisCore

@MainActor package enum NativeReadingFocus {
    package static func body(of window: SCWindow, image: CGImage) -> (area: CGRect?, issue: String?) {
        guard AXIsProcessTrusted() else { return (nil, "본문 위치 확인에 필요한 손쉬운 사용 권한이 없음") }
        guard let pid = window.owningApplication?.processID else { return (nil, "선택한 창의 앱을 확인하지 못함") }
        guard let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, window.windowID) as? [[String: Any]],
              let entry = entries.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == window.windowID && ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }),
              let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              let selectedFrame = CGRect(dictionaryRepresentation: bounds), selectedFrame.width > 0, selectedFrame.height > 0 else {
            return (nil, "선택한 창 번호의 화면 경계를 확인하지 못함")
        }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.2)
        let windows = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let matches = windows.filter {
            guard let frame = frame($0) else { return false }
            return abs(frame.minX - selectedFrame.minX) < 3 && abs(frame.minY - selectedFrame.minY) < 3 &&
                abs(frame.width - selectedFrame.width) < 3 && abs(frame.height - selectedFrame.height) < 3
        }
        guard matches.count == 1 else {
            NSLog("Darvis body geometry: selected=%@ capture=%@ AX=%@", String(describing: selectedFrame), String(describing: window.frame), String(describing: windows.compactMap { frame($0) }))
            return (nil, "선택한 창과 일치하는 앱 창 경계를 하나로 확인하지 못함")
        }
        var queue: [(AXUIElement, CGRect)] = [(matches[0], selectedFrame)]
        var candidates: [CGRect] = [], browserContainers: [CGRect] = [], visited: [AXUIElement] = [], index = 0
        let chrome = window.owningApplication?.bundleIdentifier == LaunchableApp.chrome.bundleID
        let deadline = Deadline(seconds: 1.5)
        while index < queue.count, index < 180, !deadline.expired {
            let (element, clip) = queue[index]; index += 1
            if visited.contains(where: { CFEqual($0, element) }) { continue }
            visited.append(element)
            let role = attribute(element, kAXRoleAttribute) as? String ?? ""
            if role == kAXToolbarRole || role == kAXMenuBarRole { continue }
            let bounds = frame(element)?.intersection(clip) ?? clip
            if bounds.isNull || bounds.isEmpty { continue }
            if chrome, role == kAXGroupRole, bounds.minY >= selectedFrame.minY + 40,
               bounds.width >= selectedFrame.width * 0.95, bounds.height >= selectedFrame.height * 0.5,
               abs(bounds.maxY - selectedFrame.maxY) < 3 {
                browserContainers.append(bounds)
            }
            if role == kAXTextAreaRole || role == "AXWebArea" { candidates.append(bounds); continue }
            let childClip = role == kAXScrollAreaRole ? bounds : clip
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(180) {
                queue.append((child, childClip))
            }
        }
        guard index >= queue.count else { return (nil, "본문 위치 탐색 시간 또는 영역 수 한도에 도달함") }
        guard let body = choose(candidates.isEmpty ? browserContainers : candidates, in: selectedFrame) else { return (nil, "앱이 제공한 본문 위치가 없거나 여러 영역으로 나뉨") }
        return (CGRect(x: (body.minX - selectedFrame.minX) * Double(image.width) / selectedFrame.width,
                      y: (body.minY - selectedFrame.minY) * Double(image.height) / selectedFrame.height,
                      width: body.width * Double(image.width) / selectedFrame.width,
                      height: body.height * Double(image.height) / selectedFrame.height), nil)
    }

    package static func choose(_ candidates: [CGRect], in window: CGRect) -> CGRect? {
        var areas: [CGRect] = []
        for candidate in candidates {
            let clipped = candidate.intersection(window)
            if !clipped.isNull && clipped.width >= window.width * 0.45 && clipped.height >= window.height * 0.25 {
                areas.append(clipped)
            }
        }
        areas.sort { lhs, rhs in
            let left: CGFloat = lhs.width * lhs.height
            let right: CGFloat = rhs.width * rhs.height
            return left > right
        }
        guard let largest = areas.first else { return nil }
        for other in areas.dropFirst() {
            let overlap = largest.intersection(other)
            if overlap.isNull || overlap.width * overlap.height < other.width * other.height * 0.9 { return nil }
        }
        return largest
    }

    package static func select(_ evidence: ScreenEvidence, body: CGRect?) -> ScreenEvidence {
        guard let body, !body.isNull, body.width > 0, body.height > 0 else { return evidence }
        var result = evidence
        let outside = evidence.regions.filter {
            let box = CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            return box.intersection(body).isNull
        }
        result.regions.removeAll { region in outside.contains { $0.id == region.id } }
        guard !result.regions.isEmpty else { return evidence }
        result.automaticallyExcludedRegionIDs = outside.map(\.id)
        result.readingArea = .init(x: body.minX, y: body.minY, width: body.width, height: body.height,
                                  method: "선택한 창의 접근성 콘텐츠 영역과 스크롤 경계")
        return result
    }

    package static func readBody(_ evidence: ScreenEvidence, image: CGImage, body: CGRect?, step: Int) async throws -> ScreenEvidence {
        guard let body else { return evidence }
        let rect = body.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !rect.isEmpty, let crop = image.cropping(to: rect) else { return evidence }
        var result = select(evidence, body: rect)
        guard result.readingArea != nil else { return evidence }
        let reading = try await NativeWindowReader.extract(crop, title: evidence.title, step: step, requireConfident: false)
        for (index, region) in reading.regions.enumerated() {
            var translated = region
            translated.id = "S\(step)R\(evidence.regions.count + index + 1)"
            translated.x += rect.minX; translated.y += rect.minY
            translated.method = "OCR · 본문 영역 분할"
            let box = CGRect(x: translated.x, y: translated.y, width: translated.width, height: translated.height)
            if let match = result.regions.firstIndex(where: { existing in
                let other = CGRect(x: existing.x, y: existing.y, width: existing.width, height: existing.height)
                let overlap = other.intersection(box)
                return !overlap.isNull && overlap.width * overlap.height / max(1, min(other.width * other.height, box.width * box.height)) > 0.65 && abs(other.midY - box.midY) < 5
            }) {
                if translated.confidence > result.regions[match].confidence { result.regions[match] = translated }
            } else { result.regions.append(translated) }
        }
        result.regions = orderedRows(result.regions)
        return result
    }

    package static func orderedRows(_ regions: [ScreenRegion]) -> [ScreenRegion] {
        var rows: [[ScreenRegion]] = []
        for region in regions.sorted(by: { $0.y + $0.height / 2 < $1.y + $1.height / 2 }) {
            if let first = rows.last?.first,
               abs(region.y + region.height / 2 - first.y - first.height / 2) <= max(3, min(region.height, first.height) * 0.45) {
                rows[rows.count - 1].append(region)
            } else { rows.append([region]) }
        }
        return rows.enumerated().flatMap { index, row in row.sorted { $0.x < $1.x }.map { region in
            var result = region; result.readingRow = index + 1; return result
        } }
    }

    package nonisolated static func agrees(_ original: String, _ retry: String) -> Bool {
        RegionReadingPolicy.sameText(original, retry)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = attribute(element, kAXPositionAttribute), let s = attribute(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size),
              point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite else { return nil }
        return CGRect(origin: point, size: size)
    }
}
