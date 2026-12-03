import SwiftUI
import AppKit
import DarvisUI

struct DarvisColorPad: View {
    @Binding var hex: String
    @State private var hue: Double = 0
    @State private var saturation: Double = 0
    @State private var brightness: Double = 0
    @State private var hexText = ""
    @FocusState private var hexFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            GeometryReader { geometry in
                let size = geometry.size
                ZStack {
                    Rectangle().fill(Color(hue: hue, saturation: 1, brightness: 1))
                    Rectangle().fill(LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing))
                    Rectangle().fill(LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom))
                    Circle().strokeBorder(.white, lineWidth: 2).background(Circle().strokeBorder(.black.opacity(0.4), lineWidth: 3))
                        .frame(width: 16, height: 16)
                        .position(x: saturation * size.width, y: (1 - brightness) * size.height)
                }
                .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.control.value))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    saturation = min(1, max(0, value.location.x / size.width))
                    brightness = min(1, max(0, 1 - value.location.y / size.height))
                    commit()
                })
            }
            .frame(height: 120)
            .accessibilityElement()
            .accessibilityLabel("채도와 밝기")
            .accessibilityValue("채도 \(Int(saturation * 100))퍼센트, 밝기 \(Int(brightness * 100))퍼센트")
            .accessibilityAdjustableAction { direction in
                brightness = min(1, max(0, brightness + (direction == .increment ? 0.05 : -0.05))); commit()
            }

            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 1 / 6).map { Color(hue: $0, saturation: 1, brightness: 1) },
                                                  startPoint: .leading, endPoint: .trailing))
                    Circle().fill(Color(hue: hue, saturation: 1, brightness: 1))
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        .frame(width: 16, height: 16)
                        .offset(x: hue * (width - 16))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    hue = min(1, max(0, (value.location.x - 8) / (width - 16)))
                    commit()
                })
            }
            .frame(height: 16)
            .accessibilityElement()
            .accessibilityLabel("색상")
            .accessibilityValue("\(Int(hue * 360))도")
            .accessibilityAdjustableAction { direction in
                hue = min(1, max(0, hue + (direction == .increment ? 1 / 36 : -1 / 36))); commit()
            }

            HStack(spacing: DarvisSpace.compact.value) {
                Circle().fill(DarvisCharacterColor.body(hex).color())
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.6), lineWidth: 0.5))
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                TextField("#RRGGBB", text: $hexText)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(width: 100)
                    .labelsHidden()
                    .focused($hexFocused)
                    .onSubmit(applyHex)
                    .onChange(of: hexFocused) { _, focused in if !focused { applyHex() } }
                    .accessibilityLabel("색 코드")
            }
        }
        .onAppear(perform: load)
        .onChange(of: hex) { _, _ in if !hexFocused { load() } }
    }

    private func load() {
        let rgb = DarvisCharacterColor.body(hex)
        let color = NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        if color.saturationComponent > 0.001 { hue = color.hueComponent }
        saturation = color.saturationComponent
        brightness = color.brightnessComponent
        hexText = "#" + rgb.hex.uppercased().replacingOccurrences(of: "#", with: "")
    }

    private func commit() {
        let color = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1).usingColorSpace(.sRGB)
        guard let color else { return }
        let rgb = DarvisRGB(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
        hex = rgb.hex
        hexText = "#" + rgb.hex.uppercased().replacingOccurrences(of: "#", with: "")
    }

    private func applyHex() {
        let cleaned = hexText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard let rgb = DarvisRGB(hex: cleaned) ?? DarvisRGB(hex: "#" + cleaned) else { load(); return }
        hex = rgb.hex
        load()
    }
}
