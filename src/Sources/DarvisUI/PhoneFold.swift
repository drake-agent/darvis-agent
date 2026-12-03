#if os(iOS)
import SwiftUI
import UIKit

public enum PhoneFold: String, Sendable {
    case flat
    case closed
    case halfOpen
    case open

    static var simulatorOverride: PhoneFold? {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["DARVIS_FOLD"].flatMap(PhoneFold.init(rawValue:))
        #else
        nil
        #endif
    }
}

extension View {
    public func readsHinge(_ fold: Binding<PhoneFold>) -> some View {
        background(HingeReader(fold: fold).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

private struct HingeReader: UIViewRepresentable {
    @Binding var fold: PhoneFold

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        if let override = PhoneFold.simulatorOverride {
            DispatchQueue.main.async { fold = override }
            return view
        }
        if #available(iOS 27.1, *) {
            let binding = $fold
            view.addInteraction(UIHingeInteraction { _, update in
                let next = PhoneFold(update.hinge?.status)
                if binding.wrappedValue != next { binding.wrappedValue = next }
            })
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

@available(iOS 27.1, *)
private extension PhoneFold {
    init(_ status: UIHinge.Status?) {
        switch status {
        case .closed?: self = .closed
        case .partiallyOpen?: self = .halfOpen
        case .fullyOpen?: self = .open
        default: self = .flat
        }
    }
}
#endif
