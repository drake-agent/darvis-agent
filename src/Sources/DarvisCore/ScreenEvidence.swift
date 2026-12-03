import Foundation

public struct ScreenRegion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var method: String
    public var viewport: Int
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var confidence: Double
    public var rereadAttempts: Int?
    public var rereadMatches: Int?
    public var originalText: String?
    public var rereadConflict: Bool?
    public var readingRow: Int?
    public var independentText: String?
    public var independentConfidence: Double?
    public var crossCheckIssue: String?
    public var reading: RegionReading?
    public var isReadable: Bool { reading?.isAccepted ?? (rereadConflict != true && (confidence >= 0.65 || (confidence >= 0.5 && rereadMatches == 2 && rereadAttempts == 2))) }
    public var readingDetails: String {
        guard let reading else { return "확인 필요 [\(id)] \(crossCheckIssue ?? "읽기 근거 부족"): \(text)" }
        var lines = ["확인 필요 [\(id)] \(reading.issue?.message ?? "다시 확인해 주세요")", "최초 읽기: \(reading.original.text)"]
        if let attempt = reading.attempts.last {
            lines += attempt.vision.enumerated().map { "확대 읽기 \($0.offset + 1): \($0.element.text)" }
            if let other = attempt.independent {
                lines.append("별도 읽기: \(other.text) · 신뢰도 \(Int(other.confidence * 100))%")
            } else { lines.append("별도 읽기: 결과 없음") }
            lines.append("이 영역의 확인 시도: \(reading.attempts.count)회")
        }
        return lines.joined(separator: "\n")
    }
    public init(id: String, text: String, method: String, viewport: Int, x: Double, y: Double, width: Double, height: Double, confidence: Double = 1) {
        self.id = id; self.text = text; self.method = method; self.viewport = viewport
        self.x = x; self.y = y; self.width = width; self.height = height; self.confidence = confidence
    }
}

public struct ScreenReadingArea: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var method: String
    public init(x: Double, y: Double, width: Double, height: Double, method: String) {
        self.x = x; self.y = y; self.width = width; self.height = height; self.method = method
    }
}

public struct ScreenEvidence: Codable, Sendable, Equatable {
    public var url: String
    public var title: String
    public var regions: [ScreenRegion]
    public var viewports: Int
    public var complete: Bool
    public var issue: String?
    public var capturedAt: Date
    public var frames: [WorkArtifact] = []
    public var scrollOffsets: [Double] = []
    public var scope: String?
    public var excludedRegionIDs: [String]?
    public var readingArea: ScreenReadingArea?
    public var readingAreaIssue: String?
    public var automaticallyExcludedRegionIDs: [String]?
    public var readingFrameHash: String?
    public var readingRetryCount: Int?
    public var scopeDescription: String {
        let body = readingArea == nil ? (readingAreaIssue.map { $0 + " · 창 전체 영역을 확인 · " } ?? "") : "앱이 제공한 본문 위치로 읽기 영역 자동 선택 · 본문 밖 영역 \((automaticallyExcludedRegionIDs ?? []).joined(separator: ", "))은 글자 근거에서 제외 · "
        if scope == "windowViewportSelection" {
            return body + "선택한 창에서 확인 필요 영역 \((excludedRegionIDs ?? []).joined(separator: ", "))을 사용자 선택으로 제외하고 읽음 · 제외한 글자·문서 전체·가려진 내용·도형의 의미는 미확인"
        }
        return scope == "windowViewport" ? body + "선택한 창의 보이는 부분만 읽음 · 문서 전체·가려진 내용·도형의 의미는 미확인" : "페이지 끝까지 확인"
    }
    public init(url: String, title: String, regions: [ScreenRegion], viewports: Int, complete: Bool, issue: String? = nil) {
        self.url = url; self.title = title; self.regions = regions; self.viewports = viewports
        self.complete = complete; self.issue = issue; capturedAt = Date()
    }
    public var modelText: String {
        let content = regions.map { region -> String in
            var text = "[\(region.id)] \(region.text)"
            if let row = region.readingRow { text += "\n(화면 행 \(row) · 왼쪽 \(Int(region.x.rounded()))px)" }
            if let original = region.originalText { text += "\n(확대 재읽기 교정 · 최초 인식: \(original))" }
            if region.rereadMatches == 2 { text += "\n(확대 재읽기 2회 일치 · 최초 OCR 신뢰도 \(Int(region.confidence * 100))% 유지 · 정확성 보장은 아님)" }
            if let checked = region.independentText { text += "\n(별도 OCR Tesseract 대조: \(checked))" }
            return text
        }.joined(separator: "\n\n")
        return "\(title)\n\(url)\n화면 읽기: \(complete ? "완료" : "미완료") · \(viewports)개 화면\n범위: \(complete ? scopeDescription : (issue ?? "확인 필요"))\n" + content
    }
}
