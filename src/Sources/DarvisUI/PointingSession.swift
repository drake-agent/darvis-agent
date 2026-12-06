import Foundation
import SwiftUI
import ImageIO
import DarvisCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor public protocol PointingSession: AnyObject {
    func release()
    func finish(transcript: String) async -> PointingOutcome
    func cancel()
}

public struct PointingOutcome: Sendable {
    public var text: String
    public var attachments: [PointingAttachment]
    public var notice: String?
    public var prLine: PRLineNote.Resolution?
    public init(text: String, attachments: [PointingAttachment], notice: String? = nil, prLine: PRLineNote.Resolution? = nil) {
        self.text = text; self.attachments = attachments; self.notice = notice; self.prLine = prLine
    }
}

@MainActor enum PointingPicture {
    private static var cache: [String: Image] = [:]

    static func image(_ path: String, maxPixels: Int = 1040) -> Image? {
        let key = "\(maxPixels):\(path)"
        if let cached = cache[key] { return cached }
        let url = URL(fileURLWithPath: path)
        let image: Image
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                image = Image(decorative: cg, scale: 1)
            } else {
                #if os(macOS)
                guard let picture = NSImage(contentsOfFile: path) else { return nil }
                image = Image(nsImage: picture)
                #else
                guard let picture = UIImage(contentsOfFile: path) else { return nil }
                image = Image(uiImage: picture)
                #endif
            }
        } else {
            return nil
        }
        if cache.count > 96 { cache.removeAll() }
        cache[key] = image
        return image
    }

    static func thumbnail(_ path: String) -> Image? {
        image(path, maxPixels: 160)
    }
}

package struct PointingThumbnails: View {
    let attachments: [PointingAttachment]
    var height: CGFloat = 22
    @Environment(\.colorScheme) private var scheme
    package init(attachments: [PointingAttachment], height: CGFloat = 22) { self.attachments = attachments; self.height = height }

    package var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            ForEach(attachments) { attachment in
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let image = PointingPicture.thumbnail(attachment.path) { image.resizable().scaledToFill() }
                        else { DarvisTheme.fieldFill }
                    }
                    .frame(width: height * 4 / 3, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).strokeBorder(DarvisTheme.fieldEdge, lineWidth: 0.5))
                    Text(verbatim: "\(attachment.number)")
                        .font(PointingChip.numberFont).foregroundStyle(DarvisTheme.onAccent(for: scheme))
                        .darvisPadding(.horizontal, .tight).background(DarvisTheme.accent(for: scheme), in: Capsule())
                        .offset(x: 3, y: 3)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("가리킨 곳 \(attachments.count)개")
    }
}

package struct MarkedText: View {
    let text: String
    let attachments: [PointingAttachment]
    package init(text: String, attachments: [PointingAttachment]) { self.text = text; self.attachments = attachments }

    package var body: some View {
        let parts = Self.parts(text)
        PointingFlow(spacing: DarvisSpace.tight.value, lineSpacing: 4) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .words(let words): Text(verbatim: words)
                case .marker(let number):
                    PointingChip(number: number, attachment: attachments.first { $0.number == number })
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    enum Part: Equatable { case words(String), marker(Int) }

    static func parts(_ text: String) -> [Part] {
        var parts: [Part] = [], cursor = text.startIndex
        func words(_ slice: Substring) { slice.split(whereSeparator: \.isWhitespace).forEach { parts.append(.words(String($0))) } }
        for marker in PointingMarkers.markers(in: text) {
            words(text[cursor..<marker.range.lowerBound])
            parts.append(.marker(marker.number))
            cursor = marker.range.upperBound
        }
        words(text[cursor...])
        return parts
    }
}

package struct PointingChip: View {
    #if os(macOS)
    static let numberFont = Font.callout.weight(.medium)
    #else
    static let numberFont = Font.caption2.weight(.medium)
    #endif
    let number: Int
    let attachment: PointingAttachment?
    @State private var showsPicture = false

    package var body: some View {
        Button { showsPicture = attachment != nil } label: {
            HStack(spacing: DarvisSpace.tight.value) {
                if let attachment, let image = PointingPicture.thumbnail(attachment.path) {
                    image.resizable().scaledToFill().frame(width: 18, height: 14)
                        .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
                } else {
                    Image(systemName: "photo").font(Self.numberFont)
                }
                Text(verbatim: "\(number)").font(Self.numberFont)
            }
            .foregroundStyle(.primary)
            .darvisPadding(.horizontal, .tight).darvisPadding(.vertical, .hairline)
            .background(DarvisTheme.fieldFill, in: Capsule())
            .overlay(Capsule().strokeBorder(DarvisTheme.fieldEdge, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("가리킨 곳 \(number)")
        .accessibilityHint(attachment == nil ? "" : "그림 보기")
        .popover(isPresented: $showsPicture) {
            if let attachment, let image = PointingPicture.image(attachment.path) {
                image.resizable().scaledToFit().frame(maxWidth: 520, maxHeight: 420).darvisPadding(.compact)
            }
        }
    }
}

struct PointingFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, origin) in arrange(width: bounds.width, subviews: subviews).origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += lineHeight + lineSpacing; lineHeight = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, CGSize(width: widest, height: y + lineHeight))
    }
}
