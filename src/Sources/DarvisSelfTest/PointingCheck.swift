import Foundation
import CoreGraphics
import ImageIO
import DarvisCore
import DarvisHost

extension SelfTest {
    static func pointingChecks() async throws {
        try strokeDetectionCheck()
        try pointingGeometryCheck()
        try markerCheck()
        try attachmentCodingCheck()
        try pruneCheck()
        try await pointedTurnCheck()
    }

    static func strokeDetectionCheck() throws {
        var detector = StrokeDetector(), time: TimeInterval = 0
        func move(to end: CGPoint, steps: Int) -> [StrokeDetector.Event] {
            let start = detector.path.last ?? .zero
            return (1...steps).compactMap { step in
                time += 1.0 / 60
                let t = CGFloat(step) / CGFloat(steps)
                return detector.add(CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), at: time)
            }
        }
        func rest(_ seconds: TimeInterval) -> [StrokeDetector.Event] {
            let point = detector.path.last ?? .zero
            return (0..<Int(seconds * 60)).compactMap { _ in time += 1.0 / 60; return detector.add(point, at: time) }
        }
        _ = detector.add(CGPoint(x: 100, y: 100), at: 0)
        try require(move(to: CGPoint(x: 140, y: 100), steps: 10).isEmpty && rest(0.5).isEmpty,
                    "a 40 pt move then a rest is not a stroke (too short)")
        try require(move(to: CGPoint(x: 180, y: 100), steps: 10).isEmpty, "the path keeps growing past the short wiggle")
        let moved = time
        let dwell = rest(0.4)
        guard dwell.count == 1, case .stroke(let first) = dwell[0] else { throw CheckError.failed("dwell after 60 pt ends a stroke") }
        try require(abs(first.endTime - moved) < 0.1 && first.bounds.width >= 59 && first.points.first == CGPoint(x: 100, y: 100),
                    "the stroke ends when the cursor stopped and covers the whole path")
        try require(rest(0.6).isEmpty, "resting longer never makes a second stroke")
        try require(move(to: CGPoint(x: 160, y: 300), steps: 20).isEmpty, "drawing the next stroke")
        guard case .stroke(let second)? = detector.release(at: time + 0.01) else { throw CheckError.failed("release ends a stroke in progress") }
        try require(second.bounds.height >= 199 && detector.release(at: time + 0.02) == nil, "release ends it once")
        for index in 3...6 {
            _ = move(to: CGPoint(x: 160 + CGFloat(index) * 80, y: 300), steps: 10)
            let events = rest(0.4)
            if index <= 5 {
                guard events.count == 1, case .stroke = events[0] else { throw CheckError.failed("stroke \(index) is captured") }
            } else {
                try require(events == [.ignored] && detector.strokeCount == 6, "the sixth stroke is ignored")
            }
        }
        var jitter = StrokeDetector()
        _ = jitter.add(CGPoint(x: 10, y: 10), at: 0)
        var jitterEvents: [StrokeDetector.Event] = []
        for step in 1...240 {
            if let event = jitter.add(CGPoint(x: 10 + Double(step % 3), y: 10), at: Double(step) / 60) { jitterEvents.append(event) }
        }
        try require(jitterEvents.isEmpty, "a few points of hand jitter for 4 s never become a stroke")
    }

    static func pointingGeometryCheck() throws {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let middle = PointingGeometry.crop(around: CGRect(x: 700, y: 400, width: 100, height: 60), in: display)
        try require(middle == CGRect(x: 550, y: 280, width: 400, height: 300), "small box: 120 pt padding, grown to 400×300 around its centre (\(middle))")
        let big = PointingGeometry.crop(around: CGRect(x: 300, y: 200, width: 600, height: 400), in: display)
        try require(big == CGRect(x: 0, y: 0, width: 1200, height: 800), "big box: half its size as padding, clamped at the corner (\(big))")
        let corner = PointingGeometry.crop(around: CGRect(x: 1490, y: 970, width: 10, height: 8), in: display)
        try require(corner.maxX == display.maxX && corner.maxY == display.maxY && corner.width == 400 && corner.height == 300,
                    "a box at the edge shifts inside the display, keeping its size (\(corner))")
        let whole = PointingGeometry.crop(around: CGRect(x: 10, y: 10, width: 1400, height: 900), in: display)
        try require(whole == display, "a box nearly the size of the display crops the whole display")
        let second = CGRect(x: 1512, y: -200, width: 1920, height: 1080)
        let other = PointingGeometry.crop(around: CGRect(x: 1520, y: -190, width: 20, height: 20), in: second)
        try require(second.contains(other) && other.minX == 1512 && other.minY == -200, "crops stay on a second display above/right of the main one")
        try require(PointingGeometry.outputSize(points: CGSize(width: 800, height: 600), scale: 2) == CGSize(width: 1280, height: 960)
                    && PointingGeometry.outputSize(points: CGSize(width: 400, height: 300), scale: 2) == CGSize(width: 800, height: 600),
                    "pictures are at most 1280 px on the long edge and never enlarged")
        let (screen, center) = PointingImage.syntheticScreen(digit: 7)
        let page = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let stroke = PointingImage.circleStroke(around: center, radius: 85)
        let crop = PointingGeometry.crop(around: StrokeDetector.Stroke(points: stroke, endTime: 1).bounds, in: page)
        let png = try PointingImage.render(screen: screen, display: page, crop: crop, stroke: stroke, number: 1)
        let image = CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        try require(png.starts(with: [0x89, 0x50, 0x4E, 0x47]) && image?.width == Int(crop.width) && image?.height == Int(crop.height),
                    "the burned-in crop is a PNG of the crop's size")
    }

    static func markerCheck() throws {
        func stroke(_ number: Int, _ seconds: Double) -> PointingAttachment {
            .init(number: number, kind: .stroke, path: "/x/pointing/a/ref-\(number).png", seconds: seconds, screenRect: .init(.zero))
        }
        let text = "이 행사에 등록해 줘 이것도 하고 이것도"
        let marked = PointingMarkers.insert(into: text, attachments: [stroke(1, 1.0), stroke(2, 2.4), stroke(3, 4.0)], duration: 4.0, english: false)
        try require(marked == "이 행사에 [이미지 1] 등록해 줘 이것도 [이미지 2] 하고 이것도 [이미지 3]",
                    "markers sit at the word boundary nearest to time/duration × length (\(marked))")
        let english = PointingMarkers.insert(into: "what is this", attachments: [stroke(1, 0)], duration: 2, english: true)
        try require(english == "[image 1] what is this", "a stroke at the start goes before the first word, English marker")
        let pointer = PointingAttachment(number: 1, kind: .pointer, path: "/x/pointing/a/ref-1.png", seconds: nil, screenRect: .init(.zero))
        try require(PointingMarkers.insert(into: "이거 뭐야", attachments: [pointer], duration: 3, english: false) == "이거 뭐야 [이미지 1]",
                    "a pointer crop goes at the end")
        try require(PointingMarkers.insert(into: "그냥 말", attachments: [], duration: 3, english: false) == "그냥 말", "no pictures, no change")
        try require(PointingMarkers.markers(in: marked).map(\.number) == [1, 2, 3], "markers are found again for chips")
        try require(PointingMarkers.isDeictic("이거 뭐야") && PointingMarkers.isDeictic("여기 눌러") && PointingMarkers.isDeictic("이 사람 누구야")
                    && PointingMarkers.isDeictic("what is this?") && PointingMarkers.isDeictic("open those")
                    && !PointingMarkers.isDeictic("서울 날씨 어때") && !PointingMarkers.isDeictic("thistle tea"),
                    "deictic words ask for a pointer crop; ordinary requests do not")
    }

    static func attachmentCodingCheck() throws {
        var request = TaskRequest(kind: .conversation, prompt: "이거 뭐야 [이미지 1]", target: "Darvis")
        request.attachments = [.init(number: 1, kind: .stroke, path: "/x/pointing/a/ref-1.png", seconds: 1.25,
                                     screenRect: .init(CGRect(x: 10, y: 20, width: 30, height: 40)))]
        let decoded = try JSONDecoder().decode(TaskRequest.self, from: JSONEncoder().encode(request))
        try require(decoded == request && decoded.attachments?.first?.screenRect.rect == CGRect(x: 10, y: 20, width: 30, height: 40),
                    "attachments survive encoding")
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","requestID":"6F9619FF-8B86-D011-B42D-00C04FC964FE","kind":"conversation","title":"t","prompt":"p","target":"Darvis","status":"completed","messages":[],"progress":"","createdAt":0,"updatedAt":0,"generation":0}"#
        let record = try JSONDecoder().decode(TaskRecord.self, from: Data(old.utf8))
        try require(record.attachments == nil && record.activity == nil && record.prompt == "p", "a record from before pointing still decodes")
        let oldRequest = #"{"requestID":"6F9619FF-8B86-D011-B42D-00C04FC964FE","kind":"conversation","prompt":"p","target":"Darvis"}"#
        try require(try JSONDecoder().decode(TaskRequest.self, from: Data(oldRequest.utf8)).attachments == nil, "an old request decodes")
        var many = (1...6).map { PointingAttachment(number: $0, kind: .stroke, path: "/x/p/ref-\($0).png", seconds: 1, screenRect: .init(.zero)) }
        try require((try? PointingAttachment.validate(many)) == nil, "more than five pictures are refused")
        many.removeLast()
        try PointingAttachment.validate(many)
        func numbered(_ numbers: [Int]) -> [PointingAttachment] {
            numbers.map { PointingAttachment(number: $0, kind: .stroke, path: "/x/p/ref-\($0).png", seconds: 1, screenRect: .init(.zero)) }
        }
        try PointingAttachment.validate(numbered([1, 3]))
        try PointingAttachment.validate(numbered([2]))
        try require([[2, 2], [3, 1], [6], [0]].allSatisfy { (try? PointingAttachment.validate(numbered($0))) == nil }
                    && (try? PointingAttachment.validate([.init(number: 1, kind: .stroke, path: "relative.png", seconds: 1, screenRect: .init(.zero))])) == nil,
                    "a failed save leaves a gap (1, 3 is fine; numbers are never rewritten); repeats, reversed order, 0 or 6 and relative paths are refused")
        let gap = PointingMarkers.insert(into: "이거 저거", attachments: numbered([1, 3]), duration: 2, english: false)
        try require(PointingMarkers.markers(in: gap).map(\.number) == [1, 3], "markers keep the burned-in numbers (\(gap))")
        try pointingFolderCheck()
    }

    static func pointingFolderCheck() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-folder-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let other = PointingStore.directory(base: base).appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data([1]).write(to: other.appendingPathComponent("ref-1.png"))
        let folder = PointingFolder(base: base)
        let saved = try folder.save(Data([1, 2]), number: 2, kind: .stroke, seconds: 1, rect: .zero)
        try require(saved.path.hasSuffix("/ref-2.png") && FileManager.default.fileExists(atPath: saved.path), "a picture is saved under its own number")
        folder.cancel()
        try require(!FileManager.default.fileExists(atPath: folder.url.path), "cancel removes the hold's folder")
        try require((try? folder.save(Data([1]), number: 3, kind: .stroke, seconds: 2, rect: .zero)) == nil // pattern-ok:
                    && !FileManager.default.fileExists(atPath: folder.url.path)
                    && FileManager.default.fileExists(atPath: other.appendingPathComponent("ref-1.png").path),
                    "a late save after cancel is refused, the folder stays gone, other holds are untouched")
    }

    static func pruneCheck() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-prune-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = PointingStore.directory(base: base)
        let old = root.appendingPathComponent("old"), fresh = root.appendingPathComponent("fresh")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        let now = Date()
        let stale = old.appendingPathComponent("ref-1.png")
        try Data([1]).write(to: stale)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 86_400)], ofItemAtPath: stale.path)
        for index in 1...205 {
            let file = fresh.appendingPathComponent("ref-\(index).png")
            try Data([1]).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-Double(index))], ofItemAtPath: file.path)
        }
        try Data([1]).write(to: fresh.appendingPathComponent("notes.txt"))
        let removed = PointingStore.prune(base: base, now: now)
        let left = try FileManager.default.contentsOfDirectory(atPath: fresh.path)
        try require(removed == 6 && !FileManager.default.fileExists(atPath: old.path) && left.count == 201
                    && left.contains("ref-1.png") && !left.contains("ref-205.png") && left.contains("notes.txt"),
                    "prune drops pictures over 7 days and the oldest beyond 200, then empty folders, and nothing else")
    }

    static func pointedTurnCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-point-turn-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let picture = try syntheticPointing(digit: 3, base: directory)
        let seen = SeenAttachments()
        let host = HostClient(store: try TaskStore(directory: directory), codexExecutable: nil, allowedProjects: [],
                              conversation: .init(responder: { _, _, _, _ in
                                  await seen.add(ConversationTurn.attachments)
                                  return "응답"
                              }, weather: { _ in throw DarvisError.invalidRequest }), approvalDirectory: directory)
        var request = TaskRequest(kind: .conversation, prompt: "서울 날씨 어때 [이미지 1]", target: "Darvis")
        request.attachments = [picture]
        let record = try await host.submit(request)
        for _ in 0..<200 where await seen.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try require(await seen.all.first == [picture] && record.attachments == [picture],
                    "the turn sees the pictures; a pointed weather question skips the weather shortcut")
        let followUp = try await host.followUp(record.id, text: "그럼 이건 [이미지 1]", requestID: UUID(), spoken: true, attachments: [picture])
        try require(followUp.attachments == [picture] && followUp.parentTaskID == record.id, "a conversation follow-up carries pictures")
        var outside = request
        outside.requestID = UUID()
        let elsewhere = directory.appendingPathComponent("elsewhere.png")
        try Data([1]).write(to: elsewhere)
        outside.attachments = [.init(number: 1, kind: .stroke, path: elsewhere.path, seconds: 1, screenRect: .init(.zero))]
        try require((try? await host.submit(outside)) == nil, "a picture outside pointing/ is refused")
        let link = URL(fileURLWithPath: picture.path).deletingLastPathComponent().appendingPathComponent("ref-2.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        outside.attachments = [.init(number: 1, kind: .stroke, path: link.path, seconds: 1, screenRect: .init(.zero))]
        try require((try? await host.submit(outside)) == nil, "a link inside pointing/ is refused")
        var calculation = TaskRequest(kind: .calculate, prompt: "1+1", target: "Darvis 계산")
        calculation.attachments = [picture]
        try require((try? await host.submit(calculation)) == nil, "pictures ride only with conversation (or agent) requests")
        let line = try ClaudeConversation.message("{\"prompt\":\"x\"}", images: [picture])
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        let content = (object?["message"] as? [String: Any])?["content"] as? [[String: Any]]
        try require(object?["type"] as? String == "user" && content?.count == 2 && content?[0]["type"] as? String == "text"
                    && (content?[1]["source"] as? [String: Any])?["media_type"] as? String == "image/png" && line.hasSuffix("\n")
                    && (try ClaudeConversation.message("plain", images: [])) == "plain",
                    "Claude gets one stream-json user message: the JSON text then each picture as a PNG block")
        let arguments = ClaudeConversation.arguments(sessionID: "s", resume: false, grant: nil, effort: "low", systemPrompt: "x", images: true)
        try require(arguments[arguments.firstIndex(of: "--input-format")! + 1] == "stream-json", "a turn with pictures switches the CLI input to stream-json")
        let payload = ConversationPrompting.turnPayload(prompt: "이거", voice: true, pointed: [picture])
        let pointed = payload["pointed"] as? [[String: Any]]
        try require(pointed?.first?["image"] as? Int == 1 && pointed?.first?["pointedAtSeconds"] as? Double == 1.2
                    && ConversationPrompting.instructions(computer: true).contains("[이미지 N]") && !ConversationPrompting.instructions(computer: false).contains("[이미지 N]"),
                    "both engines hear what the pictures are, with time and screen rectangle")
        var read = picture
        read.text = "https://staging.northwind.dev/admin?flag=new-billing"
        let withText = ConversationPrompting.turnPayload(prompt: "이거 열어", voice: true, pointed: [read])["pointed"] as? [[String: Any]]
        try require(withText?.first?["text"] as? String == read.text && pointed?.first?["text"] == nil
                    && ConversationPrompting.instructions(computer: true).contains("text를 그대로 쓰세요"),
                    "the open-source OCR text of a picture goes along, and the model is told to prefer it for small text")
        let decoded = try JSONDecoder().decode(PointingAttachment.self, from: JSONEncoder().encode(picture))
        try require(decoded.text == nil, "records without text still decode")
        var huge = picture; huge.text = String(repeating: "가", count: 4001)
        try require((try? PointingAttachment.validate([huge])) == nil, "an oversized OCR text is refused")
    }
}

private actor SeenAttachments {
    var all: [[PointingAttachment]] = []
    func add(_ value: [PointingAttachment]) { all.append(value) }
}
