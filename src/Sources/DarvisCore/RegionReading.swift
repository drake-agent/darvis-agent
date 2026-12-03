import Foundation

public struct OCRReading: Codable, Sendable, Equatable {
    public var text: String
    public var confidence: Double
    public init(text: String, confidence: Double) { self.text = text; self.confidence = confidence }
}

public enum RegionReadingIssue: String, Codable, Sendable {
    case pending, incomplete, visionConflict, independentUnavailable, weakEvidence
    case currency, sign, value, precision, kind, prose, originalConfidence

    public var message: String {
        switch self {
        case .pending: "이 부분의 대조를 아직 끝내지 못했어요"
        case .incomplete: "확대해서 두 번 읽을 근거가 부족해요"
        case .visionConflict: "확대해서 읽은 두 결과가 달라요"
        case .independentUnavailable: "별도 OCR로 이 부분을 읽지 못했어요"
        case .weakEvidence: "글자는 일치하지만 별도 OCR의 근거가 약해요"
        case .currency: "두 OCR이 읽은 통화 기호가 달라요"
        case .sign: "두 OCR이 읽은 양수·음수 부호가 달라요"
        case .value: "두 OCR이 읽은 값이 달라요"
        case .precision: "두 OCR이 읽은 소수 자릿수가 달라요"
        case .kind: "두 OCR이 읽은 값의 형식이 달라요"
        case .prose: "코드 뒤의 본문까지 바뀌어 사용할 수 없어요"
        case .originalConfidence: "원래 화면에서 읽은 글자의 근거가 너무 약해요"
        }
    }
}

public struct RegionValue: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case number, date, code }
    public var kind: Kind
    public var token: String
    public var suffix: String
    public var currency: String
    public var sign: String
    public var magnitude: String
    public var fraction: String
    public var percent: Bool

    public static func parse(_ text: String) -> Self? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = value.replacingOccurrences(of: "−", with: "-").filter { !$0.isWhitespace }
        func matches(_ pattern: String, _ input: String) -> Bool { input.range(of: pattern, options: .regularExpression) != nil }
        if matches(#"^[0-9]{4}[-/.][0-9]{2}[-/.][0-9]{2}$"#, compact) {
            return .init(kind: .date, token: value, suffix: "", currency: "", sign: "",
                         magnitude: compact.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-"), fraction: "", percent: false)
        }
        if matches(#"^[₩$€£¥]?[+-]?(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]+)?%?$"#, compact) {
            var digits = compact
            let currency = currencyPrefix(digits)
            if !currency.isEmpty { digits.removeFirst() }
            let sign = digits.first == "-" || digits.first == "+" ? String(digits.removeFirst()) : ""
            let percent = digits.last == "%"
            if percent { digits.removeLast() }
            let parts = digits.replacingOccurrences(of: ",", with: "").split(separator: ".", omittingEmptySubsequences: false)
            return .init(kind: .number, token: value, suffix: "", currency: currency, sign: sign,
                         magnitude: String(parts[0]), fraction: parts.count == 2 ? String(parts[1]) : "", percent: percent)
        }
        if let range = value.range(of: #"^[A-Za-z]+-?[0-9]+(?:-[0-9]+)*(?=$|[:\s])"#, options: .regularExpression) {
            let token = String(value[range])
            return .init(kind: .code, token: token, suffix: String(value[range.upperBound...]), currency: "", sign: "", magnitude: token, fraction: "", percent: false)
        }
        return nil
    }

    public static func currencyPrefix(_ text: String) -> String {
        guard let first = text.first(where: { !$0.isWhitespace }), "₩$€£¥".contains(first) else { return "" }
        return String(first)
    }

    public func difference(from text: String) -> RegionReadingIssue? {
        if kind == .number && currency != Self.currencyPrefix(text) { return .currency }
        guard let other = Self.parse(text), other.kind == kind, other.suffix.isEmpty else { return .kind }
        if sign != other.sign { return .sign }
        if percent != other.percent { return .kind }
        if magnitude != other.magnitude { return .value }
        if fraction.count != other.fraction.count { return .precision }
        if fraction != other.fraction { return .value }
        return nil
    }
}

