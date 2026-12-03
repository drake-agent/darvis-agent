import Foundation
import CoreGraphics
import ImageIO
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func redlineCheck() throws {
        var transcript = RedlineTranscript()
        transcript.partial("이 버튼 더")
        transcript.partial("이 버튼 더 크게")
        transcript.commit("이 버튼 더 크게.")
        transcript.partial("여기도")
        try require(transcript.text == "이 버튼 더 크게. 여기도" && transcript.wordCount == 5,
                    "redline: finished pieces and the piece in progress make one text")
        transcript.commit()
        try require(transcript.text == "이 버튼 더 크게. 여기도" && transcript.current.isEmpty,
                    "redline: committing without a final keeps the last partial")

        let marks = [RedlineMark(number: 2, wordIndex: 99, path: "/tmp/r/ref-2.png"),
                     RedlineMark(number: 1, wordIndex: 3, path: "/tmp/r/ref-1.png")]
        let message = RedlineTranscript.compose(transcript.text, marks: marks, english: false)
        try require(message == "이 버튼 더 [사진 1] 크게. 여기도 [사진 2]\n\n사진 (Darvis 리드라인):\n[사진 1] /tmp/r/ref-1.png\n[사진 2] /tmp/r/ref-2.png",
                    "redline: markers go after the word heard when each mark ended (past the end → at the end), paths listed")
        try require(!RedlineTranscript.singleLine(message).contains("\n"),
                    "redline: the typed message has no newline (it would send the chat early)")
        try require(RedlineTranscript.compose("", marks: [RedlineMark(number: 1, wordIndex: 0, path: "/p/ref-1.png")], english: false)
                        .hasPrefix("(말 없음, 사진만) "),
                    "redline: pictures without words still make a message")
        try require(RedlineTranscript.compose("make it bigger", marks: [RedlineMark(number: 1, wordIndex: 1, path: "/p")], english: true)
                        .hasPrefix("make [image 1] it bigger"), "redline: English words get [image N]")
        try require(RedlineTranscript.compose("두 개 같이", marks: [RedlineMark(number: 1, wordIndex: 1, path: "/a"),
                                                                RedlineMark(number: 2, wordIndex: 1, path: "/b")], english: false)
                        .hasPrefix("두 [사진 1] [사진 2] 개 같이"), "redline: two marks at the same word keep their order")

        var long = RedlineTranscript()
        long.partial(String(repeating: "단어 ", count: 40) + "마지막")
        let caption = long.caption(limit: 30)
        try require(caption.hasPrefix("…") && caption.hasSuffix("마지막") && caption.count <= 31, "redline: the caption keeps the end of the words")

        try require(Redline.isDot([CGPoint(x: 10, y: 10), CGPoint(x: 12, y: 11)]) && !Redline.isDot([CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0)]),
                    "redline: a tap is a dot, a drag is a stroke")

        let display = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let window = CGRect(x: 200, y: 100, width: 800, height: 600)
        try require(RedlineFrame.crop(markBounds: CGRect(x: 300, y: 200, width: 50, height: 20), window: window, display: display)
                        == CGRect(x: 188, y: 88, width: 824, height: 624), "redline: the picture is the window under the mark, padded")
        try require(RedlineFrame.crop(markBounds: CGRect(x: 950, y: 650, width: 200, height: 100), window: window, display: display).maxX >= 1150,
                    "redline: a mark running past the window stays in the picture")
        try require(RedlineFrame.crop(markBounds: CGRect(x: 10, y: 10, width: 5, height: 5), window: nil, display: display) == display,
                    "redline: no window under the mark → the whole display")
        try require(RedlineFrame.outputSize(points: CGSize(width: 1600, height: 1000), scale: 2) == CGSize(width: 1600, height: 1000),
                    "redline: a Retina display picture is scaled to a 1600 px long edge")

        let (screen, center) = PointingImage.syntheticScreen(digit: 4)
        let stroke = (0...20).map { CGPoint(x: center.x - 60 + CGFloat($0) * 6, y: center.y + 40) }
        let data = try RedlineImage.render(screen: screen, display: display, crop: window, mark: stroke, number: 12)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CheckError.failed("redline: the picture decodes as PNG")
        }
        try require(image.width == 800 && image.height == 600, "redline: the picture is the crop at the screen's scale")
        try require(isRed(image, x: Int(center.x - window.minX), y: Int(center.y + 40 - window.minY)),
                    "redline: the red mark is drawn into the picture where it was made")
        let dot = try RedlineImage.render(screen: screen, display: display, crop: window, mark: [center], number: 1)
        try require(dot.count > 1000, "redline: a dot mark renders a ring")
        let cornerCrop = RedlineFrame.crop(markBounds: CGRect(x: 999, y: 699, width: 0, height: 0), window: window, display: display)
        let corner = try RedlineImage.render(screen: screen, display: display, crop: cornerCrop, mark: [CGPoint(x: 999, y: 699)], number: 9)
        guard let cornerSource = CGImageSourceCreateWithData(corner as CFData, nil),
              let cornerImage = CGImageSourceCreateImageAtIndex(cornerSource, 0, nil) else { throw CheckError.failed("redline: corner picture decodes") }
        try require(isRed(cornerImage, x: cornerImage.width - 14, y: cornerImage.height - 5),
                    "redline: a number at the picture's edge is moved inside it")

        try redlineFreezeCheck(display: display, window: window)
        try require(MicrophoneArbiter.isRecording(["redline"]), "redline: it holds the microphone like a recording (other listeners pause)")
    }

    static func redlineFreezeCheck(display: CGRect, window: CGRect) throws {
        let own: Int32 = 10
        let windows = [RedlineFreeze.Window(id: 1, pid: own, layer: 0, frame: CGRect(x: 0, y: 0, width: 560, height: 110)),
                       RedlineFreeze.Window(id: 2, pid: 30, layer: 25, frame: CGRect(x: 0, y: 0, width: 1600, height: 24)),
                       RedlineFreeze.Window(id: 3, pid: 40, layer: 0, frame: CGRect(x: 900, y: 40, width: 40, height: 40)),
                       RedlineFreeze.Window(id: 4, pid: 50, layer: 0, frame: window),
                       RedlineFreeze.Window(id: 5, pid: 60, layer: 0, frame: display)]
        try require(RedlineFreeze.target(windows, own: own)?.id == 4,
                    "redline freeze: the front normal window of another app freezes, not Darvis, the menu bar or a tiny window")
        try require(RedlineFreeze.target(Array(windows.prefix(3)), own: own) == nil, "redline freeze: no window to freeze → nil")
        let onWindow = [CGPoint(x: 300, y: 200), CGPoint(x: 350, y: 220)]
        try require(RedlineFreeze.usesFrozen(mark: onWindow, frozen: window)
                        && !RedlineFreeze.usesFrozen(mark: [CGPoint(x: 1200, y: 800), CGPoint(x: 1220, y: 820)], frozen: window)
                        && !RedlineFreeze.usesFrozen(mark: onWindow, frozen: nil),
                    "redline freeze: a mark on the frozen window uses its picture; elsewhere or unfrozen, the live screen")
        let small = CGRect(x: 400, y: 300, width: 300, height: 200)
        let around = [CGPoint(x: 350, y: 250), CGPoint(x: 750, y: 250), CGPoint(x: 750, y: 550), CGPoint(x: 350, y: 550), CGPoint(x: 350, y: 250)]
        try require(!RedlineFreeze.usesFrozen(mark: around, frozen: small),
                    "redline freeze: a line drawn around the frozen window, never on it, is not cut to the frozen picture")
        try require(RedlineFrame.crop(markBounds: CGRect(x: 300, y: 200, width: 50, height: 20), window: window, display: window) == window,
                    "redline freeze: the frozen picture is cut to the frozen window")

        let arrow = [CGPoint(x: 900, y: 400), CGPoint(x: 1100, y: 420), CGPoint(x: 1180, y: 430)]
        try require(RedlineFreeze.source(mark: arrow, frozen: window) == .both
                        && RedlineFreeze.source(mark: onWindow, frozen: window) == .frozen
                        && RedlineFreeze.source(mark: around, frozen: small) == .live
                        && RedlineFreeze.source(mark: onWindow, frozen: nil) == .live,
                    "redline freeze: a mark crossing the frozen window's edge uses both pictures; on it, the held one; off it, the live one")
        let crossing = RedlineFreeze.crop(mark: arrow, frozen: window, display: display)
        let arrowBounds = CGRect(x: 900, y: 400, width: 280, height: 30)
        try require(crossing.contains(arrowBounds.insetBy(dx: -RedlineFrame.padding, dy: -RedlineFrame.padding))
                        && crossing.contains(window) && display.contains(crossing),
                    "redline freeze: a mark crossing the frozen window's edge is cut with all its points and the padding")
        try require(RedlineFreeze.crop(mark: onWindow, frozen: window, display: display) == window,
                    "redline freeze: a mark only on the frozen window keeps the frozen window's crop")
        let toEdge = RedlineFreeze.crop(mark: [CGPoint(x: 900, y: 400), CGPoint(x: 1599, y: 400)], frozen: window, display: display)
        try require(toEdge.maxX == display.maxX, "redline freeze: a crossing mark's crop is clipped at the display edge only")
        let live = solid(width: 1600, height: 1000, red: 0, green: 0, blue: 255)
        let held = solid(width: 800, height: 600, red: 0, green: 255, blue: 0)
        let both = try RedlineImage.composite(live: live, display: display, frozen: held, frame: window)
        func fromHeld(_ x: Int, _ y: Int) -> Bool { color(both, x: x, y: y).map { $0 == (0, 255, 0) } ?? false }
        func fromLive(_ x: Int, _ y: Int) -> Bool { color(both, x: x, y: y).map { $0 == (0, 0, 255) } ?? false }
        try require(fromHeld(600, 400) && fromHeld(205, 105) && fromLive(1300, 400) && fromLive(600, 50) && fromLive(195, 400),
                    "redline freeze: the frozen window area comes from the held picture, the rest from the live screen")
        let crossed = try RedlineImage.render(screen: both, display: display, crop: crossing, mark: arrow, number: 3)
        guard let crossedSource = CGImageSourceCreateWithData(crossed as CFData, nil),
              let crossedImage = CGImageSourceCreateImageAtIndex(crossedSource, 0, nil) else { throw CheckError.failed("redline freeze: crossing picture decodes") }
        try require(isRed(crossedImage, x: Int(1150 - crossing.minX), y: Int(425 - crossing.minY)),
                    "redline freeze: the part of the arrow outside the frozen window is in the picture")

        var capture = RedlineFreeze.Capture()
        let first = capture.start()
        capture.cancel()
        try require(!capture.isPending && !capture.finish(first), "redline freeze: a capture cancelled by Cursor is not held")
        let cancelled = capture.start()
        capture.cancel()
        let second = capture.start()
        try require(!capture.finish(cancelled) && capture.isPending,
                    "redline freeze: a cancelled capture coming back late leaves the newer freeze pending")
        try require(capture.finish(second) && !capture.isPending && !capture.finish(second),
                    "redline freeze: the current capture is held once")
        try redlineSeamCheck()
        try redlineDesktopCheck()
    }

    static func redlineSeamCheck() throws {
        let left = CGRect(x: 0, y: 0, width: 1600, height: 1000), right = CGRect(x: 1600, y: 0, width: 1600, height: 1000)
        let window = CGRect(x: 1000, y: 200, width: 560, height: 400)
        let arrow = [CGPoint(x: 1300, y: 400), CGPoint(x: 2000, y: 420), CGPoint(x: 2700, y: 450)]
        try require(RedlineFreeze.source(mark: arrow, frozen: window) == .both, "redline seam: the arrow crosses the frozen window's edge")
        let chosen = RedlineFreeze.displays(mark: arrow, frozen: window, among: [left, right])
        try require(chosen == [left, right], "redline seam: a crossing mark over two monitors takes both")
        let crop = RedlineFreeze.crossingCrop(mark: arrow, frozen: window, displays: chosen)
        let padded = CGRect(x: 1300, y: 400, width: 1400, height: 50).insetBy(dx: -RedlineFrame.padding, dy: -RedlineFrame.padding)
        try require(crop.contains(window) && crop.contains(padded), "redline seam: the crop keeps the frozen window and the whole arrow")
        let low = CGRect(x: 1000, y: 700, width: 560, height: 450), lowArrow = [CGPoint(x: 1300, y: 800), CGPoint(x: 2700, y: 800)]
        try require(RedlineFreeze.crossingCrop(mark: lowArrow, frozen: low, displays: RedlineFreeze.displays(mark: lowArrow, frozen: low, among: [left, right]))
                        .contains(low), "redline seam: a frozen window running off the screens is kept whole")
        let near = [CGPoint(x: 1300, y: 400), CGPoint(x: 1570, y: 420)]
        try require(RedlineFreeze.displays(mark: near, frozen: window, among: [left, right]) == [left]
                        && RedlineFreeze.crop(mark: near, frozen: window, display: left) == RedlineFrame.crop(
                            markBounds: CGRect(x: 1300, y: 400, width: 270, height: 20), window: window, display: left),
                    "redline seam: a crossing mark on one monitor keeps that monitor alone")

        let tiles = [(image: solid(width: 3200, height: 2000, red: 0, green: 0, blue: 255), display: left),
                     (image: solid(width: 1600, height: 1000, red: 0, green: 0, blue: 255), display: right)]
        let live = try RedlineImage.stitch(tiles.filter { chosen.contains($0.display) }, area: crop)
        try require(live.width == Int(crop.width * 2) && live.height == Int(crop.height * 2), "redline seam: the joined picture keeps one scale")
        let both = try RedlineImage.composite(live: live, display: crop, frozen: solid(width: 1120, height: 800, red: 0, green: 255, blue: 0), frame: window)
        let data = try RedlineImage.render(screen: both, display: crop, crop: crop, mark: arrow, number: 2)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CheckError.failed("redline seam: the picture decodes")
        }
        let perPoint = CGFloat(image.width) / crop.width
        func at(_ x: CGFloat, _ y: CGFloat) -> (Int, Int) { (Int((x - crop.minX) * perPoint), Int((y - crop.minY) * perPoint)) }
        func `is`(_ x: CGFloat, _ y: CGFloat, _ rgb: (UInt8, UInt8, UInt8)) -> Bool {
            let (px, py) = at(x, y)
            return color(image, x: px, y: py).map { abs(Int($0.0) - Int(rgb.0)) < 8 && abs(Int($0.1) - Int(rgb.1)) < 8 && abs(Int($0.2) - Int(rgb.2)) < 8 } ?? false
        }
        try require(`is`(1100, 260, (0, 255, 0)) && `is`(1500, 560, (0, 255, 0)), "redline seam: the frozen window area comes from the held picture")
        try require(`is`(1050, 605, (0, 0, 255)) && `is`(2300, 300, (0, 0, 255)), "redline seam: the rest comes from both live monitors")
        let (lx, ly) = at(1450, 404), (rx, ry) = at(2350, 435)
        try require(isRed(image, x: lx, y: ly) && isRed(image, x: rx, y: ry), "redline seam: the arrow is drawn on both sides of the seam")
    }

    static func redlineDesktopCheck() throws {
        var desktops = RedlineFreeze.Desktops()
        let finished = desktops.changes
        try require(desktops.keeps(.both, since: finished, frozenOnScreen: true), "redline desktop: no Desktop change → the crossing picture is saved")
        desktops.changed()
        try require(!desktops.keeps(.both, since: finished, frozenOnScreen: true),
                    "redline desktop: a Desktop change after the mark drops the crossing picture")
        try require(!desktops.keeps(.both, since: desktops.changes, frozenOnScreen: false)
                        && !desktops.keeps(.both, since: desktops.changes, frozenOnScreen: nil),
                    "redline desktop: a change not told yet (the frozen window is off screen, or unknown) drops it too")
        try require(desktops.keeps(.frozen, since: finished, frozenOnScreen: nil) && desktops.keeps(.live, since: finished, frozenOnScreen: nil),
                    "redline desktop: a mark cut only from the held picture is unaffected")
    }

    private static func solid(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    static func redlineCallCheck() throws {
        let one = RedlineMark(number: 1, wordIndex: 0, path: "/p/ref-1.png")
        let two = RedlineMark(number: 2, wordIndex: 0, path: "/p/ref-2.png")
        let three = RedlineMark(number: 3, wordIndex: 0, path: "/p/ref-3.png")

        try require(RedlineCall.withPictures("이 탭들 더 크게 해 줘 [사진 1]", marks: [one], english: false)
                        == "이 탭들 더 크게 해 줘 [사진 1]\n\n사진 (Darvis 리드라인):\n[사진 1] /p/ref-1.png",
                    "redline call: a job gets the words, then one line per picture")
        try require(RedlineCall.withPictures("no pictures", marks: [], english: false) == "no pictures",
                    "redline call: a line with no pictures is unchanged")

        let spoke = Date(timeIntervalSince1970: 1_000)
        var queue = RedlineCallQueue()
        queue.add(two, at: spoke.addingTimeInterval(-1)); queue.add(one, at: spoke.addingTimeInterval(-2))
        try require(queue.waiting.map(\.number) == [1, 2], "redline call: waiting pictures keep number order")
        queue.add(three, at: spoke.addingTimeInterval(2))
        let taken = queue.take(upTo: spoke)
        try require(taken.map(\.number) == [1, 2] && queue.waiting.map(\.number) == [3],
                    "redline call: a mark made after the line ended waits for the next line")
        var graced = RedlineCallQueue()
        graced.add(one, at: spoke.addingTimeInterval(-0.25))
        graced.add(two, at: spoke.addingTimeInterval(-0.05))
        try require(graced.take(upTo: spoke).map(\.number) == [1] && graced.waiting.map(\.number) == [2],
                    "redline call: the grace counts from the last word, not from the end of the closing silence")
        queue.putBack(taken)
        try require(queue.waiting.map(\.number) == [1, 2, 3], "redline call: a line not for a job puts its pictures back, in order")
        try require(queue.take(upTo: spoke).map(\.number) == [1, 2], "redline call: put-back pictures go with the very next line")
        queue.putBack([three])
        try require(queue.waiting.map(\.number) == [3], "redline call: putting back a waiting picture does not double it")

        let held = CallRoutingCard(recipient: "2번", say: "보낼까요", countdown: "", phase: .held, showsTimer: false, progress: 0)
        let waiting = CallRoutingCard(recipient: "2번", say: "2번에 보낼게요", countdown: "2", phase: .waiting, showsTimer: true, progress: 0.5)
        try require(RedlineCall.needsEyes(.routing(held)) && !RedlineCall.needsEyes(.routing(waiting)) && !RedlineCall.needsEyes(.none),
                    "redline call: only cards that need eyes or a button bring the window back")

        var column = RedlineCallColumn()
        column.add("이 탭들 더 크게 해 줘", outcome: .sent(job: "2", pictures: [1]))
        try require(column.lines.last?.detail == "작업 2에 보냄 · 사진 1", "redline call: the column says which job got which pictures")
        column.add("지금 몇 시야", outcome: .kept(pictures: [2, 3]))
        try require(column.lines.last?.detail == "사진 2, 3 · 다음 말에", "redline call: kept pictures say they wait for the next line")
        column.add("그냥 말", outcome: .heard)
        try require(column.lines.last?.detail == nil, "redline call: a plain line has no detail")
        column.add(String(repeating: "가", count: 60), outcome: .heard)
        column.add("다섯째", outcome: .heard)
        try require(column.lines.count == RedlineCall.columnLines && column.lines.first?.words == "지금 몇 시야",
                    "redline call: the column keeps the newest four lines")
        try require(column.lines[2].words.count == RedlineCall.wordsLimit + 1 && column.lines[2].words.hasSuffix("…"),
                    "redline call: a long line is cut")
        var flight = RedlineCallColumn()
        let id = flight.add("탭 크게", outcome: .sending(job: "2", pictures: [1]))
        try require(flight.lines.last?.detail == "작업 2에 보내는 중 · 사진 1", "redline call: a send in its undo window says 보내는 중")
        flight.update(id, outcome: .cancelled(pictures: [1]))
        try require(flight.lines.last?.detail == "취소됨 · 사진 1 다음 말에", "redline call: a cancelled send says its pictures wait")
        var routed = RedlineCallColumn()
        routed.add("앱 열어 줘", outcome: .sent(job: "", pictures: [4]))
        try require(routed.lines.last?.detail == "작업에 보냄 · 사진 4", "redline call: an agent line with no job number still says 보냄")
    }

    static func redlinePasteCheck() async throws {
        try require(Redline.pastesPictures(bundleID: "com.anthropic.claudefordesktop") && Redline.pastesPictures(bundleID: "com.conductor.app"),
                    "redline paste: a chat app gets the pictures as attachments")
        try require(!Redline.pastesPictures(bundleID: "com.apple.Terminal") && !Redline.pastesPictures(bundleID: "com.googlecode.iterm2")
                        && !Redline.pastesPictures(bundleID: nil), "redline paste: terminals and unknown apps get the paths only")
        try require(!ComputerKey.allCases.map(\.rawValue).contains("cmd+v"), "redline paste: ⌘V is not a key the model can press")

        func control(_ driver: PasteRecordingDriver) -> ComputerControl {
            ComputerControl(driver: driver, lease: ScreenInputLease(waitLimit: .milliseconds(400), idleRelease: .seconds(5)),
                            typingPause: .milliseconds(1), lookSettle: .zero)
        }

        let driver = PasteRecordingDriver()
        let plain = control(driver)
        let all = await plain.pasteItems(count: 3, since: plain.stopMark, targetPID: 42, prepare: { index in await driver.prepared(index); return true },
                                         stillTarget: { true }, stillPrepared: { true }, settle: .milliseconds(1))
        let log = await driver.log
        try require(all == 3 && log == ["prep 0", "paste 42", "prep 1", "paste 42", "prep 2", "paste 42"],
                    "redline paste: each picture goes on the clipboard right before its own ⌘V, to the start app only")

        let moved = PasteRecordingDriver()
        let movedControl = control(moved)
        let some = await movedControl.pasteItems(count: 3, since: movedControl.stopMark, targetPID: 42, prepare: { _ in true },
                                                 stillTarget: { await moved.pastes == 0 }, stillPrepared: { true }, settle: .milliseconds(1))
        let movedPastes = await moved.pastes
        try require(some == 1 && movedPastes == 1, "redline paste: the start window leaving front stops the pastes")

        let secure = PasteRecordingDriver(focus: ComputerElement(role: "AXTextField", subrole: "AXSecureTextField"))
        let secureControl = control(secure)
        let none = await secureControl.pasteItems(count: 2, since: secureControl.stopMark, targetPID: 42, prepare: { _ in true },
                                                  stillTarget: { true }, stillPrepared: { true }, settle: .milliseconds(1))
        let securePastes = await secure.pastes
        try require(none == 0 && securePastes == 0, "redline paste: never into a password field")

        let shifted = PasteRecordingDriver()
        let shiftedControl = control(shifted)
        let shiftedCount = await shiftedControl.pasteItems(count: 1, since: shiftedControl.stopMark, targetPID: 42, prepare: { _ in
            await shifted.setFocus(ComputerElement(role: "AXTextField", subrole: "AXSecureTextField")); return true
        }, stillTarget: { true }, stillPrepared: { true }, settle: .milliseconds(1))
        try require(shiftedCount == 0, "redline paste: the focus is read again after the clipboard write")

        let copied = PasteRecordingDriver()
        let copiedControl = control(copied)
        let copiedCount = await copiedControl.pasteItems(count: 2, since: copiedControl.stopMark, targetPID: 42, prepare: { _ in true },
                                                         stillTarget: { true }, stillPrepared: { false }, settle: .milliseconds(1))
        try require(copiedCount == 0, "redline paste: the clipboard must still hold the picture")

        let skip = PasteRecordingDriver()
        let skipControl = control(skip)
        let rest = await skipControl.pasteItems(count: 2, since: skipControl.stopMark, targetPID: 42, prepare: { index in index == 1 },
                                                stillTarget: { true }, stillPrepared: { true }, settle: .milliseconds(1))
        try require(rest == 1, "redline paste: an unreadable picture is skipped, the rest is pasted")

        let early = PasteRecordingDriver()
        let earlyControl = control(early)
        let mark = earlyControl.stopMark
        earlyControl.stop()
        let earlyCount = await earlyControl.pasteItems(count: 2, since: mark, targetPID: 42, prepare: { _ in true },
                                                       stillTarget: { true }, stillPrepared: { true }, settle: .milliseconds(1))
        try require(earlyCount == 0, "redline paste: a stop during the typing stops the pastes too")

        let late = PasteRecordingDriver()
        let lateControl = control(late)
        let lateCount = await lateControl.pasteItems(count: 1, since: lateControl.stopMark, targetPID: 42, prepare: { _ in true },
                                                     stillTarget: { true }, stillPrepared: { lateControl.stop(); return true }, settle: .milliseconds(1))
        try require(lateCount == 0, "redline paste: the stop is checked after the last await, right before the keys")

        let noKey = PasteRecordingDriver()
        await noKey.setKey(nil)
        let noKeyControl = control(noKey)
        let noKeyCount = await noKeyControl.pasteItems(count: 2, since: noKeyControl.stopMark, targetPID: 42, prepare: { _ in true },
                                                       stillTarget: { true }, stillPrepared: { true }, settle: .milliseconds(1))
        try require(noKeyCount == 0, "redline paste: no paste key in the layout → no keys sent")

        let between = PasteRecordingDriver()
        let betweenControl = control(between)
        let betweenCount = await betweenControl.pasteItems(count: 3, since: betweenControl.stopMark, targetPID: 42, prepare: { index in
            await between.prepared(index); return true
        }, stillTarget: { true }, stillPrepared: { await between.pastes == 0 }, settle: .milliseconds(1))
        let betweenLog = await between.log
        try require(betweenCount == 1 && betweenLog == ["prep 0", "paste 42"], "redline paste: a copy made between pictures is kept")

        let typed = PasteRecordingDriver()
        let typedControl = control(typed)
        let typedMark = typedControl.stopMark
        typedControl.stop()
        let typedResult = await typedControl.typeDictation("words", into: DictationFrontApp(processID: 42, bundleID: nil), since: typedMark) { 42 }
        try require(typedResult != .typed, "redline paste: the words and the pictures share one stop mark")

        let halted = PasteRecordingDriver()
        let haltedControl = control(halted)
        let haltedMark = haltedControl.stopMark
        let stopped = await Task {
            await haltedControl.pasteItems(count: 2, since: haltedMark, targetPID: 42,
                                           prepare: { _ in withUnsafeCurrentTask { $0?.cancel() }; return true },
                                           stillTarget: { true }, stillPrepared: { true }, settle: .milliseconds(1))
        }.value
        let haltedPastes = await halted.pastes
        try require(stopped == 0 && haltedPastes == 0, "redline paste: a cancelled delivery pastes nothing")
    }

    private static func isRed(_ image: CGImage, x: Int, y: Int) -> Bool {
        guard let (red, green, blue) = color(image, x: x, y: y) else { return false }
        return red > 200 && green < 80 && blue < 80
    }

    private static func color(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8)? {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard x >= 0, y >= 0, x < width, y < height,
              let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let index = (y * width + x) * 4
        return (bytes[index], bytes[index + 1], bytes[index + 2])
    }
}

