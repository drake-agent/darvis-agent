import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
enum LivePagesSetup {
    private static var window: LivePagesWindowController?
    private static var observer: NSObjectProtocol?
    private static var ticker: Task<Void, Never>?

    static func start(directory: URL, guest: Bool) -> LivePageStore? {
        guard !guest, DarvisProfile.allowsEstate("live pages") else { HostPages.bind(nil); return nil }
        let memory = MachineRegistry.machine(for: .localModel).map { OneMemoryPages(sshHost: $0.sshHost) }
        let store = LivePageStore(directory: directory, memory: memory)
        HostPages.bind(store)
        window = LivePagesWindowController(service: store)
        store.onShow = { id in Task { @MainActor in show(id) } }
        observer = NotificationCenter.default.addObserver(forName: LivePages.showRequest, object: nil, queue: .main) { note in
            let id = note.object as? String
            MainActor.assumeIsolated { show(id) }
        }
        ticker = Task.detached { while !Task.isCancelled { await store.tick(); try? await Task.sleep(for: .seconds(60)) } }
        return store
    }

    static func pages() -> [LivePage] { window?.model.pages ?? [] }

    static func show(_ id: String?) {
        let call = CallWindowController.shared
        let parent = call.isOpen ? call.window : NSApp.windows.first { $0.isVisible && $0.title == AgentChatScreen.title }
        window?.show(pageID: id, over: parent)
    }
}
