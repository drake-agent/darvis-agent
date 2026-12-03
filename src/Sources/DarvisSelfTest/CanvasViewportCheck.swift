import Foundation
import DarvisUI

@MainActor
func canvasViewportCheck() async throws {
    #if os(macOS)
    func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }
    func near(_ a: CGPoint, _ b: CGPoint) -> Bool { near(a.x, b.x) && near(a.y, b.y) }
    let start = CallCanvasViewport(pan: CGSize(width: 30, height: -20), scale: 1.3)

    let swiped = start.scrolled(CanvasScrollInput(delta: CGSize(width: -42.5, height: 17), precise: true))
    try require(swiped.pan == CGSize(width: -12.5, height: -3) && swiped.scale == start.scale, "trackpad scroll pans by its delta")
    var far = start
    for _ in 0..<400 { far = far.scrolled(CanvasScrollInput(delta: CGSize(width: 0, height: -900), precise: true)) }
    try require(near(far.pan.height, start.pan.height - 360_000) && far.pan.width == start.pan.width, "pan has no stop")

    let wheel = start.scrolled(CanvasScrollInput(delta: CGSize(width: 0, height: 2), precise: false))
    try require(wheel.pan == CGSize(width: 30, height: -20 + 2 * CanvasScroll.wheelLine), "wheel scrolls vertically by lines")
    let sideways = start.scrolled(CanvasScrollInput(delta: CGSize(width: 0, height: 1), precise: false, shift: true))
    try require(sideways.pan == CGSize(width: 30 + CanvasScroll.wheelLine, height: -20), "shift + wheel scrolls horizontally")
    try require(start.scrolled(CanvasScrollInput(delta: CGSize(width: CGFloat.nan, height: 3), precise: true)) == start, "a bad delta changes nothing")

    let pointer = CGPoint(x: 612, y: 288)
    for input in [CanvasScrollInput(delta: CGSize(width: 0, height: 40), precise: true, zooms: true, at: pointer),
                  CanvasScrollInput(delta: CGSize(width: 0, height: -3), precise: false, zooms: true, at: pointer),
                  CanvasScrollInput(delta: CGSize(width: 0, height: -40), precise: true, inverted: true, zooms: true, at: pointer)] {
        let zoomed = start.scrolled(input)
        try require(zoomed.scale != start.scale && near(start.world(pointer), zoomed.world(pointer)),
                    "⌘ + scroll zooms about the pointer (\(input))")
    }
    try require(start.scrolled(CanvasScrollInput(delta: CGSize(width: 0, height: 40), precise: true, zooms: true, at: pointer)).scale > start.scale,
                "fingers away zoom in")
    try require(start.scrolled(CanvasScrollInput(delta: CGSize(width: 0, height: -40), precise: true, inverted: true, zooms: true, at: pointer)).scale > start.scale,
                "natural scrolling keeps fingers-away as zoom in")

    try require(CallCanvasViewport.range == 0.1...4, "zoom range is 10 %–400 % (\(CallCanvasViewport.range))")
    let anchor = CGPoint(x: 200, y: 140)
    let maxed = start.zoomed(by: 1_000, at: anchor), floored = start.zoomed(by: 0.000_1, at: anchor)
    try require(maxed.scale == 4 && near(start.world(anchor), maxed.world(anchor)), "zoom in stops at 400 % about the anchor")
    try require(floored.scale == 0.1 && near(start.world(anchor), floored.world(anchor)), "zoom out stops at 10 % about the anchor")
    var wheeling = start
    for _ in 0..<200 { wheeling = wheeling.scrolled(CanvasScrollInput(delta: CGSize(width: 0, height: -5), precise: false, zooms: true, at: anchor)) }
    try require(wheeling.scale == 0.1 && near(start.world(anchor), wheeling.world(anchor)), "⌘ + wheel stops at 10 %")
    let center = CGPoint(x: 560, y: 350)
    let inOut = start.zoomed(by: CanvasScroll.buttonZoom, at: center).zoomed(by: 1 / CanvasScroll.buttonZoom, at: center)
    try require(near(inOut.scale, start.scale) && near(inOut.pan.width, start.pan.width) && near(inOut.pan.height, start.pan.height),
                "+ then − comes back")

    let view = CGSize(width: 1240, height: 780)
    let wide = CGRect(x: -4_000, y: 300, width: 9_000, height: 1_200)
    let fit = CallCanvasViewport.fitAll(wide, in: view, fallback: CallCanvasViewport())
    let topLeft = CGPoint(x: wide.minX * fit.scale + fit.pan.width, y: wide.minY * fit.scale + fit.pan.height)
    let bottomRight = CGPoint(x: wide.maxX * fit.scale + fit.pan.width, y: wide.maxY * fit.scale + fit.pan.height)
    try require(fit.scale < 0.35 && fit.scale >= CallCanvasViewport.range.lowerBound, "a wide board fits below the old 35 % (\(fit.scale))")
    try require(topLeft.x >= 0 && topLeft.y >= 0 && bottomRight.x <= view.width && bottomRight.y <= view.height, "every node is on screen")
    let huge = CallCanvasViewport.fitAll(CGRect(x: 0, y: 0, width: 200_000, height: 100), in: view, fallback: CallCanvasViewport())
    try require(huge.scale == CallCanvasViewport.range.lowerBound, "a board past 10 % fits at the floor")
    let small = CallCanvasViewport.fitAll(CGRect(x: 40, y: 32, width: 300, height: 100), in: view, fallback: CallCanvasViewport())
    try require(small.scale == 1, "a small board is never blown up past 100 %")
    let asking = CGRect(x: 40, y: -96, width: 1_000, height: 420)
    let covered = CallCanvasViewport.fitAll(asking, in: view, top: 56, bottom: 64, fallback: CallCanvasViewport())
    let askTop = asking.minY * covered.scale + covered.pan.height, askBottom = asking.maxY * covered.scale + covered.pan.height
    try require(askTop >= 56 && askBottom <= view.height - 64, "fit all keeps my node under the top bar (\(askTop)…\(askBottom))")
    let home = CallCanvasViewport(pan: CGSize(width: 0, height: 64), scale: 1)
    try require(CallCanvasViewport.fitAll(.null, in: view, fallback: home) == home, "an empty board goes home")

    var crowded: [CGFloat] = []
    for scale in stride(from: CallCanvasViewport.range.lowerBound, through: CallCanvasViewport.range.upperBound, by: 0.01) {
        let world = CallCanvasGrid.worldStep * scale
        guard let grid = CallCanvasGrid(scale: scale),
              grid.step >= CallCanvasGrid.minSpacing, grid.step < CallCanvasGrid.minSpacing * 2 || grid.step == world else {
            crowded.append(scale); continue
        }
    }
    try require(crowded.isEmpty, "the grid's spacing stays between one and two minimums when thinned (\(crowded))")
    let threshold = CallCanvasGrid.minSpacing / CallCanvasGrid.worldStep
    let beforeDoubling = CallCanvasGrid(scale: threshold + 0.000_1), afterDoubling = CallCanvasGrid(scale: threshold - 0.000_1)
    try require((beforeDoubling?.minorFade ?? 1) < 0.01 && (afterDoubling?.minorFade ?? 0) > 0.99,
                "the in-between dots are gone right before the spacing doubles and the doubled grid shows whole")
    try require(CallCanvasGrid(scale: 1)?.minorFade == 1, "at 100 % every dot shows")
    print("canvas viewport: pan, wheel, zoom about a point, 10 %–400 %, fit all, grid OK")
    #endif
}
