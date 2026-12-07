import AppKit
import SwiftUI

@MainActor
final class ClickThroughHostingView<Root: View>: NSHostingView<Root> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
