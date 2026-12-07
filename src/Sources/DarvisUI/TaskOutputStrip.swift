#if os(macOS)
import SwiftUI
import AppKit
import AVFoundation
import ImageIO
import DarvisCore

@MainActor @Observable
package final class TaskOutputThumbnails {
    package static let shared = TaskOutputThumbnails()
    nonisolated static let pixels: CGFloat = 480
    private var images: [String: CGImage] = [:]
    private var durations: [String: Double] = [:]
    @ObservationIgnored private var started: Set<String> = []

    package func image(_ output: TaskOutput) -> CGImage? { images[output.location] }
    package func duration(_ output: TaskOutput) -> Double? { durations[output.location] }

    package func load(_ output: TaskOutput) async {
        guard output.hasPicture, started.insert(output.location).inserted else { return }
        let url = URL(fileURLWithPath: output.location)
        if output.kind == .video {
            let (image, seconds) = await Self.videoFrame(url)
            if let image { images[output.location] = image }
            if let seconds { durations[output.location] = seconds }
        } else if let image = await Self.picture(url) {
            images[output.location] = image
        }
    }

    nonisolated static func picture(_ url: URL) async -> CGImage? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: pixels]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
    }

    nonisolated static func videoFrame(_ url: URL) async -> (CGImage?, Double?) {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: pixels, height: pixels)
        var frame: CGImage?
        for seconds in [0.5, 0] where frame == nil {
            frame = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        }
        let length = (try? await asset.load(.duration))?.seconds
        return (frame, length.flatMap { $0.isFinite ? $0 : nil })
    }

    package static func open(_ output: TaskOutput) {
        if output.kind == .pr {
            if let url = URL(string: output.location) { NSWorkspace.shared.open(url) }
        } else if output.hasPicture {
            NSWorkspace.shared.open(URL(fileURLWithPath: output.location))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: output.location)])
        }
    }
}

package struct TaskOutputStrip: View {
    package static let slots = 4
    package static let chipLimit = 4
    var outputs: [TaskOutput]
    package init(outputs: [TaskOutput]) { self.outputs = outputs }

    package var body: some View {
        let split = TaskOutputs.split(outputs, shown: Self.slots)
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if !split.pictures.isEmpty {
                HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
                    ForEach(0..<Self.slots, id: \.self) { slot in
                        if slot < split.pictures.count {
                            let output = split.pictures[slot]
                            Button { TaskOutputThumbnails.open(output) } label: {
                                VStack(spacing: DarvisSpace.tight.value) {
                                    TaskOutputThumbnail(output: output, large: true)
                                    Text(verbatim: output.name)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.darvisPress)
                            .help(output.location)
                            .accessibilityLabel("\(output.kindWord) \(output.name) 열기")
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
            if !split.chips.isEmpty {
                ForEach(Array(stride(from: 0, to: split.chips.count, by: Self.chipLimit)), id: \.self) { start in
                    HStack(spacing: DarvisSpace.compact.value) {
                        ForEach(split.chips[start..<min(start + Self.chipLimit, split.chips.count)]) { output in TaskOutputChip(output: output) }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TaskOutputChip: View {
    var output: TaskOutput
    var body: some View {
        Button { TaskOutputThumbnails.open(output) } label: {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: output.kind == .pr ? "arrow.triangle.pull" : output.kind == .video ? "film" : output.hasPicture ? "photo" : "doc.text")
                    .font(.caption)
                Text(verbatim: output.name).font(.caption).lineLimit(1).truncationMode(.middle)
                Text(verbatim: output.kindWord).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value))
        .help(output.location)
        .accessibilityLabel("\(output.kindWord) \(output.name) 열기")
    }
}

package struct TaskOutputThumbnail: View {
    var output: TaskOutput
    var large: Bool
    package init(output: TaskOutput, large: Bool) { self.output = output; self.large = large }

    package var body: some View {
        let thumbnails = TaskOutputThumbnails.shared
        let shape = RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
        Color.primary.opacity(0.08)
            .aspectRatio(4 / 3, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                if let image = thumbnails.image(output) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                }
            }
            .overlay {
                if output.kind == .video {
                    Image(systemName: "play.fill")
                        .font(large ? .body : .caption)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if large, output.kind == .video, let seconds = thumbnails.duration(output) {
                    Text(verbatim: TaskOutputs.duration(seconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)
                        .darvisPadding(.horizontal, .tight)
                        .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(.black.opacity(0.6)))
                        .darvisPadding(.tight)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 1))
            .task(id: output.location) { await thumbnails.load(output) }
    }
}
#endif
