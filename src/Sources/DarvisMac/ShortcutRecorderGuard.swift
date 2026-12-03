import AppKit

@MainActor
final class ShortcutRecorderGuard {
    private weak var owner: NSWindow?
    private var ownerNumber: Int?
    private var observer: NSObjectProtocol?

    func begin(owner: NSWindow, onEnd: @escaping () -> Void) {
        end()
        self.owner = owner
        ownerNumber = owner.windowNumber
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: owner, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.observer != nil else { return }
                self.end()
                onEnd()
            }
        }
    }

    func accepts(_ event: NSEvent) -> Bool {
        guard let ownerNumber, owner != nil else { return false }
        return event.windowNumber == ownerNumber
    }

    func end() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        owner = nil
        ownerNumber = nil
    }
}
