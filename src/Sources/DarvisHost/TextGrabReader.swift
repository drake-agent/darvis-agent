import AppKit
import Vision
import DarvisCore

package struct TextGrabReading: Sendable, Equatable {
    package var text: String
    package var kind: TextGrabKind
    package var engine: String
    package var milliseconds: Int
}

package enum TextGrabReader {
    package static func read(_ image: CGImage, server: OpenOCRServer = .shared, wait: TimeInterval = 12) async -> TextGrabReading? {
        let started = ContinuousClock.now
        func elapsed() -> Int { Int((ContinuousClock.now - started).inSeconds * 1000) }
        if let payload = barcode(in: image) {
            return TextGrabReading(text: payload, kind: .code, engine: "barcode", milliseconds: elapsed())
        }
        async let vision = visionText(image)
        let open = await server.read(image, wait: wait)
        let reference = await vision
        let raw: String, engine: String
        if let open, !open.isEmpty {
            raw = reference.isEmpty ? open : TextGrabText.merge(primary: open, reference: reference)
            engine = "paddleocr-vl"
        } else {
            raw = reference; engine = "vision"
        }
        let text = TextGrabText.clean(raw)
        guard !text.isEmpty else { return nil }
        return TextGrabReading(text: text, kind: TextGrabText.kind(of: text), engine: engine, milliseconds: elapsed())
    }

    package static func barcode(in image: CGImage) -> String? {
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).lazy.compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    package static func visionText(_ image: CGImage) async -> String {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ko-KR", "en-US"]
            request.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: image).perform([request])
            let items = (request.results ?? []).compactMap { observation -> (CGRect, String)? in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                return (observation.boundingBox, text)
            }
            return lines(items)
        }.value
    }

    package static func lines(_ items: [(CGRect, String)]) -> String {
        var groups: [(center: CGFloat, height: CGFloat, items: [(CGRect, String)])] = []
        for item in items.sorted(by: { $0.0.midY > $1.0.midY }) {
            if let last = groups.indices.last, abs(groups[last].center - item.0.midY) < max(groups[last].height, item.0.height) * 0.5 {
                groups[last].items.append(item)
            } else {
                groups.append((item.0.midY, item.0.height, [item]))
            }
        }
        return groups.map { $0.items.sorted { $0.0.minX < $1.0.minX }.map(\.1).joined(separator: " ") }.joined(separator: "\n")
    }
}

package actor OpenOCRServer {
    package static let shared = OpenOCRServer()

    package static var home: URL {
        if let custom = ProcessInfo.processInfo.environment["DARVIS_OCR_HOME"] { return URL(fileURLWithPath: custom) }
        return DarvisProfile.supportDirectory.appendingPathComponent("ocr")
    }
    package static var socket: URL { home.appendingPathComponent("ocr.sock") }
    package static var python: URL {
        if let custom = ProcessInfo.processInfo.environment["DARVIS_OCR_PYTHON"] { return URL(fileURLWithPath: custom) }
        return home.appendingPathComponent("venv/bin/python")
    }
    package static var script: URL? {
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent("OCR/darvis-ocr-server.py")) }
        if let custom = ProcessInfo.processInfo.environment["DARVIS_OCR_SCRIPT"] { candidates.insert(URL(fileURLWithPath: custom), at: 0) }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        var folder = executable.deletingLastPathComponent()
        for _ in 0..<5 {
            candidates.append(folder.appendingPathComponent("scripts/darvis-ocr-server.py"))
            folder.deleteLastPathComponent()
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    package static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: python.path) && script != nil
    }

    private var child: Process?
    private var startedAt: ContinuousClock.Instant?
    private var failedAt: ContinuousClock.Instant?

    package func warm() {
        guard Self.isInstalled, !Self.listening(), child?.isRunning != true, let script = Self.script else { return }
        if let child, !child.isRunning, child.terminationStatus != 0 || startedAt.map({ ContinuousClock.now - $0 < .seconds(60) }) == true {
            failedAt = ContinuousClock.now; self.child = nil
        }
        if let failedAt, ContinuousClock.now - failedAt < .seconds(60) { return }
        let process = Process() // pattern-ok:
        process.executableURL = Self.python
        process.arguments = [script.path]
        var environment = ProcessInfo.processInfo.environment
        environment["DARVIS_OCR_HOME"] = Self.home.path
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let log = Self.home.appendingPathComponent("ocr-server.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        process.standardError = (try? FileHandle(forWritingTo: log)) ?? FileHandle.nullDevice
        do { try process.run(); child = process; startedAt = ContinuousClock.now } catch { child = nil }
    }

    package func read(_ image: CGImage, wait: TimeInterval = 12, timeout: TimeInterval? = nil) async -> String? {
        guard Self.isInstalled else { return nil }
        warm()
        let deadline = Deadline(seconds: wait)
        while !Self.listening() {
            guard !deadline.expired, child?.isRunning ?? false else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        let remaining = timeout ?? (max(2, deadline.remainingSeconds) + Double(image.width * image.height) / 400_000)
        return await Task.detached { Self.request(png, timeout: remaining) }.value
    }

    package nonisolated static func listening() -> Bool {
        let fd = connect(timeout: 0.2)
        if fd >= 0 { close(fd); return true }
        return false
    }

    private nonisolated static func connect(timeout: TimeInterval) -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = socket.path.utf8CString
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in path.withUnsafeBytes { raw.copyMemory(from: $0) } }
        var time = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(fd); return -1 }
        return fd
    }

    private nonisolated static func request(_ png: Data, timeout: TimeInterval) -> String? {
        let fd = connect(timeout: 2)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var time = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        var message = Data("DVO1".utf8)
        var length = UInt32(png.count).bigEndian
        message.append(Data(bytes: &length, count: 4))
        message.append(png)
        let sent = message.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let n = send(fd, buffer.baseAddress! + offset, buffer.count - offset, 0)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard sent else { return nil }
        var reply = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
        while !reply.contains(0x0A) {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            reply.append(contentsOf: chunk[0..<n])
            if reply.count > 4_000_000 { return nil }
        }
        guard let line = reply.split(separator: 0x0A).first,
              let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let text = object["text"] as? String else { return nil }
        return text
    }
}
