#if os(macOS)
import SwiftUI
import AppKit
import QuartzCore
import CoreImage

package struct CallDriftBackground: NSViewRepresentable {
    let image: CGImage
    let animates: Bool

    package init(image: CGImage, animates: Bool) { self.image = image; self.animates = animates }

    package func makeNSView(context: Context) -> DriftView { DriftView(image: image) }

    package func updateNSView(_ view: DriftView, context: Context) { view.setAnimates(animates) }

    package final class DriftView: NSView {
        private let sky = CALayer()
        private let bright = CALayer()
        private let dim = CALayer()
        private let stars = CALayer()
        private var animates = false
        private var occlusion: NSObjectProtocol?

        init(image: CGImage) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.backgroundColor = NSColor(CallPalette.space).cgColor
            bright.contents = image
            bright.contentsGravity = .resizeAspectFill
            dim.contents = CallDriftBackground.darkened(image) ?? image
            dim.contentsGravity = .resizeAspectFill
            sky.addSublayer(bright); sky.addSublayer(dim)
            stars.contents = CallDriftBackground.starField()
            stars.contentsGravity = .resize
            stars.opacity = 0.9
            for sublayer in [sky, stars] { layer?.addSublayer(sublayer) }
        }

        package required init?(coder: NSCoder) { nil }

        package override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let b = bounds
            sky.frame = b.insetBy(dx: -b.width * 0.16, dy: -b.height * 0.16)
            bright.frame = sky.bounds; dim.frame = sky.bounds
            stars.frame = b.insetBy(dx: -b.width * 0.14, dy: -b.height * 0.14)
            CATransaction.commit()
            if animates { start() }
        }

        func setAnimates(_ on: Bool) {
            guard on != animates else { return }
            animates = on
            if on { start() } else { stop() }
        }

        package override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
            occlusion = nil
            guard let window else { return }
            layer?.speed = 1
            if animates { start() }
        }

        private func start() {
            guard sky.animation(forKey: "pan") == nil, bounds.width > 0 else { return }
            let w = bounds.width, h = bounds.height
            func transform(dx: CGFloat, dy: CGFloat, scale: CGFloat, degrees: CGFloat) -> CATransform3D {
                var t = CATransform3DMakeTranslation(dx, dy, 0)
                t = CATransform3DScale(t, scale, scale, 1)
                return CATransform3DRotate(t, degrees * .pi / 180, 0, 0, 1)
            }
            let calm = transform(dx: -0.04 * w, dy: 0.02 * h, scale: 1.12, degrees: -0.8)
            let galaxy = transform(dx: 0.08 * w, dy: -0.07 * h, scale: 1.03, degrees: 1.4)
            let times: [NSNumber] = [0, 0.38, 0.55, 0.9, 1]
            let ease = CAMediaTimingFunction(name: .easeInEaseOut)
            let pan = CAKeyframeAnimation(keyPath: "transform")
            pan.values = [calm, galaxy, galaxy, calm, calm].map { NSValue(caTransform3D: $0) }
            pan.keyTimes = times
            pan.timingFunctions = [ease, ease, ease, ease]
            pan.duration = 36; pan.repeatCount = .infinity
            sky.add(pan, forKey: "pan")
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 0, 0, 1, 1]
            fade.keyTimes = times
            fade.timingFunctions = [ease, ease, ease, ease]
            fade.duration = 36; fade.repeatCount = .infinity
            dim.add(fade, forKey: "fade")

            let drift = CABasicAnimation(keyPath: "transform.translation")
            drift.fromValue = NSValue(size: .zero)
            drift.toValue = NSValue(size: CGSize(width: -0.08 * w, height: -0.02 * h))
            drift.duration = 40; drift.autoreverses = true; drift.repeatCount = .infinity
            stars.add(drift, forKey: "drift")
            let twinkle = CABasicAnimation(keyPath: "opacity")
            twinkle.fromValue = 0.9; twinkle.toValue = 0.6
            twinkle.duration = 3.5; twinkle.autoreverses = true; twinkle.repeatCount = .infinity
            twinkle.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            stars.add(twinkle, forKey: "twinkle")
        }

        private func stop() {
            for sublayer in [sky, dim, stars] { sublayer.removeAllAnimations() }
        }

        deinit { if let occlusion { NotificationCenter.default.removeObserver(occlusion) } }
    }

    package static func darkened(_ image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIColorControls") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(0.5, forKey: kCIInputSaturationKey)
        filter.setValue(1.05, forKey: kCIInputContrastKey)
        filter.setValue(0.0, forKey: kCIInputBrightnessKey)
        guard let colored = filter.outputImage else { return nil }
        let dim = colored.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.55, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.55, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.55, w: 0)])
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(dim, from: input.extent)
    }

    package static func starField(width: Int = 1200, height: Int = 900) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var seed: UInt64 = 0x53_54_41_52
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        for _ in 0..<70 {
            let x = next() * Double(width), y = Double(height) * (0.78 + 0.22 * next())
            let radius = 0.8 + 0.9 * next()
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.55 + 0.45 * next())) // design-ok:
            context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        return context.makeImage()
    }
}
#endif
