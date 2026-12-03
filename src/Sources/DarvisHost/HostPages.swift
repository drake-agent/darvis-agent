import Foundation
import DarvisCore

public enum HostPages {
    static let unknownMessage = "이 페이지를 Mac에서 찾지 못했어요."
    private static let lock = NSLock()
    nonisolated(unsafe) private static var store: LivePageStore?

    public static var bound: LivePageStore? { lock.withLock { store } }

    public static func bind(_ next: LivePageStore?) {
        lock.withLock { store = DarvisProfile.isGuest ? nil : next }
    }

    static func list() throws -> HostReply {
        guard let store = bound else { throw DarvisError.unsupported(RemoteClient.pagesUnsupported) }
        return .pages(store.pages().sorted { $0.updated > $1.updated }.map { LivePageSummary(PhoneTaskFilter.livePage($0)) })
    }

    static func read(id: String) throws -> HostReply {
        guard let store = bound else { throw DarvisError.unsupported(RemoteClient.pagesUnsupported) }
        guard LivePage.validID(id), let page = store.page(id) else { throw DarvisError.unsupported(unknownMessage) }
        return .page(PhoneTaskFilter.livePage(page))
    }
}
