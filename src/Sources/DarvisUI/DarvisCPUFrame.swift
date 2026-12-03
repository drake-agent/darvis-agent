import SwiftUI

package enum DarvisCPUFrame {
    package static let maxPixels: CGFloat = 256

    package static func fits(_ size: CGSize, scale: CGFloat) -> Bool {
        size.width > 0 && size.height > 0 && max(size.width, size.height) * max(scale, 1) <= maxPixels
    }

    @MainActor
    package static func image(size: CGSize, scale: CGFloat,
                              _ draw: @escaping (GraphicsContext, CGSize) -> Void) -> CGImage? {
        let scale = max(scale, 1)
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bitmap.scaleBy(x: scale, y: scale)
        let renderer = ImageRenderer(content: Canvas { context, size in draw(context, size) }
            .frame(width: size.width, height: size.height))
        renderer.render(rasterizationScale: scale) { _, render in render(bitmap) }
        return bitmap.makeImage()
    }
}
