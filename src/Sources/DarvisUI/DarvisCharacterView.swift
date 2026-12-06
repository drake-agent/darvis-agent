import SwiftUI
import ImageIO
import QuartzCore

package enum DarvisSphereLayers {
    package struct Layers { let body: Image; let glass: Image }
    nonisolated(unsafe) package static let loaded: Layers? = {
        guard let body = load("sphere-body"), let glass = load("sphere-glass") else { return nil }
        return Layers(body: body, glass: glass)
    }()
    nonisolated(unsafe) package static let floor: Image? = load("sphere-floor")

    private static let resourceBundle: Bundle? = {
        for bundle in Bundle.allBundles + Bundle.allFrameworks {
            for inner in (bundle.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? []) where inner.lastPathComponent.contains("DarvisUI") {
                if let resolved = Bundle(url: inner) { return resolved }
            }
        }
        return nil
    }()

    static func load(_ name: String) -> Image? {
        var urls: [URL] = []
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Character") { urls.append(url) }
        if let directory = ProcessInfo.processInfo.environment["DARVIS_CHARACTER_ASSETS"] {
            urls.append(URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        if let url = resourceBundle?.url(forResource: name, withExtension: "png") { urls.append(url) }
        for url in urls {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
            let image: CGImage?
            #if os(iOS)
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024
            ]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
            #else
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            #endif
            guard let image, let keyed = lightAsAlpha(image) else { continue }
            return Image(decorative: keyed, scale: 1)
        }
        return nil
    }

    static func lightAsAlpha(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        let byteCount = width * height * 4
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let raw = context.data else { return nil }
        let pixels = raw.assumingMemoryBound(to: UInt8.self)
        var i = 0
        while i < byteCount {
            let r = pixels[i]
            let g = pixels[i &+ 1]
            let b = pixels[i &+ 2]
            let m = r >= g ? r : g
            pixels[i &+ 3] = m >= b ? m : b
            i &+= 4
        }
        return context.makeImage()
    }
}

public enum DarvisCharacterAssets {
    public static func prewarm() {
        Task.detached(priority: .utility) { _ = DarvisSphereLayers.loaded }
    }
}

@MainActor
package enum DarvisSphereStill {
    package struct Layers {
        let body: Image
        let stars: Image?
        let over: Image
    }

    struct Key: Hashable {
        let red: Int, green: Int, blue: Int
        let tier: DarvisCharacterFace.Tier
        let pixels: Int
    }

    static let limit = 12
    static let churnMisses = 6
    static let churnWindow = 0.5
    private static var cache: [Key: Layers] = [:]
    private static var order: [Key] = []
    private static var misses: [CFTimeInterval] = []
    private static var lastMiss: Key?

    static func layers(for key: Key, now: CFTimeInterval = CACurrentMediaTime(), make: () -> Layers?) -> Layers? {
        if let hit = cache[key] { return hit }
        if key != lastMiss {
            lastMiss = key
            misses = misses.filter { now - $0 < churnWindow } + [now]
            guard misses.count <= churnMisses else { return nil }
        }
        guard let made = make() else { return nil }
        cache[key] = made
        order.append(key)
        if order.count > limit { cache[order.removeFirst()] = nil }
        return made
    }
}

package struct DarvisCharacter: View {
    let state: DarvisCharacterState
    let diameter: CGFloat
    let color: DarvisRGB
    var animates: Bool
    var pokedAt: Date?
    var pointerMovedAt: Date?
    var gaze: @MainActor () -> DarvisCharacterGaze?
    var point: DarvisCharacterPoint?
    var canvasDiameter: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    @State private var origin = Date()
    @State private var previous: DarvisCharacterPose
    @State private var changedAt = Date.distantPast
    @State private var boosted = false
    @State private var eyeDiameter: CGFloat?
    @State private var follower = DarvisGazeFollowBox()
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    package init(state: DarvisCharacterState, diameter: CGFloat, color: DarvisRGB, animates: Bool = true,
                 pokedAt: Date? = nil, pointerMovedAt: Date? = nil,
                 gaze: @escaping @MainActor () -> DarvisCharacterGaze? = { nil }, point: DarvisCharacterPoint? = nil,
                 canvasDiameter: CGFloat? = nil) {
        self.state = state
        self.diameter = diameter
        self.color = color
        self.animates = animates
        self.pokedAt = pokedAt
        self.pointerMovedAt = pointerMovedAt
        self.gaze = gaze
        self.point = point
        self.canvasDiameter = canvasDiameter
        _previous = State(initialValue: .resting(state))
    }

    package var body: some View {
        Group {
            if DarvisCharacterMotion.isContinuous(state) || reduceMotion || !animates {
                let fast = boosted || state == .listening || state == .speaking
                TimelineView(.animation(minimumInterval: fast ? 1.0 / 30 : 1.0 / 15, paused: !animates || reduceMotion)) { timeline in
                    face(at: timeline.date)
                }
            } else {
                TimelineView(DarvisCharacterSchedule(state: state, origin: origin, changedAt: changedAt,
                                                     pointerMovedAt: pointerMovedAt, pokedAt: pokedAt)) { timeline in
                    face(at: timeline.date)
                }
            }
        }
        .frame(width: diameter * DarvisCharacterFace.padding, height: diameter * DarvisCharacterFace.padding)
        .onChange(of: diameter) { old, new in
            guard canvasDiameter != nil, old != new else { return }
            eyeDiameter = old
            let target = new
            DispatchQueue.main.asyncAfter(deadline: .now() + DarvisCharacterMotion.eyeShapeSwitchDelay) {
                if diameter == target { eyeDiameter = nil }
            }
        }
        .onChange(of: state) { old, _ in
            let now = Date()
            previous = pose(of: old, at: now)
            changedAt = now
            boosted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + DarvisCharacterMotion.boostDuration) {
                if changedAt == now { boosted = false }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func face(at date: Date) -> some View {
        let face = DarvisCharacterFace(pose: pose(of: state, at: date), time: date.timeIntervalSince(origin), color: color,
                                       twinkle: DarvisCharacterMotion.isContinuous(state), point: point,
                                       miniDiameter: canvasDiameter == nil ? nil : (eyeDiameter ?? diameter))
        if let canvasDiameter {
            let drawn = max(canvasDiameter, diameter)
            face.frame(width: drawn * DarvisCharacterFace.padding, height: drawn * DarvisCharacterFace.padding)
                .scaleEffect(diameter / drawn)
        } else {
            face
        }
    }

    private func pose(of state: DarvisCharacterState, at date: Date) -> DarvisCharacterPose {
        DarvisCharacterMotion.frame(from: previous, to: state, elapsed: date.timeIntervalSince(changedAt),
                                    time: date.timeIntervalSince(origin), gaze: reduceMotion ? nil : gaze(),
                                    pokeElapsed: pokedAt.map { date.timeIntervalSince($0) }, reduceMotion: reduceMotion,
                                    follower: &follower.value)
    }
}

private final class DarvisGazeFollowBox {
    var value = DarvisGazeFollow()
}

package struct DarvisCharacterSchedule: TimelineSchedule {
    let state: DarvisCharacterState
    let origin: Date
    let changedAt: Date
    let pointerMovedAt: Date?
    let pokedAt: Date?

    package init(state: DarvisCharacterState, origin: Date, changedAt: Date, pointerMovedAt: Date?, pokedAt: Date?) {
        self.state = state; self.origin = origin; self.changedAt = changedAt
        self.pointerMovedAt = pointerMovedAt; self.pokedAt = pokedAt
    }

    package func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(schedule: self, time: startDate.timeIntervalSince(origin) - 1e-6)
    }

    package struct Entries: Sequence, IteratorProtocol {
        let schedule: DarvisCharacterSchedule
        var time: Double

        package mutating func next() -> Date? {
            let origin = schedule.origin
            guard let next = DarvisCharacterMotion.nextFrame(
                after: time, state: schedule.state, changedAt: schedule.changedAt.timeIntervalSince(origin),
                pointerMovedAt: schedule.pointerMovedAt?.timeIntervalSince(origin),
                pokedAt: schedule.pokedAt?.timeIntervalSince(origin)) else { return nil }
            time = next
            return origin.addingTimeInterval(next)
        }
    }
}

package struct DarvisCharacterFace: View {
    package static let padding: CGFloat = 1.7
    let pose: DarvisCharacterPose
    let time: Double
    let color: DarvisRGB
    let twinkle: Bool
    let point: DarvisCharacterPoint?
    let miniDiameter: CGFloat?
    @Environment(\.darvisCharacterFloor) private var floor
    @Environment(\.darvisCharacterPlain) private var plain
    @Environment(\.darvisCharacterPainted) private var painted
    @Environment(\.displayScale) private var displayScale

    package init(pose: DarvisCharacterPose, time: Double, color: DarvisRGB, twinkle: Bool = true, point: DarvisCharacterPoint? = nil,
                 miniDiameter: CGFloat? = nil) {
        self.pose = pose; self.time = time; self.color = color; self.twinkle = twinkle; self.point = point
        self.miniDiameter = miniDiameter
    }

    package var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            if DarvisCPUFrame.fits(size, scale: displayScale), let frame = cpuFrame(size: size, scale: displayScale) {
                Image(decorative: frame, scale: displayScale)
                    .resizable()
                    .frame(width: size.width, height: size.height)
            } else {
                Canvas { context, size in draw(in: context, size: size) }
            }
        }
    }

    package func cpuFrame(size: CGSize, scale: CGFloat) -> CGImage? {
        DarvisCPUFrame.image(size: size, scale: scale) { context, size in draw(in: context, size: size) }
    }

    package func gpuFrame(size: CGSize, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: Canvas { context, size in draw(in: context, size: size) }
            .frame(width: size.width, height: size.height))
        renderer.scale = scale
        return renderer.cgImage
    }

    private func draw(in context: GraphicsContext, size: CGSize) {
        let side = min(size.width, size.height)
        let radius = side / (2 * Self.padding)
        guard radius > 0 else { return }
        let mini = min(1, max(0, (40 - (miniDiameter ?? radius * 2)) / 16))
        var context = context
        if floor, Self.tier(diameter: miniDiameter ?? radius * 2) != .small, (point?.amount ?? 0) < 0.01 {
            var ground = context
            ground.translateBy(x: size.width / 2, y: size.height / 2)
            if Self.tier(diameter: miniDiameter ?? radius * 2) == .full, let floorImage = DarvisSphereLayers.floor {
                drawFloorImage(floorImage, in: ground, radius: radius * pose.scale)
            } else {
                drawFloor(in: ground, radius: radius * pose.scale)
            }
        }
        context.translateBy(x: size.width / 2 + pose.shake * radius, y: size.height / 2 + pose.hop * radius * 2)
        if pose.ring > 0.02, !plain {
            for index in 0..<2 {
                let phase = (time * 0.9 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                context.stroke(circle(radius * (1.04 + phase * 0.6)),
                               with: .color(pose.glow.color((1 - phase) * 0.4 * pose.ring * (0.4 + pose.voice))),
                               lineWidth: max(0.5, radius * 0.04))
            }
        }
        var body = context
        body.translateBy(x: pose.followX * radius * 0.22 * DarvisCharacterMotion.bodyShift,
                         y: pose.followY * radius * 0.17 * DarvisCharacterMotion.bodyShift)
        body.rotate(by: .radians(pose.tilt))
        body.scaleBy(x: pose.scale * pose.squashX, y: pose.scale * pose.squashY)
        drawFace(in: body, radius: radius, mini: mini, outline: outline(radius))
        if !plain { drawBadge(in: context, radius: radius) }
    }

    private func outline(_ r: Double) -> (Double) -> Path {
        guard let point, point.amount > 0.01 else { return { circle($0) } }
        let geometry = DarvisPointGeometry(angle: point.angle - pose.tilt, amount: point.amount)
        return { geometry.body(radius: $0) }
    }

    package enum Tier: Equatable { case full, medium, small }

    package static func tier(diameter: Double) -> Tier { diameter >= 96 ? .full : diameter >= 40 ? .medium : .small }

    private func drawFace(in context: GraphicsContext, radius r: Double, mini: Double, outline shape: (Double) -> Path) {
        let light = color.isLight
        let tier = Self.tier(diameter: miniDiameter ?? r * 2)
        let square = Path(CGRect(x: -2 * r, y: -2 * r, width: 4 * r, height: 4 * r))
        var inside = context
        inside.clip(to: shape(r))
        let round = (point?.amount ?? 0) < 0.01
        let layers = (tier == .full || (painted && tier == .medium)) && round ? DarvisSphereLayers.loaded : nil
        let still = round && layers == nil ? stillLayers(radius: r, tier: tier, light: light) : nil
        let disc = CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
        if let still { inside.draw(still.body, in: disc) } else { drawBody(in: inside, radius: r, light: light) }
        let inner = 0.03 + 0.26 * pose.glowAlpha + (pose.badgeState == .speaking ? 0.22 * pose.voice : 0)
        inside.fill(square, with: .radialGradient(Gradient(colors: [pose.glow.color(inner), pose.glow.color(0)]),
                                                  center: CGPoint(x: 0, y: r * 1.0), startRadius: 0, endRadius: r * 1.35))
        if let layers {
            drawLayer(layers.body, in: inside, radius: r)
        } else if let still {
            if let stars = still.stars {
                var field = inside
                if twinkle, pose.badgeState == .thinking { field.rotate(by: .radians(time * 0.04)) }
                field.draw(stars, in: disc)
            }
            drawStars(in: inside, radius: r, tier: tier, light: light, which: .twinkling)
        } else {
            drawStars(in: inside, radius: r, tier: tier, light: light, which: .all)
        }
        drawEyes(in: inside, radius: r, mini: tier == .small ? 1 : mini, light: light) // design-ok:
        if let still { inside.draw(still.over, in: disc) } else { drawEdge(in: inside, radius: r, light: light) }
        if let layers {
            drawLayer(layers.glass, in: context, radius: r)
            let tint = pose.glow.mixed(with: DarvisCharacterPalette.white, 0.35)
            context.stroke(circle(r * 0.985), with: .color(tint.color(0.7 * min(1, pose.glowAlpha))), lineWidth: max(0.8, r * 0.035))
        } else {
            drawGlass(in: context, inside: inside, radius: r, tier: tier, light: light, shape: shape, still: still != nil)
        }
    }

    private func drawBody(in context: GraphicsContext, radius r: Double, light: Bool) {
        let shades = bodyShades(light: light)
        context.withCGContext { cg in
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                            colors: shades.map(\.cgColor) as CFArray, locations: [0, 0.62, 1]) else { return }
            cg.drawRadialGradient(gradient, startCenter: CGPoint(x: 0, y: r * 0.08), startRadius: 0,
                                  endCenter: CGPoint(x: 0, y: r * 0.04), endRadius: r,
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    private func bodyShades(light: Bool) -> [DarvisRGB] {
        light
            ? [color.mixed(with: DarvisCharacterPalette.white, 0.35), color, color.mixed(with: DarvisCharacterPalette.black, 0.18)]
            : [color.mixed(with: DarvisCharacterPalette.black, 0.8), color.mixed(with: DarvisCharacterPalette.black, 0.5),
               color.mixed(with: DarvisCharacterPalette.white, 0.07)]
    }

    private func drawEdge(in context: GraphicsContext, radius r: Double, light: Bool) {
        let square = Path(CGRect(x: -2 * r, y: -2 * r, width: 4 * r, height: 4 * r))
        context.fill(square, with: .radialGradient(Gradient(stops: [.init(color: .black.opacity(0), location: 0.74),
                                                                     .init(color: .black.opacity(light ? 0.14 : 0.42), location: 1)]),
                                                   center: .zero, startRadius: 0, endRadius: r))
    }

    private func stillLayers(radius r: Double, tier: Tier, light: Bool) -> DarvisSphereStill.Layers? {
        let pixels = Int((r * displayScale).rounded(.up))
        guard pixels >= 4, pixels <= 1024 else { return nil }
        let key = DarvisSphereStill.Key(red: Int(color.red * 255), green: Int(color.green * 255), blue: Int(color.blue * 255),
                                        tier: tier, pixels: pixels)
        return DarvisSphereStill.layers(for: key) {
            let scale = Double(pixels) / r
            guard let body = picture(radius: r, scale: scale, { drawBody(in: $0, radius: r, light: light) }),
                  let over = picture(radius: r, scale: scale, { context in
                      drawEdge(in: context, radius: r, light: light)
                      drawGlassStill(in: context, radius: r, tier: tier)
                  }) else { return nil }
            let stars = tier == .small ? nil : picture(radius: r, scale: scale) { drawStars(in: $0, radius: r, tier: tier, light: light, which: .steady) }
            return DarvisSphereStill.Layers(body: Image(decorative: body, scale: 1), stars: stars.map { Image(decorative: $0, scale: 1) },
                                            over: Image(decorative: over, scale: 1))
        }
    }

    private func picture(radius r: Double, scale: Double, _ draw: @escaping (GraphicsContext) -> Void) -> CGImage? {
        let renderer = ImageRenderer(content: Canvas { context, _ in
            var context = context
            context.translateBy(x: r, y: r)
            context.clip(to: circle(r))
            draw(context)
        }.frame(width: 2 * r, height: 2 * r))
        renderer.scale = scale
        return renderer.cgImage
    }

    enum StarSet { case all, steady, twinkling }

    private func drawStars(in context: GraphicsContext, radius r: Double, tier: Tier, light: Bool, which: StarSet) {
        let count = tier == .full ? 110 : tier == .medium ? 34 : 0
        guard count > 0 else { return }
        var field = context
        if which != .steady, twinkle, pose.badgeState == .thinking { field.rotate(by: .radians(time * 0.04)) }
        let starColor = light ? DarvisCharacterPalette.ink : DarvisCharacterPalette.starlight
        let unit = max(0.35, r * (tier == .full ? 0.009 : 0.014))
        for index in 0..<count {
            if which == .steady, index % 7 == 0 { continue }
            if which == .twinkling, index % 7 != 0 { continue }
            let i = Double(index)
            let distance = sqrt(DarvisCharacterMotion.hash(i, 11)) * r * 0.97
            let angle = DarvisCharacterMotion.hash(i, 13) * 2 * .pi
            let point = CGPoint(x: cos(angle) * distance, y: sin(angle) * distance)
            let size = unit * (0.6 + 1.2 * DarvisCharacterMotion.hash(i, 17))
            var brightness = 0.25 + 0.55 * DarvisCharacterMotion.hash(i, 19)
            if twinkle, index % 7 == 0 { brightness *= 0.6 + 0.4 * sin(time * (1.3 + i * 0.07) + i) }
            field.fill(circle(size, at: point), with: .color(starColor.color(brightness * (light ? 0.35 : 1))))
            if tier == .full, index % 23 == 0, !light {
                let arm = size * 4
                var cross = Path()
                cross.move(to: CGPoint(x: point.x - arm, y: point.y)); cross.addLine(to: CGPoint(x: point.x + arm, y: point.y))
                cross.move(to: CGPoint(x: point.x, y: point.y - arm)); cross.addLine(to: CGPoint(x: point.x, y: point.y + arm))
                field.stroke(cross, with: .color(starColor.color(brightness * 0.6)), lineWidth: max(0.3, size * 0.35))
            }
        }
    }

    private func drawGlass(in context: GraphicsContext, inside: GraphicsContext, radius r: Double, tier: Tier, light: Bool,
                           shape: (Double) -> Path, still: Bool = false) {
        let rimWidth = max(tier == .small ? 1.1 : 0.6, r * (tier == .full ? 0.055 : tier == .medium ? 0.08 : 0.14))
        let tint = pose.glow.mixed(with: DarvisCharacterPalette.white, 0.75 - 0.55 * min(1, pose.glowAlpha))
        let rim = Gradient(stops: [.init(color: .white.opacity(0.95), location: 0),
                                   .init(color: tint.color(tier == .small ? 0.8 : 0.5), location: 0.3),
                                   .init(color: tint.color(tier == .small ? 0.7 : 0.18), location: 0.62),
                                   .init(color: pose.glow.mixed(with: DarvisCharacterPalette.white, 0.35).color(0.95), location: 1)])
        let rimShading = GraphicsContext.Shading.linearGradient(rim, startPoint: CGPoint(x: -r * 0.75, y: -r), endPoint: CGPoint(x: r * 0.6, y: r))
        if let point, point.amount > 0.01 {
            let geometry = DarvisPointGeometry(angle: point.angle - pose.tilt, amount: point.amount)
            var rimContext = context
            rimContext.clip(to: shape(r))
            let style = StrokeStyle(lineWidth: 2 * rimWidth, lineCap: .butt, lineJoin: .miter, miterLimit: 4)
            rimContext.stroke(shape(r), with: rimShading, style: style)
            let accent = light ? DarvisCharacterPalette.ink.color(0.18 * geometry.amount) : DarvisCharacterPalette.starlight.color(0.2 * geometry.amount)
            rimContext.stroke(geometry.front(radius: r), with: .color(accent), style: style)
            if geometry.amount > 0.3 { return }
        } else {
            context.stroke(shape(r - rimWidth / 2), with: rimShading, lineWidth: rimWidth)
        }
        if !still { drawGlassStill(in: inside, radius: r, tier: tier) }
        if tier == .full {
            inside.stroke(arc(radius: r * 0.93, from: 70, to: 115), with: .color(tint.color(0.3)),
                          style: StrokeStyle(lineWidth: r * 0.02, lineCap: .round))
        }
    }

    private func drawGlassStill(in inside: GraphicsContext, radius r: Double, tier: Tier) {
        guard tier != .small else {
            inside.stroke(arc(radius: r * 0.74, from: 205, to: 238), with: .color(.white.opacity(0.75)),
                          style: StrokeStyle(lineWidth: max(0.8, r * 0.09), lineCap: .round))
            return
        }
        inside.stroke(arc(radius: r * 0.86, from: 196, to: 252), with: .color(.white.opacity(0.62)),
                      style: StrokeStyle(lineWidth: r * 0.055, lineCap: .round))
        inside.stroke(arc(radius: r * 0.88, from: 330, to: 18), with: .color(.white.opacity(0.42)),
                      style: StrokeStyle(lineWidth: r * 0.035, lineCap: .round))
        if tier == .full {
            inside.stroke(circle(r * 0.93), with: .color(.white.opacity(0.08)), lineWidth: max(0.4, r * 0.012))
        }
    }

    private func drawLayer(_ image: Image, in context: GraphicsContext, radius r: Double) {
        let layer = context
        let side = r * 2.5
        layer.draw(image, in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
    }

    private func drawFloorImage(_ image: Image, in context: GraphicsContext, radius r: Double) {
        let layer = context
        let width = r * 3.1, height = width / 3
        let ringY = r * 1.1
        layer.draw(image, in: CGRect(x: -width / 2, y: ringY - height * 0.41, width: width, height: height))
        if pose.glowAlpha > 0.25 {
            let tint = pose.glow.mixed(with: DarvisCharacterPalette.white, 0.4)
            layer.stroke(Path(ellipseIn: CGRect(x: -r * 0.76, y: ringY - r * 0.11, width: r * 1.52, height: r * 0.2)),
                         with: .color(tint.color(0.35 * pose.glowAlpha)), lineWidth: max(0.6, r * 0.02))
        }
    }

    private func drawFloor(in context: GraphicsContext, radius r: Double) {
        let y = r * 1.12
        let tint = pose.glow.mixed(with: DarvisCharacterPalette.white, 0.6)
        let ellipse = Path(ellipseIn: CGRect(x: -r * 0.78, y: y - r * 0.085, width: r * 1.56, height: r * 0.17))
        context.stroke(ellipse, with: .color(tint.color(0.5)), lineWidth: max(0.6, r * 0.016))
    }

    private func arc(radius: Double, from start: Double, to end: Double) -> Path {
        var path = Path()
        path.addArc(center: .zero, radius: radius, startAngle: .degrees(start), endAngle: .degrees(end < start ? end + 360 : end), clockwise: false)
        return path
    }

    private func drawEyes(in context: GraphicsContext, radius r: Double, mini: Double, light: Bool) {
        let eyeWidth = r * 0.27 * pose.eyeWidth * (1 + 0.15 * mini)
        let eyeHeight = r * 0.58 * pose.eyeHeight * (1 + 0.12 * mini)
        var center = CGPoint(x: pose.gazeX * r * 0.22, y: pose.eyeY * r + pose.gazeY * r * 0.17 + r * 0.02)
        var gap = r * 0.3 * (1 + 0.04 * mini)
        if let point, point.amount > 0.01 {
            let a = min(1, point.amount), angle = point.angle - pose.tilt
            center = CGPoint(x: center.x * (1 - a) + cos(angle) * r * 0.27 * a,
                             y: (pose.eyeY * r + r * 0.02) + (center.y - pose.eyeY * r - r * 0.02) * (1 - a) + sin(angle) * r * 0.27 * a)
            gap -= r * 0.02 * a * abs(cos(angle))
        }
        let ink = (light ? DarvisCharacterPalette.ink : DarvisCharacterPalette.eyeGlow).color()
        let eyes = context
        let scales = DarvisCharacterMotion.eyeScales(gazeX: pose.gazeX, pointAmount: point?.amount ?? 0)
        for side in [-1.0, 1.0] {
            var eye = eyes
            eye.translateBy(x: side * gap + center.x, y: center.y)
            let scale = side < 0 ? scales.left : scales.right
            eye.scaleBy(x: scale, y: scale)
            eye.rotate(by: .radians(side * pose.brow))
            if pose.smile < 0.98 {
                let height = max(eyeWidth * 0.42, eyeHeight * pose.eyeOpen * pose.blink)
                eye.opacity = 1 - pose.smile
                let shape = Path(roundedRect: CGRect(x: -eyeWidth / 2, y: -height / 2, width: eyeWidth, height: height),
                                 cornerRadius: min(eyeWidth, height) / 2)
                if plain, !light {
                    eye.fill(shape, with: .linearGradient(Gradient(stops: [
                        .init(color: DarvisCharacterPalette.white.color(), location: 0),
                        .init(color: DarvisCharacterPalette.softEyeMid.color(), location: 0.7),
                        .init(color: DarvisCharacterPalette.softEyeLow.color(), location: 1)]),
                        startPoint: CGPoint(x: 0, y: -height / 2), endPoint: CGPoint(x: 0, y: height / 2)))
                    var shade = eye
                    shade.clip(to: shape)
                    shade.fill(shape, with: .linearGradient(Gradient(colors: [DarvisCharacterPalette.softEyeShade.color(0),
                                                                             DarvisCharacterPalette.softEyeShade.color(0.35)]),
                                                           startPoint: CGPoint(x: 0, y: height / 2 - min(height * 0.35, eyeWidth * 0.5)),
                                                           endPoint: CGPoint(x: 0, y: height / 2)))
                } else {
                    eye.fill(shape, with: .color(ink))
                }
            }
            if pose.smile > 0.02 {
                var arc = Path()
                arc.addArc(center: CGPoint(x: 0, y: r * 0.08), radius: eyeWidth * 0.72,
                           startAngle: .radians(.pi * 1.1), endAngle: .radians(.pi * 1.9), clockwise: false)
                eye.opacity = pose.smile
                eye.stroke(arc, with: .color(ink), style: StrokeStyle(lineWidth: eyeWidth * 0.5, lineCap: .round))
            }
        }
    }

    private func drawBadge(in context: GraphicsContext, radius r: Double) {
        let size = r * 0.34 * pose.badge
        guard size > 0.3 else { return }
        var badge = context
        badge.translateBy(x: -r * 0.7, y: -r * 0.7)
        badge.fill(circle(size + max(0.5, r * 0.05)), with: .color(DarvisCharacterPalette.ink.color()))
        badge.fill(circle(size), with: .color(pose.badgeState.light.color()))
        guard size > 2 else { return }
        let mark = DarvisCharacterPalette.ink.color()
        let style = StrokeStyle(lineWidth: size * 0.24, lineCap: .round, lineJoin: .round)
        var path = Path()
        switch pose.badgeState {
        case .thinking:
            for index in -1...1 {
                var dot = badge
                dot.opacity = 0.45 + 0.55 * max(0, sin(time * 5 - Double(index + 1) * 0.9))
                dot.fill(circle(size * 0.15, at: CGPoint(x: Double(index) * size * 0.46, y: 0)), with: .color(mark))
            }
        case .needsYou:
            path.move(to: CGPoint(x: 0, y: -size * 0.5)); path.addLine(to: CGPoint(x: 0, y: size * 0.08))
            badge.fill(circle(size * 0.13, at: CGPoint(x: 0, y: size * 0.48)), with: .color(mark))
        case .error:
            path.move(to: CGPoint(x: -size * 0.36, y: -size * 0.36)); path.addLine(to: CGPoint(x: size * 0.36, y: size * 0.36))
            path.move(to: CGPoint(x: size * 0.36, y: -size * 0.36)); path.addLine(to: CGPoint(x: -size * 0.36, y: size * 0.36))
        case .done:
            path.move(to: CGPoint(x: -size * 0.45, y: 0)); path.addLine(to: CGPoint(x: -size * 0.1, y: size * 0.36))
            path.addLine(to: CGPoint(x: size * 0.48, y: -size * 0.34))
        case .idle, .listening, .speaking: break
        }
        badge.stroke(path, with: .color(mark), style: style)
    }

    private func circle(_ radius: Double, at center: CGPoint = .zero) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}

extension DarvisCharacterPalette {
    static let softEyeMid = DarvisRGB(red: 233 / 255, green: 232 / 255, blue: 244 / 255)
    static let softEyeLow = DarvisRGB(red: 207 / 255, green: 208 / 255, blue: 222 / 255)
    static let softEyeShade = DarvisRGB(red: 120 / 255, green: 124 / 255, blue: 150 / 255)
}

extension DarvisRGB {
    package func color(_ opacity: Double = 1) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: min(1, max(0, opacity)))
    }

    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

package struct DarvisPointGeometry {
    package static let reach = 1.42
    let angle: Double
    let amount: Double

    init(angle: Double, amount: Double) { self.angle = angle; self.amount = min(1, max(0, amount)) }

    private static let phi = 0.3 * Double.pi
    private static let kappa = 4.0 / 3.0 * tan(phi / 4)
    private static let beta = 29.0 * Double.pi / 180
    private static let h = 0.22

    private func map(_ u: Double, _ v: Double, _ r: Double) -> CGPoint {
        CGPoint(x: (u * cos(angle) - v * sin(angle)) * r, y: (u * sin(angle) + v * cos(angle)) * r)
    }

    private var front: (tip: (Double, Double), p: (Double, Double), q: (Double, Double), shoulder: (Double, Double)) {
        let a = amount, c = cos(Self.phi), s = sin(Self.phi)
        let q = (1 - a) * Self.kappa + 0.30 * a
        return ((1 + 0.42 * a, 0), (1 + 0.20 * a, (1 - a) * Self.kappa + a * Self.h * tan(Self.beta)),
                (c + q * s, s - q * c), (c, s))
    }

    package func body(radius r: Double) -> Path {
        let f = front
        var path = Path()
        path.move(to: map(f.tip.0, f.tip.1, r))
        path.addCurve(to: map(f.shoulder.0, f.shoulder.1, r), control1: map(f.p.0, f.p.1, r), control2: map(f.q.0, f.q.1, r))
        let delta = (2 * Double.pi - 2 * Self.phi) / 4, k = 4.0 / 3.0 * tan(delta / 4)
        for j in 0..<4 {
            let b = Self.phi + Double(j) * delta, e = b + delta
            path.addCurve(to: map(cos(e), sin(e), r), control1: map(cos(b) - k * sin(b), sin(b) + k * cos(b), r),
                          control2: map(cos(e) + k * sin(e), sin(e) - k * cos(e), r))
        }
        path.addCurve(to: map(f.tip.0, f.tip.1, r), control1: map(f.q.0, -f.q.1, r), control2: map(f.p.0, -f.p.1, r))
        path.closeSubpath()
        return path
    }

    package func front(radius r: Double) -> Path {
        let f = front
        var path = Path()
        path.move(to: map(f.tip.0, f.tip.1, r))
        path.addCurve(to: map(f.shoulder.0, f.shoulder.1, r), control1: map(f.p.0, f.p.1, r), control2: map(f.q.0, f.q.1, r))
        path.move(to: map(f.shoulder.0, -f.shoulder.1, r))
        path.addCurve(to: map(f.tip.0, f.tip.1, r), control1: map(f.q.0, -f.q.1, r), control2: map(f.p.0, -f.p.1, r))
        return path
    }
}

private struct DarvisCharacterFloorKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    package var darvisCharacterFloor: Bool {
        get { self[DarvisCharacterFloorKey.self] }
        set { self[DarvisCharacterFloorKey.self] = newValue }
    }
}

private struct DarvisCharacterPlainKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    package var darvisCharacterPlain: Bool {
        get { self[DarvisCharacterPlainKey.self] }
        set { self[DarvisCharacterPlainKey.self] = newValue }
    }
}

private struct DarvisCharacterPaintedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    package var darvisCharacterPainted: Bool {
        get { self[DarvisCharacterPaintedKey.self] }
        set { self[DarvisCharacterPaintedKey.self] = newValue }
    }
}