actor PasteRecordingDriver: ComputerDriver {
    private(set) var log: [String] = []
    private(set) var pastes = 0
    private var focus: ComputerElement
    init(focus: ComputerElement = ComputerElement(role: "AXTextArea")) { self.focus = focus }
    func setFocus(_ element: ComputerElement) { focus = element }
    func prepared(_ index: Int) { log.append("prep \(index)") }

    func accessibilityTrusted() async -> Bool { true }
    func openAccessibilitySettings() async {}
    func screenRecordingAllowed() async -> Bool { true }
    func requestScreenRecording() async {}
    func capture(maximumLongSide: Int) async throws -> ScreenCapture { throw DarvisError.invalidRequest }
    func elements(at point: CGPoint) async -> [ComputerElement]? { [] }
    func focusedElement() async -> ComputerElement? { focus }
    func click(_ point: CGPoint) async throws {}
    func type(_ chunk: String) async throws {}
    func press(_ key: ComputerKey) async throws {}
    var key: UInt16? = 9
    func setKey(_ value: UInt16?) { key = value }
    func pasteKey() async -> UInt16? { key }
    func pasteClipboard(to pid: Int32, key: UInt16) async throws { pastes += 1; log.append("paste \(pid)") }
    func openApp(_ name: String) async throws -> String { name }
    func recognizeText() async throws -> [ScreenTextLine] { [] }
    func scroll(at point: CGPoint, direction: ScrollDirection, distance: Double) async throws {}
}
