import AppKit
import DarvisCore

package enum NativeOCRCrossCheck {
    package static func read(_ image: CGImage) async throws -> OCRReading? {
        guard let executable = executable else { return nil }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), png.count <= 2_000_000 else { return nil }
        var command = ChildProcess.Command(executable: executable,
                                           arguments: ["stdin", "stdout", "-l", "eng", "--psm", "7", "-c", "tessedit_create_tsv=1"],
                                           environment: environment(executable), input: png)
        command.discardsStderr = true
        let result = await ChildProcess.spawn(command, timeout: timeLimit)
        try Task.checkCancellation()
        guard result.status == 0 else {
            throw DarvisError.transport(result.status == -1 && result.output == "cancelled" ? "독립 OCR 확인 시간 지남" : "독립 OCR 확인 실패")
        }
        let output = Data(result.output.utf8)
        guard output.count <= 64_000 else { throw DarvisError.invalidRequest }
        return parse(output)
    }

    static let timeLimit: TimeInterval = 2

    private static func environment(_ executable: URL) -> [String: String] {
        let models = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tessdata")
        var environment = ProcessInfo.processInfo.environment
        if FileManager.default.fileExists(atPath: models.appendingPathComponent("eng.traineddata").path) {
            environment["TESSDATA_PREFIX"] = models.path
        }
        environment["OMP_THREAD_LIMIT"] = "1"
        return environment
    }

    private static var executable: URL? {
        if let resources = Bundle.main.resourceURL {
            let bundled = resources.appendingPathComponent("OCR/bin/tesseract")
            if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        }
        if Bundle.main.bundleIdentifier == nil {
            let development = URL(fileURLWithPath: "/opt/homebrew/bin/tesseract")
            if FileManager.default.isExecutableFile(atPath: development.path) { return development }
        }
        return nil
    }

    package static func parse(_ data: Data) -> OCRReading? {
        guard let tsv = String(data: data, encoding: .utf8) else { return nil }
        var words: [String] = [], scores: [Double] = [], lines = Set<String>()
        for row in tsv.split(separator: "\n").dropFirst() {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 12, fields[0] == "5", !fields[11].isEmpty else { continue }
            guard let score = Double(fields[10]), score.isFinite, score >= 0, score <= 100 else { return nil }
            words.append(String(fields[11])); scores.append(score / 100)
            lines.insert(fields[1...4].joined(separator: ":"))
        }
        guard lines.count == 1, !words.isEmpty, words.count <= 8, let confidence = scores.min() else { return nil }
        return OCRReading(text: words.joined(separator: " "), confidence: confidence)
    }
}
