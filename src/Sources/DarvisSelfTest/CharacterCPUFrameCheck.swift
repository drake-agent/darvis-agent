import Foundation
import CoreGraphics
import DarvisUI

@MainActor
func characterCPUFrameCheck() throws {
    setbuf(stdout, nil)
    let padding = DarvisCharacterFace.padding
    for scale in [1.0, 2.0] {
        try require(DarvisCPUFrame.fits(CGSize(width: 40 * padding, height: 40 * padding), scale: scale), "(a) notch canvas fits at \(scale)x")
        try require(DarvisCPUFrame.fits(CGSize(width: 24 * padding, height: 24 * padding), scale: scale), "(a) folded canvas fits at \(scale)x")
        try require(!DarvisCPUFrame.fits(CGSize(width: 230 * padding, height: 230 * padding), scale: scale), "(a) call canvas stays on the GPU at \(scale)x")
    }
    try require(!DarvisCPUFrame.fits(.zero, scale: 2), "(a) an empty size is not drawn")

    let color = DarvisRGB(red: 0.36, green: 0.42, blue: 0.95)
    for diameter in [40.0, 24.0] {
        let size = CGSize(width: diameter * padding, height: diameter * padding)
        for scale in [1.0, 2.0] {
            for state in DarvisCharacterState.allCases {
                var pose = DarvisCharacterPose.resting(state)
                pose.hop = -0.08; pose.shake = 0.06; pose.followX = 0.8; pose.followY = -0.6
                let face = DarvisCharacterFace(pose: pose, time: 1.3, color: color, twinkle: false, miniDiameter: diameter)
                let label = "\(state) \(Int(diameter)) pt @\(Int(scale))x"
                let cpu = try unwrap(face.cpuFrame(size: size, scale: scale), "(b) \(label): CPU frame")
                let gpu = try unwrap(face.gpuFrame(size: size, scale: scale), "(b) \(label): GPU frame")
                try require(cpu.width == gpu.width && cpu.height == gpu.height, "(b) \(label): same pixel size (\(cpu.width)x\(cpu.height) vs \(gpu.width)x\(gpu.height))")
                let a = try rgba(cpu), b = try rgba(gpu)
                let opaque = stride(from: 3, to: a.count, by: 4).filter { a[$0] > 32 }.count
                try require(opaque > a.count / 4 / 10, "(b) \(label): CPU frame is not blank (\(opaque) px)")
                let diff = zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
                try require(diff < 6, "(b) \(label): CPU and GPU frames match (mean diff \(String(format: "%.2f", diff)) of 255)")
                try require(brightestQuadrant(a, width: cpu.width) == brightestQuadrant(b, width: gpu.width), "(b) \(label): same orientation")
                print("  \(label): mean diff \(String(format: "%.2f", diff))")
            }
        }
    }
    print("CHARACTER_CPU_FRAME_OK")
}

private func rgba(_ image: CGImage) throws -> [UInt8] {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    try require(drawn, "bitmap for \(width)x\(height)")
    return pixels
}

private func unwrap<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed("\(label): nil") }
    return value
}

private func brightestQuadrant(_ pixels: [UInt8], width: Int) -> Int {
    let height = pixels.count / 4 / max(width, 1)
    var sums = [Double](repeating: 0, count: 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            let quadrant = (y < height / 2 ? 0 : 2) + (x < width / 2 ? 0 : 1)
            sums[quadrant] += Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2])
        }
    }
    return sums.indices.max { sums[$0] < sums[$1] } ?? 0
}
