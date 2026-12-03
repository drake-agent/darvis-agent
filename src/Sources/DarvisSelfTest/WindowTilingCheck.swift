import Foundation
import CoreGraphics
import DarvisCore
import DarvisHost

extension SelfTest {
    static func windowTilingCheck() async throws {
        try layoutCheck()
        try planCheck()
        try orderCheck()
        try phraseCheck()
        try suggesterCheck()
        try await tilerCheck()
        try await permissionCheck()
        try await hostValidationCheck()
        print("DARVIS_WINDOW_TILING_OK")
    }

    private static func inside(_ frame: CGRect, _ visible: CGRect) -> Bool {
        frame.minX >= visible.minX - 0.001 && frame.maxX <= visible.maxX + 0.001
            && frame.minY >= visible.minY - 0.001 && frame.maxY <= visible.maxY + 0.001
    }

    private static func layoutCheck() throws {
        let visibles = [
            CGRect(x: 0, y: 25, width: 1512, height: 920),
            CGRect(x: -2560, y: -200, width: 2560, height: 1415),
            CGRect(x: 1512.5, y: 30.25, width: 1919.5, height: 1049.75),
            CGRect(x: 0, y: 0, width: 800, height: 600)
        ]
        for visible in visibles {
            for count in 1...WindowRow.maximumPerRow {
                guard let frames = WindowRow.frames(count: count, in: visible) else { throw CheckError.failed("frames nil: \(count) in \(visible)") }
                guard frames.count == count, WindowRow.isDisjoint(frames), frames.allSatisfy({ inside($0, visible) }) else {
                    throw CheckError.failed("row of \(count) overlaps or leaves \(visible)")
                }
                let sorted = frames.sorted { $0.minX < $1.minX }
                guard sorted == frames, zip(frames, frames.dropFirst()).allSatisfy({ $1.minX - $0.maxX == WindowRow.gap }),
                      frames.allSatisfy({ $0.height == frames[0].height && $0.minY == frames[0].minY }),
                      frames.allSatisfy({ $0.minX == $0.minX.rounded() && $0.width == $0.width.rounded() }),
                      visible.maxX - frames.last!.maxX < 1, frames.first!.minX - visible.minX < 1 else {
                    throw CheckError.failed("row of \(count) not one gap-separated, whole-point, full-width row in \(visible)")
                }
                let widths = frames.map(\.width)
                guard widths.max()! - widths.min()! <= CGFloat(count) else { throw CheckError.failed("uneven row of \(count)") }
            }
        }
        print("PASS: rows of 1–\(WindowRow.maximumPerRow) windows on 4 displays: in one line, gap \(Int(WindowRow.gap)), no overlap, inside the visible frame")
        let visible = CGRect(x: 0, y: 25, width: 1512, height: 920)
        guard let floored = WindowRow.frames(count: 3, in: visible, minimumWidths: [0, 700, 0]) else { throw CheckError.failed("floor row nil") }
        try require(floored[1].width == 700 && WindowRow.isDisjoint(floored) && floored.allSatisfy { inside($0, visible) }
                    && abs(floored[0].width - floored[2].width) <= 1,
                    "an app's minimum width is kept and the others share the rest without overlap")
        try require(WindowRow.frames(count: 3, in: visible, minimumWidths: [800, 800, 0]) == nil, "floors that cannot fit give no row")
        try require(WindowRow.frames(count: 0, in: visible) == [] && WindowRow.frames(count: 2, in: .zero) == nil, "empty and zero-size inputs")
        try require(WindowRow.capacity(width: 1512) == 4 && WindowRow.capacity(width: 5120) == WindowRow.maximumPerRow
                    && WindowRow.capacity(width: 300) == 1, "row capacity by width (min \(Int(WindowRow.minimumWidth)) pt)")
    }

