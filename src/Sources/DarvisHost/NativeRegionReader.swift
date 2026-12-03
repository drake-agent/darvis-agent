import AppKit
import Vision
import DarvisCore

@MainActor package enum NativeRegionReader {
    package static let retryLimit = 2

    package static func read(_ evidence: ScreenEvidence, image: CGImage) async throws -> ScreenEvidence {
        try Task.checkCancellation()
        var result = evidence
        result.readingFrameHash = try fingerprint(image)
        result.readingRetryCount = 0
        for index in result.regions.indices {
            let region = result.regions[index]
            let typed = RegionValue.parse(region.text) != nil
            let needsCheck = !region.isReadable || typed || (region.text.count <= 32 && region.text.contains(where: \.isNumber))
            result.regions[index].reading = RegionReading(original: .init(text: region.originalText ?? region.text, confidence: region.confidence), needsCheck: needsCheck)
        }
        return try await resolve(result, image: image)
    }

    package static func retry(_ evidence: ScreenEvidence, image: CGImage) async throws -> ScreenEvidence {
        try Task.checkCancellation()
        guard evidence.readingFrameHash == (try fingerprint(image)) else {
            throw DarvisError.unsupported("처음 읽은 화면과 다름 · 창 새로 고르기")
        }
        guard (evidence.readingRetryCount ?? 0) < retryLimit else {
            throw DarvisError.unsupported("부분 재확인 완료 · 글자 확대 후 새로 읽기")
        }
        var result = evidence
        result.readingRetryCount = (result.readingRetryCount ?? 0) + 1
        return try await resolve(result, image: image)
    }

    private static func resolve(_ evidence: ScreenEvidence, image: CGImage) async throws -> ScreenEvidence {
        var result = evidence
        let deadline = Deadline(seconds: 25)
        let unresolved = result.regions.indices.filter { !result.regions[$0].isReadable }
        for index in unresolved.prefix(48) {
            try Task.checkCancellation()
            guard !deadline.expired else { break }
            guard let previous = result.regions[index].reading, previous.attempts.count <= retryLimit else { continue }
            let attempt = try await observe(result.regions[index], image: image, round: previous.attempts.count, deadline: deadline)
            let reading = RegionReadingPolicy.assess(previous, attempt: attempt)
            result.regions[index].reading = reading
            result.regions[index].rereadAttempts = attempt.scales.count
            result.regions[index].rereadMatches = reading.isAccepted ? 2 : 0
            result.regions[index].rereadConflict = !reading.isAccepted
            result.regions[index].crossCheckIssue = reading.issue?.message
            result.regions[index].independentText = attempt.independent?.text
            result.regions[index].independentConfidence = attempt.independent?.confidence
            if let accepted = reading.acceptedText, !RegionReadingPolicy.sameText(previous.original.text, accepted) {
                result.regions[index].originalText = previous.original.text
                result.regions[index].text = accepted
            }
        }
        try Task.checkCancellation()
        let observations = result.regions.flatMap { $0.reading?.attempts ?? [] }.flatMap { $0.vision.map(\.text) + [$0.independent?.text ?? ""] }
        guard !SecretText.containsCredentials(result.modelText), !observations.contains(where: SecretText.containsCredentials) else {
            throw DarvisError.unsupported("다시 읽은 글자에 인증정보 의심 · 저장 안 됨")
        }
        return result
    }

    private static func observe(_ region: ScreenRegion, image: CGImage, round: Int, deadline: Deadline) async throws -> RegionReadAttempt {
        let original = region.reading?.original.text ?? region.text
        let singleDigit = original.count == 1 && original.first?.isNumber == true
        let asciiNumber = original.count <= 32 && original.contains(where: \.isNumber) && original.unicodeScalars.allSatisfy { $0.value < 128 }
        let rect = CGRect(x: region.x, y: region.y, width: region.width, height: region.height)
            .insetBy(dx: singleDigit ? -2 : -6, dy: singleDigit ? -2 : -4)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard let raw = image.cropping(to: rect), let crop = readingImage(raw) else { return .init() }
        var attempt = RegionReadAttempt(), lastCrop: CGImage?
        let scales = singleDigit ? Array((2 + round)...(5 + round)) : [2 + round, 3 + round]
        for scale in scales {
            try Task.checkCancellation()
            guard !deadline.expired, crop.width * crop.height * scale * scale < 4_000_000,
                  let context = CGContext(data: nil, width: crop.width * scale + 32, height: crop.height * scale + 32,
                                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { break }
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            context.interpolationQuality = .high
            context.draw(crop, in: CGRect(x: 16, y: 16, width: crop.width * scale, height: crop.height * scale))
            guard let enlarged = context.makeImage() else { break }
            lastCrop = enlarged; attempt.scales.append(scale)
            let lines = try await ScreenPageReader.recognize(enlarged, languageCorrection: !asciiNumber,
                                                            languages: asciiNumber ? ["en-US"] : ["ko-KR", "en-US"])
            if lines.count == 1, lines[0].2 >= 0.5 { attempt.vision.append(.init(text: lines[0].0, confidence: lines[0].2)) }
            if attempt.vision.count == 2 { break }
        }
        let candidate = attempt.vision.first?.text ?? original
        if let lastCrop, let selected = RegionValue.parse(candidate), !deadline.expired {
            let independentCrop = selected.suffix.isEmpty ? lastCrop : try await prefixImage(lastCrop, candidate: candidate, token: selected.token)
            if let independentCrop {
                do { attempt.independent = try await NativeOCRCrossCheck.read(independentCrop) }
                catch is CancellationError { throw CancellationError() }
                catch { attempt.issue = .independentUnavailable }
            }
        }
        return attempt
    }

    private static func readingImage(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var edges = [UInt8]()
        for x in 0..<image.width { edges.append(pixels[x]); edges.append(pixels[(image.height - 1) * image.width + x]) }
        for y in 0..<image.height { edges.append(pixels[y * image.width]); edges.append(pixels[y * image.width + image.width - 1]) }
        edges.sort()
        let background = Int(edges[edges.count / 2]), invert = background < 128
        let white = max(1, invert ? 255 - background : background)
        for index in 0..<(image.width * image.height) {
            let value = invert ? 255 - Int(pixels[index]) : Int(pixels[index])
            pixels[index] = UInt8(min(255, value * 255 / white))
        }
        return context.makeImage()
    }

    private static func prefixImage(_ image: CGImage, candidate: String, token: String) async throws -> CGImage? {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ko-KR", "en-US"]
            request.usesLanguageCorrection = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            guard let text = request.results?.first?.topCandidates(1).first,
                  RegionReadingPolicy.sameText(text.string, candidate), text.string.hasPrefix(token),
                  let box = try text.boundingBox(for: text.string.startIndex..<text.string.index(text.string.startIndex, offsetBy: token.count))?.boundingBox else { return nil }
            let rect = CGRect(x: box.minX * Double(image.width), y: (1 - box.maxY) * Double(image.height),
                              width: box.width * Double(image.width), height: box.height * Double(image.height))
                .insetBy(dx: -8, dy: -8).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return image.cropping(to: rect)
        }.value
    }

    private static func fingerprint(_ image: CGImage) throws -> String {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw DarvisError.invalidRequest }
        return data.sha256Hex
    }
}
