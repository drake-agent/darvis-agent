import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
enum DictationTyper {
    private static let queue = DictationQueue()

    static func install(model: DarvisViewModel, computer: ComputerControl) {
        model.onDictation = { [weak model] text in
            guard let model else { return }
            delivery(model: model, computer: computer).enqueue(text, on: queue)
        }
    }

    private static func delivery(model: DarvisViewModel, computer: ComputerControl) -> DictationDelivery {
        DictationDelivery(
            frontApp: {
                NSWorkspace.shared.frontmostApplication.map {
                    DictationFrontApp(processID: $0.processIdentifier, bundleID: $0.bundleIdentifier)
                }
            },
            ownProcessID: ProcessInfo.processInfo.processIdentifier,
            rules: { DictationStyles.load() },
            styler: OnDeviceDictationStyler(),
            type: { text, target in
                await computer.typeDictation(text, into: target) {
                    await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
                }
            },
            toDraft: { [weak model] text in
                guard let model else { return }
                model.draft = model.draft.isEmpty ? text : model.draft + " " + text
            },
            copy: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            report: { [weak model] message in model?.errorMessage = message })
    }
}