public struct RegionReadAttempt: Codable, Sendable, Equatable {
    public var scales: [Int]
    public var vision: [OCRReading]
    public var independent: OCRReading?
    public var issue: RegionReadingIssue?
    public init(scales: [Int] = [], vision: [OCRReading] = [], independent: OCRReading? = nil, issue: RegionReadingIssue? = nil) {
        self.scales = scales; self.vision = vision; self.independent = independent; self.issue = issue
    }
}

public struct RegionReading: Codable, Sendable, Equatable {
    public var original: OCRReading
    public var attempts: [RegionReadAttempt]
    public var acceptedText: String?
    public var issue: RegionReadingIssue?
    public var value: RegionValue? { RegionValue.parse(acceptedText ?? original.text) }
    public var isAccepted: Bool { acceptedText != nil && issue == nil }
    public init(original: OCRReading, needsCheck: Bool) {
        self.original = original; attempts = []
        acceptedText = needsCheck ? nil : original.text
        issue = needsCheck ? .pending : nil
    }
}

public enum RegionReadingPolicy {
    public static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        let normalize: (String) -> String = { $0.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "−", with: "-").filter { !$0.isWhitespace } }
        let left = normalize(lhs)
        return (left.count >= 2 || (left.count == 1 && left.first?.isNumber == true)) && left == normalize(rhs)
    }

    public static func permits(_ original: String, candidate: String, visionConfidence: Double, other: OCRReading) -> Bool {
        crossCheckIssue(original, candidate: candidate, visionConfidence: visionConfidence, other: other) == nil
    }

    public static func crossCheckIssue(_ original: String, candidate: String, visionConfidence: Double, other: OCRReading) -> RegionReadingIssue? {
        guard let proposed = RegionValue.parse(candidate) else { return .kind }
        if let previous = RegionValue.parse(original) {
            if previous.kind != proposed.kind || previous.percent != proposed.percent { return .kind }
            if previous.currency != proposed.currency { return .currency }
            if previous.sign != proposed.sign { return .sign }
        }
        if let difference = proposed.difference(from: other.text) { return difference }
        guard other.confidence.isFinite, other.confidence >= 0.85, other.confidence <= 1,
              visionConfidence.isFinite, visionConfidence >= 0.5, visionConfidence <= 1 else { return .weakEvidence }
        if proposed.suffix.isEmpty {
            return sameText(original, candidate) || visionConfidence >= 0.9 ? nil : .weakEvidence
        }
        guard let previous = RegionValue.parse(original), previous.kind == .code, previous.suffix == proposed.suffix else { return .prose }
        let compact: (String) -> String = { $0.lowercased().replacingOccurrences(of: "-", with: "") }
        return compact(previous.token) == compact(proposed.token) ? nil : .value
    }

    public static func assess(_ previous: RegionReading, attempt: RegionReadAttempt) -> RegionReading {
        var result = previous, attempt = attempt
        result.acceptedText = nil
        let valid = attempt.vision.filter { $0.confidence.isFinite && $0.confidence >= 0.5 && $0.confidence <= 1 }
        var issue: RegionReadingIssue?
        if !previous.original.confidence.isFinite || previous.original.confidence < 0.5 || previous.original.confidence > 1 { issue = .originalConfidence }
        else if valid.count != 2 { issue = .incomplete }
        else if !sameText(valid[0].text, valid[1].text) { issue = .visionConflict }
        else if previous.original.confidence < 0.65 && attempt.scales.count != 2 { issue = .weakEvidence }
        else if RegionValue.parse(valid[0].text) != nil {
            if let other = attempt.independent {
                issue = crossCheckIssue(previous.original.text, candidate: valid[0].text, visionConfidence: valid.map(\.confidence).min() ?? 0, other: other)
            } else { issue = .independentUnavailable }
        } else if RegionValue.parse(previous.original.text) != nil || !sameText(previous.original.text, valid[0].text) { issue = .value }
        if issue == nil { result.acceptedText = valid[0].text }
        result.issue = issue; attempt.issue = issue
        result.attempts.append(attempt)
        return result
    }
}
