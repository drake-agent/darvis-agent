#if os(macOS)
import CoreGraphics
import Foundation
import DarvisCore

package struct ScreenTextRefiner: Sendable {
    package var budget: TimeInterval
    package var reader: @Sendable (CGImage, TimeInterval) async -> String?
    package var ready: @Sendable () async -> Bool

    package init(budget: TimeInterval = 6,
                 reader: @escaping @Sendable (CGImage, TimeInterval) async -> String? = { await OpenOCRServer.shared.read($0, wait: 0.5, timeout: $1) },
                 ready: @escaping @Sendable () async -> Bool = {
                     guard OpenOCRServer.isInstalled else { return false }
                     if OpenOCRServer.listening() { return true }
                     await OpenOCRServer.shared.warm()
                     return false
                 }) {
        self.budget = budget; self.reader = reader; self.ready = ready
    }

    package static let warmOnly = ScreenTextRefiner(ready: {
        if OpenOCRServer.isInstalled, !OpenOCRServer.listening() { await OpenOCRServer.shared.warm() }
        return false
    })

    package func refine(_ lines: [ScreenTextLine], image: CGImage, bounds: CGRect) async -> [ScreenTextLine] {
        guard !lines.isEmpty, await ready() else { return lines }
        let deadline = Deadline(seconds: budget)
        var result = lines
        let scale = CGFloat(image.width) / max(bounds.width, 1)
        for block in Self.blocks(lines) {
            guard !deadline.expired else { break }
            let union = block.map { lines[$0].rect }.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -6, dy: -4)
            let pixels = CGRect(x: (union.minX - bounds.minX) * scale, y: (union.minY - bounds.minY) * scale,
                                width: union.width * scale, height: union.height * scale).integral
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard !pixels.isEmpty, let crop = image.cropping(to: pixels), let text = await reader(crop, max(1, deadline.remainingSeconds) + 2), !text.isEmpty else { continue }
            let refined = TextGrabText.refineLines(block.map { lines[$0].text }, with: text)
            for (index, line) in zip(block, refined) { result[index] = ScreenTextLine(text: line, rect: lines[index].rect) }
        }
        return result
    }

    package static func blocks(_ lines: [ScreenTextLine]) -> [[Int]] {
        var blocks: [[Int]] = []
        for (index, line) in lines.enumerated() {
            if let last = blocks.last?.last {
                let previous = lines[last].rect
                let sameColumn = abs(line.rect.minX - previous.minX) <= SystemComputerDriver.columnGap || line.rect.minY < previous.maxY + 1
                let gap = line.rect.minY - previous.maxY
                let height = max(previous.height, line.rect.height)
                if sameColumn, gap < height * 1.2, line.rect.minY > previous.minY - height, blocks[blocks.count - 1].count < 30 {
                    blocks[blocks.count - 1].append(index); continue
                }
            }
            blocks.append([index])
        }
        return blocks
    }
}
package actor ScreenTextImageCache {
    package static let shared = ScreenTextImageCache()
    private var image: CGImage?
    private var bounds = CGRect.zero
    private var taken: ContinuousClock.Instant?

    package func keep(_ image: CGImage, bounds: CGRect) { self.image = image; self.bounds = bounds; taken = ContinuousClock.now }
    package func recent() -> (CGImage, CGRect)? {
        guard let image, let taken, ContinuousClock.now - taken < .seconds(60) else { self.image = nil; return nil }
        return (image, bounds)
    }
}
#endif
