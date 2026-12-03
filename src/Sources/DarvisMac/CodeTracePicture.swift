import AppKit
import DarvisCore
import DarvisUI

enum CodeTracePicture {
    static func save(_ image: CGImage, crop: CGRect, base: URL) throws -> PointingAttachment {
        guard let part = image.cropping(to: crop),
              let data = NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:]) else {
            throw DarvisError.unsupported(CodeTrace.noPicture)
        }
        _ = PointingStore.prune(base: base)
        return try PointingFolder(base: base).save(data, number: 1, kind: .stroke, seconds: nil, rect: crop)
    }
}

extension CallWindowController {
    func startCodeTrace(_ words: String, mark: CanvasMark) {
        guard let model, let task = UUID(uuidString: String(mark.nodeID.dropFirst("app-".count))) else { return }
        recap?.add(.user, words)
        guard let image = state.appShots[task]?.image, let box = mark.box, let node = state.canvasPen.nodes[mark.nodeID]?.frame,
              let crop = CodeTrace.crop(mark: box, node: node, bar: CallCanvasAppFrame.bar,
                                        imageSize: CGSize(width: image.width, height: image.height)),
              let base = RedlineController.shared.pointingBase else {
            sayLine(CodeTrace.noPicture)
            return
        }
        let picture: PointingAttachment
        do { picture = try CodeTracePicture.save(image, crop: crop, base: base) } catch {
            sayLine(error.localizedDescription)
            return
        }
        let request = CodeTraceRequest(app: task, words: words, picture: picture, requestID: UUID(), url: state.appPreviewsSeen[task],
                                       brief: boardBlock())
        Task { [weak self] in
            do {
                _ = try await model.startCodeTrace(request)
                self?.sayLine("코드를 찾아볼게요") // copy:voice
            } catch {
                self?.sayLine(error.localizedDescription)
            }
        }
    }
}