    private static func planCheck() throws {
        let main = TileDisplay(id: 0, visibleFrame: CGRect(x: 0, y: 25, width: 1512, height: 920))
        let left = TileDisplay(id: 1, visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1055))
        let displays = [main, left]
        let windows = [
            TileWindow(id: 1, frame: CGRect(x: 900, y: 100, width: 500, height: 600), title: "A"),
            TileWindow(id: 2, frame: CGRect(x: -1500, y: 100, width: 800, height: 700), title: "B"),
            TileWindow(id: 3, frame: CGRect(x: 50, y: 60, width: 700, height: 700), title: "C"),
            TileWindow(id: 4, frame: CGRect(x: 400, y: 200, width: 600, height: 500), title: "D"),
            TileWindow(id: 5, frame: CGRect(x: -900, y: 300, width: 600, height: 500), title: "E")
        ]
        func checkPlan(_ plan: TilePlan?, _ label: String) throws -> TilePlan {
            guard let plan else { throw CheckError.failed("no plan: \(label)") }
            let frames = plan.placements.map(\.frame)
            guard WindowRow.isDisjoint(frames), frames.allSatisfy({ inside($0, plan.display.visibleFrame) }),
                  frames == frames.sorted(by: { $0.minX < $1.minX }) else { throw CheckError.failed("plan overlaps or leaves the display: \(label)") }
            return plan
        }
        let three = try checkPlan(WindowRow.plan(windows: windows, displays: displays, count: 3), "three")
        try require(three.display.id == 0 && Set(three.order) == [1, 2, 3] && three.order == [3, 1, 2] && three.skipped.isEmpty,
                    "‘these three’: the 3 front windows, one row on the front window's display; the one from the other display joins at the end")
        let all = try checkPlan(WindowRow.plan(windows: windows, displays: displays), "all")
        try require(all.order == [3, 4, 1], "no count: every window on the front window's display, kept in left-to-right order; other display untouched")
        let fromLeft = try checkPlan(WindowRow.plan(windows: [windows[1], windows[4], windows[0]], displays: displays), "left display")
        try require(fromLeft.display.id == 1 && fromLeft.order == [2, 5], "front window on the second display (negative x) tiles there")
        let narrow = TileDisplay(id: 9, visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 700))
        let many = (1...5).map { TileWindow(id: $0, frame: CGRect(x: CGFloat($0) * 50, y: 0, width: 400, height: 400)) }
        let capped = try checkPlan(WindowRow.plan(windows: many, displays: [narrow]), "narrow")
        try require(capped.placements.count == 2 && capped.skipped == [3, 4, 5] && capped.placements.allSatisfy { $0.frame.width >= WindowRow.minimumWidth },
                    "a narrow display takes only what fits at the minimum width; the back windows stay put")
        let floored = try checkPlan(WindowRow.plan(windows: Array(windows[0...2]), displays: displays, count: 3, minimumWidths: [1: 900]), "floor drop")
        try require(floored.placements.count == 2 && floored.skipped == [3] && floored.placements.first { $0.windowID == 1 }!.frame.width >= 900
                    && floored.placements.allSatisfy { $0.frame.width >= WindowRow.minimumWidth },
                    "an app refusing to be narrow: the back window is dropped so the rest still do not overlap")
        try require(WindowRow.plan(windows: [], displays: displays) == nil && WindowRow.plan(windows: windows, displays: []) == nil, "no windows or displays: no plan")
        try require(WindowRow.display(of: CGRect(x: 5000, y: 0, width: 10, height: 10), among: displays)?.id == 0, "off-screen window belongs to the nearest display")
    }

    private static func orderCheck() throws {
        let order = [3, 1, 2]
        try require(WindowRow.neighbor(in: order, from: 3, step: 1) == 1 && WindowRow.neighbor(in: order, from: 1, step: 1) == 2
                    && WindowRow.neighbor(in: order, from: 2, step: 1) == 3, "next walks the row left to right and wraps")
        try require(WindowRow.neighbor(in: order, from: 3, step: -1) == 2 && WindowRow.neighbor(in: order, from: 2, step: -1) == 1,
                    "previous walks right to left and wraps")
        try require(WindowRow.neighbor(in: order, from: 99, step: 1) == 3 && WindowRow.neighbor(in: order, from: nil, step: -1) == 2
                    && WindowRow.neighbor(in: [], from: 1, step: 1) == nil, "a window outside the row starts at its first / last window")
        let displays = [TileDisplay(id: 0, visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945)),
                        TileDisplay(id: 1, visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080))]
        let windows = [TileWindow(id: 1, frame: CGRect(x: 700, y: 0, width: 400, height: 400)),
                       TileWindow(id: 2, frame: CGRect(x: -400, y: 0, width: 300, height: 400)),
                       TileWindow(id: 3, frame: CGRect(x: 10, y: 0, width: 400, height: 400)),
                       TileWindow(id: 4, frame: CGRect(x: -1900, y: 0, width: 300, height: 400))]
        try require(WindowRow.order(windows: windows, displays: displays) == [4, 2, 3, 1], "untiled order: displays left to right, then windows by left edge")
    }

    private static func phraseCheck() throws {
        let cases: [(String, WindowTilingCommand)] = [
            ("put these three side by side", .tile(count: 3)), ("Put these 3 side by side.", .tile(count: 3)),
            ("put these side by side", .tile(count: nil)), ("put the windows side by side please", .tile(count: nil)),
            ("tile these two windows", .tile(count: 2)), ("tile windows", .tile(count: nil)), ("tile my 4 windows", .tile(count: 4)),
            ("can you tile", .tile(count: nil)), ("arrange my windows side by side", .tile(count: nil)), ("side by side", .tile(count: nil)),
            ("line up these four windows in a row", .tile(count: 4)),
            ("이거 세 개 나란히 놔줘", .tile(count: 3)), ("이거 세개 나란히 놔줘", .tile(count: 3)), ("창 두 개 나란히 놓아줘", .tile(count: 2)),
            ("창 나란히 놔줘", .tile(count: nil)), ("나란히 배치해 줘", .tile(count: nil)), ("열린 창 3개 나란히 정렬해줘", .tile(count: 3)),
            ("창 한 줄로 놔줘", .tile(count: nil)), ("창 타일링해줘", .tile(count: nil)), ("이거 4개 나란히 놔 주세요", .tile(count: 4)),
            ("next window", .next), ("Next window.", .next), ("go to the next window", .next), ("switch to next window", .next),
            ("다음 창", .next), ("다음 창으로", .next), ("다음 창으로 가줘", .next), ("옆 창으로 옮겨줘", .next), ("다음 윈도우", .next),
            ("previous window", .previous), ("prev window", .previous), ("go back to the previous window", .previous),
            ("이전 창", .previous), ("이전 창으로 가줘", .previous), ("왼쪽 창으로 이동해줘", .previous),
            ("손쉬운 사용 설정 열어줘", .accessibilitySettings), ("접근성 설정 열어 주세요", .accessibilitySettings),
            ("open accessibility settings", .accessibilitySettings)
        ]
        for (phrase, expected) in cases {
            guard WindowTilingCommand.parse(phrase) == expected else {
                throw CheckError.failed("phrase → action: \(phrase) gave \(String(describing: WindowTilingCommand.parse(phrase)))")
            }
            let control = try AppControlCommand.parse(phrase)
            guard control == AppControlCommand(expected), control?.windowTiling == expected, control?.app == nil,
                  ((try? LaunchableApp.parse(phrase)) ?? nil) == nil, !CodingCommand.matches(phrase), FastIntent.match(phrase) == nil else {
                throw CheckError.failed("routing: \(phrase) is not the window action alone")
            }
            let encoded = try JSONEncoder().encode(control)
            try require(try JSONDecoder().decode(AppControlCommand.self, from: encoded).windowTiling == expected, "\(phrase) → \(expected)")
        }
        for phrase in ["나란히 놓지 마", "창 나란히 놓지 말고 닫아줘", "don't tile my windows", "tile 9 windows", "이거 열 개 나란히 놔줘",
                       "put one side by side", "다음 창 닫아줘", "창문 열어줘", "next window of the browser please do it now and more", "타일 가게 추천해줘",
                       "side by side comparison of iPhones", "next week", "다음 주 일정", "메모 열어줘", "", "다음 창\u{1b}"] {
            guard WindowTilingCommand.parse(phrase) == nil, ((try? AppControlCommand.parse(phrase)) ?? nil)?.windowTiling == nil else {
                throw CheckError.failed("not a window action but parsed: \(phrase)")
            }
        }
        print("PASS: negated, oversized, unrelated and control-character phrases are not window actions")
        for forged in [AppControlCommand(operation: .tileWindows, payload: "9"), .init(operation: .tileWindows, payload: "03"),
                       .init(operation: .tileWindows, payload: "x"), .init(operation: .nextWindow, payload: "1"),
                       .init(operation: .tileWindows, app: .notes), .init(operation: .hide, app: .notes)] {
            try require(forged.windowTiling == nil, "malformed window payload refused: \(forged.operation) \(forged.payload ?? "-")")
        }
        try require(try ConversationTools.parse("arrange_windows", arguments: ["mode": "tile", "count": 3]) == .windows(.tile(count: 3))
                    && ConversationTools.parse("arrange_windows", arguments: ["mode": "tile", "count": 0]) == .windows(.tile(count: nil))
                    && ConversationTools.parse("arrange_windows", arguments: ["mode": "next", "count": 0]) == .windows(.next)
                    && ConversationTools.parse("arrange_windows", arguments: ["mode": "previous", "count": 0]) == .windows(.previous),
                    "conversation tool arrange_windows decodes tile / next / previous")
        for arguments: [String: Any] in [["mode": "tile", "count": 1], ["mode": "tile", "count": 9], ["mode": "next", "count": 2],
                                         ["mode": "close", "count": 0], ["mode": "tile", "count": true], ["mode": "tile", "count": 2.5],
                                         ["mode": "tile"], ["mode": "tile", "count": 2, "extra": 1]] {
            do { _ = try ConversationTools.parse("arrange_windows", arguments: arguments); throw CheckError.failed("bad arrange_windows accepted: \(arguments)") }
            catch is CheckError { throw CheckError.failed("bad arrange_windows accepted: \(arguments)") }
            catch {}
        }
        print("PASS: bad arrange_windows arguments refused")
    }

    private static func suggesterCheck() throws {
        var suggester = WindowTilingSuggester(window: 90, minimumSwitches: 6, minimumDistinct: 3, cooldown: 600)
        let start = Date(timeIntervalSince1970: 1_000_000)
        var offered: [Int] = []
        for (step, key) in ["a", "b", "a", "c", "b", "c"].enumerated() {
            if let count = suggester.note(key, at: start.addingTimeInterval(Double(step) * 5), overlapping: true) { offered.append(count) }
        }
        try require(offered == [3], "six switches between three overlapping windows within 90 s → offer to tile 3")
        try require(suggester.note("a", at: start.addingTimeInterval(60), overlapping: true) == nil, "quiet during the cooldown")
        var tiled = WindowTilingSuggester()
        let none = ["a", "b", "c", "a", "b", "c", "a"].enumerated().compactMap { tiled.note($1, at: start.addingTimeInterval(Double($0)), overlapping: false) }
        try require(none.isEmpty, "windows already side by side → no suggestion")
        var slow = WindowTilingSuggester()
        let late = ["a", "b", "c", "a", "b", "c"].enumerated().compactMap { slow.note($1, at: start.addingTimeInterval(Double($0) * 40), overlapping: true) }
        try require(late.isEmpty, "switches spread over minutes → no suggestion")
        var two = WindowTilingSuggester()
        let pair = ["a", "b", "a", "b", "a", "b", "a"].enumerated().compactMap { two.note($1, at: start.addingTimeInterval(Double($0)), overlapping: true) }
        try require(pair.isEmpty, "only two windows → no suggestion")
    }

    private static func tilerCheck() async throws {
        let stub = await StubWindowAccess(trusted: true)
        await MainActor.run {
            stub.windowList = [
                TileWindow(id: 1, frame: CGRect(x: 600, y: 100, width: 700, height: 600), title: "Safari"),
                TileWindow(id: 2, frame: CGRect(x: 100, y: 120, width: 700, height: 600), title: "메모"),
                TileWindow(id: 3, frame: CGRect(x: 300, y: 140, width: 700, height: 600), title: "TextEdit"),
                TileWindow(id: 4, frame: CGRect(x: 350, y: 160, width: 700, height: 600), title: "Finder")
            ]
            stub.front = 1
        }
        let tiler = await WindowTiler(provider: stub)
        let answer = try await tiler.perform(.tile(count: 3))
        let (frames, focused, order) = await MainActor.run { (stub.windowList.prefix(3).map(\.frame), stub.focused, tiler.row) }
        let visible = await stub.displayList[0].visibleFrame
        try require(order == [2, 3, 1] && WindowRow.isDisjoint(frames) && frames.allSatisfy { inside($0, visible) },
                    "tiler: 3 front windows side by side in their left-to-right order, inside the screen")
        try require(focused == [1] && answer.contains("창 3개") && answer.contains("메모 · TextEdit · Safari") && answer.contains("⌃⌘→"),
                    "tiler keeps the front window focused and names the row")
        let untouched = await MainActor.run { stub.windowList[3].frame }
        try require(untouched == CGRect(x: 350, y: 160, width: 700, height: 600), "a fourth window is left where it was")
        _ = try await tiler.perform(.next)
        _ = try await tiler.perform(.next)
        _ = try await tiler.perform(.previous)
        _ = try await tiler.perform(.previous)
        _ = try await tiler.perform(.previous)
        let walk = await MainActor.run { stub.focused }
        try require(walk == [1, 2, 3, 2, 1, 3], "next / previous follow the tiled row (Safari → 메모 → TextEdit → 메모 → Safari → TextEdit)")
        await MainActor.run { stub.minimumWidths = [3: 600]; stub.focused = [] }
        let refit = try await tiler.perform(.tile(count: 3))
        let refitFrames = await MainActor.run { stub.windowList.prefix(3).map(\.frame) }
        try require(refitFrames[2].width >= 600 && WindowRow.isDisjoint(refitFrames) && !refit.contains("겹칠"),
                    "an app's minimum width is read back and the row re-planned without overlap")
        let dropStub = await StubWindowAccess(trusted: true)
        let before = [CGRect(x: 40, y: 60, width: 600, height: 500), CGRect(x: 300, y: 80, width: 600, height: 500),
                      CGRect(x: 600, y: 100, width: 900, height: 500)]
        await MainActor.run {
            dropStub.windowList = before.enumerated().map { TileWindow(id: $0 + 1, frame: $1, title: "W\($0 + 1)") }
            dropStub.front = 1
            dropStub.minimumWidths = [3: 900]
        }
        let dropTiler = await WindowTiler(provider: dropStub)
        do { _ = try await dropTiler.perform(.tile(count: 3)); throw CheckError.failed("an impossible row was reported as done") }
        catch let error as DarvisError {
            let (afterDrop, calls) = await MainActor.run { (dropStub.windowList.map(\.frame), dropStub.setFrameCalls) }
            try require(afterDrop == before && calls > 3 && error.errorDescription?.contains("원래 자리") == true,
                        "a counted window that cannot fit: every moved window is restored and the answer says so")
        }
        let wideStub = await StubWindowAccess(trusted: true)
        let wideBefore = [CGRect(x: 0, y: 30, width: 700, height: 500), CGRect(x: 200, y: 60, width: 700, height: 500)]
        await MainActor.run {
            wideStub.windowList = wideBefore.enumerated().map { TileWindow(id: $0 + 1, frame: $1, title: "V\($0 + 1)") }
            wideStub.front = 1
            wideStub.minimumWidths = [2: 1600]
        }
        let wideTiler = await WindowTiler(provider: wideStub)
        do { _ = try await wideTiler.perform(.tile(count: nil)); throw CheckError.failed("an overlapping, off-screen row was reported as done") }
        catch is DarvisError {
            let (afterWide, wideRow) = await MainActor.run { (wideStub.windowList.map(\.frame), wideTiler.row) }
            try require(afterWide[0] == wideBefore[0] && afterWide[1].origin == wideBefore[1].origin && wideRow.isEmpty,
                        "a window wider than the display: the row is rolled back, nothing reported as tiled")
        }
        let blindStub = await StubWindowAccess(trusted: true)
        let blindBefore = [CGRect(x: 0, y: 30, width: 700, height: 500), CGRect(x: 200, y: 60, width: 700, height: 500),
                           CGRect(x: 400, y: 90, width: 700, height: 500)]
        await MainActor.run {
            blindStub.windowList = blindBefore.enumerated().map { TileWindow(id: $0 + 1, frame: $1, title: "R\($0 + 1)") }
            blindStub.front = 1
            blindStub.unreadable = [3]
        }
        let blindTiler = await WindowTiler(provider: blindStub)
        do { _ = try await blindTiler.perform(.tile(count: 3)); throw CheckError.failed("a row with an unread frame was reported as done") }
        catch is DarvisError {
            let (afterBlind, blindRow) = await MainActor.run { (blindStub.windowList.map(\.frame), blindTiler.row) }
            try require(Array(afterBlind.prefix(2)) == Array(blindBefore.prefix(2)) && blindRow.isEmpty,
                        "a frame that cannot be read back fails the row and restores the windows already moved")
        }
        await MainActor.run { stub.windowList = [stub.windowList[0]] }
        do { _ = try await tiler.perform(.tile(count: 3)); throw CheckError.failed("tiled with one window") }
        catch let error as DarvisError { try require(error.errorDescription?.contains("1개") == true, "too few windows: a plain answer, nothing moved") }
        do { _ = try await tiler.perform(.next); throw CheckError.failed("moved with one window") }
        catch is DarvisError { print("PASS: next with a single window answers instead of failing hard") }
    }

    private static func permissionCheck() async throws {
        let stub = await StubWindowAccess(trusted: false)
        await MainActor.run {
            stub.windowList = [TileWindow(id: 1, frame: CGRect(x: 0, y: 30, width: 500, height: 500), title: "A", owner: 10),
                               TileWindow(id: 2, frame: CGRect(x: 200, y: 30, width: 500, height: 500), title: "B", owner: 11),
                               TileWindow(id: 3, frame: CGRect(x: 400, y: 30, width: 500, height: 500), title: "C", owner: 12)]
            stub.front = 1
        }
        let tiler = await WindowTiler(provider: stub, grantWait: .milliseconds(400), pollInterval: .milliseconds(20))
        let clock = ContinuousClock(), began = clock.now
        do { _ = try await tiler.perform(.tile(count: 2)); throw CheckError.failed("tiled without permission") }
        catch let error as DarvisError {
            try require(error.errorDescription == WindowTiler.permissionMissing && clock.now - began < .milliseconds(200),
                        "no Accessibility: immediate explanation that offers Settings (no hang, no crash)")
        }
        let (touched, opened, pending) = await MainActor.run { (stub.setFrameCalls + stub.windowsCalls, stub.settingsOpened, tiler.pending?.command) }
        try require(touched == 0 && opened == 0 && pending == .tile(count: 2), "without permission no window is read or moved; the request is kept for a retry")
        do { _ = try await tiler.perform(.next); throw CheckError.failed("moved without permission") }
        catch let error as DarvisError { try require(error.errorDescription == WindowTiler.permissionMissing, "next without permission: same explanation") }
        let waitStart = clock.now
        let noGrant = try await tiler.perform(.accessibilitySettings)
        let waited = clock.now - waitStart
        let openedOnce = await MainActor.run { stub.settingsOpened }
        try require(noGrant == WindowTiler.settingsOpenedNoGrant && waited >= .milliseconds(380) && waited < .seconds(2) && openedOnce == 1,
                    "accessibility settings opened once; without the switch the wait ends in \(waited)")
        _ = try? await tiler.perform(.tile(count: 2))
        await MainActor.run {
            stub.grantAfterChecks = 3
            stub.onOpenSettings = {
                stub.windowList.insert(TileWindow(id: 9, frame: CGRect(x: 300, y: 100, width: 700, height: 600), title: "시스템 설정", owner: 99), at: 0)
                stub.front = 9
            }
        }
        let granted = try await tiler.perform(.accessibilitySettings)
        let (moved, frames, retriedRow, settingsFrame) = await MainActor.run {
            (stub.setFrameCalls, stub.windowList.filter { [1, 2].contains($0.id) }.map(\.frame), tiler.row, stub.windowList.first { $0.id == 9 }?.frame)
        }
        try require(granted.hasPrefix("손쉬운 사용 권한이 켜졌어요.") && granted.contains("A · B") && moved == 2 && retriedRow == [1, 2]
                    && WindowRow.isDisjoint(frames) && settingsFrame == CGRect(x: 300, y: 100, width: 700, height: 600),
                    "permission granted while waiting → the kept request tiles the windows meant then, not System Settings now in front")
        try require(await MainActor.run { tiler.pending } == nil, "the retried request is cleared")
        let cancelStub = await StubWindowAccess(trusted: false)
        let cancelTiler = await WindowTiler(provider: cancelStub, grantWait: .seconds(30), pollInterval: .milliseconds(20))
        let cancelStart = clock.now
        let flag = CancelFlag()
        Task { try? await Task.sleep(for: .milliseconds(100)); flag.set() }
        do { _ = try await cancelTiler.perform(.accessibilitySettings, isCancelled: { flag.value }); throw CheckError.failed("wait not cancelled") }
        catch is CancellationError {
            try require(clock.now - cancelStart < .seconds(2), "cancelling while waiting for the permission stops the wait")
        }
        let trusted = await StubWindowAccess(trusted: true)
        let trustedTiler = await WindowTiler(provider: trusted)
        let already = try await trustedTiler.perform(.accessibilitySettings)
        let openedNever = await MainActor.run { trusted.settingsOpened }
        try require(already.contains("이미") && openedNever == 0, "permission already on: says so, opens nothing")
    }

    private static func hostValidationCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-window-tiling-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        var forged: [TaskRequest] = []
        var request = TaskRequest(kind: .appControl, prompt: "이거 세 개 나란히 놔줘", target: "Mac 앱")
        request.appControl = .init(operation: .tileWindows, payload: "2"); forged.append(request)
        request = TaskRequest(kind: .appControl, prompt: "다음 창", target: "Mac 앱")
        request.appControl = .init(operation: .previousWindow); forged.append(request)
        request = TaskRequest(kind: .appControl, prompt: "다음 창", target: "Safari")
        request.appControl = .init(operation: .nextWindow); forged.append(request)
        for bad in forged {
            do { _ = try await host.submit(bad); throw CheckError.failed("forged window request accepted") }
            catch is CheckError { throw CheckError.failed("forged window request accepted") }
            catch {}
        }
        try require(await store.all().isEmpty, "host refuses a window action that does not match the words or target, before persistence")
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

