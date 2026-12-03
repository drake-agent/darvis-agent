import SwiftUI

package struct CallFaceIcon: View {
    let diameter: CGFloat
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String
    package init(diameter: CGFloat) { self.diameter = diameter }
    package var body: some View {
        DarvisCharacterFace(pose: .resting(.idle), time: 0, color: DarvisCharacterColor.body(colorHex), twinkle: false)
            .frame(width: diameter * DarvisCharacterFace.padding, height: diameter * DarvisCharacterFace.padding)
            .frame(width: diameter + 4, height: diameter + 4)
            .accessibilityHidden(true)
    }
}
