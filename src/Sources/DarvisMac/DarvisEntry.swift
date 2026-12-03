import SwiftUI
import DarvisCore

@main enum DarvisEntry {
    @MainActor static func main() {
        CourierKeys.runSinkIfAsked()
        DarvisMacApp.main()
    }
}