@MainActor final class StubWindowAccess: WindowAccessProviding {
    var trusted: Bool
    var grantAfterChecks: Int?
    var windowList: [TileWindow] = []
    var displayList = [TileDisplay(id: 0, visibleFrame: CGRect(x: 0, y: 25, width: 1512, height: 920))]
    var front: Int?
    var focused: [Int] = []
    var minimumWidths: [Int: CGFloat] = [:]
    var unreadable: Set<Int> = []
    var settingsOpened = 0
    var setFrameCalls = 0
    var windowsCalls = 0

    init(trusted: Bool) { self.trusted = trusted }

    func isTrusted() -> Bool {
        if !trusted, let remaining = grantAfterChecks {
            if remaining <= 1 { trusted = true; grantAfterChecks = nil } else { grantAfterChecks = remaining - 1 }
        }
        return trusted
    }
    var onOpenSettings: () -> Void = {}
    func openAccessibilitySettings() { settingsOpened += 1; onOpenSettings() }
    func visibleWindowKeys() -> [TileWindowKey] {
        guard let front, let index = windowList.firstIndex(where: { $0.id == front }) else { return windowList.map(\.key) }
        var list = windowList; let window = list.remove(at: index); list.insert(window, at: 0)
        return list.map(\.key)
    }
    func windows() throws -> [TileWindow] {
        windowsCalls += 1
        guard trusted else { throw DarvisError.unsupported(WindowTiler.permissionMissing) }
        guard let front, let index = windowList.firstIndex(where: { $0.id == front }) else { return windowList }
        var list = windowList; let window = list.remove(at: index); list.insert(window, at: 0)
        return list
    }
    func displays() -> [TileDisplay] { displayList }
    func frontmostWindowID() -> Int? { front }
    func setFrame(_ id: Int, _ frame: CGRect) throws -> CGRect {
        guard trusted else { throw DarvisError.unsupported(WindowTiler.permissionMissing) }
        guard let index = windowList.firstIndex(where: { $0.id == id }) else { throw DarvisError.unsupported("gone") }
        setFrameCalls += 1
        var actual = frame
        actual.size.width = max(frame.width, minimumWidths[id] ?? 0)
        windowList[index].frame = actual
        if unreadable.contains(id) { throw DarvisError.unsupported("창이 어디에 놓였는지 확인하지 못했어요.") }
        return actual
    }
    func focus(_ id: Int) throws {
        guard trusted, windowList.contains(where: { $0.id == id }) else { throw DarvisError.unsupported("gone") }
        focused.append(id); front = id
    }
}
