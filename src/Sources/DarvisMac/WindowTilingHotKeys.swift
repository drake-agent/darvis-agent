import AppKit
import Carbon
import DarvisCore
import DarvisHost

@MainActor
final class WindowTilingHotKeys {
    static let shared = WindowTilingHotKeys()
    static let modifiers = UInt32(controlKey | cmdKey)
    static let keys: [(id: HotKeyRegistry.ID, keyCode: Int, command: WindowTilingCommand)] = [
        (.tileNext, kVK_RightArrow, .next), (.tilePrevious, kVK_LeftArrow, .previous), (.tile, kVK_DownArrow, .tile(count: nil))
    ]
    private var hotKeys: [EventHotKeyRef] = []
    private var routed = false
    private var awaitingGrant = false
    private var running = false
    var onNotice: (String) -> Void = { _ in }

    func install() -> Bool {
        guard hotKeys.isEmpty else { return true }
        if !routed {
            guard HotKeyRegistry.installHandler() else { return false }
            for key in Self.keys { HotKeyRegistry.route(key.id) { [weak self] in self?.press(key.command) } }
            routed = true
        }
        for key in Self.keys {
            var ref: EventHotKeyRef?
            if HotKeyRegistry.register(key.id, keyCode: UInt32(key.keyCode), modifiers: Self.modifiers, &ref) == noErr, let ref { hotKeys.append(ref) }
        }
        return !hotKeys.isEmpty
    }

    func press(_ command: WindowTilingCommand) {
        guard !running else { return }
        running = true
        Task { @MainActor in
            defer { running = false }
            do {
                let answer = try await WindowTiler.shared.perform(command)
                if case .tile = command { onNotice(answer) }
            } catch {
                let message = (error as? DarvisError)?.errorDescription ?? error.localizedDescription
                guard !WindowTiler.shared.provider.isTrusted() else { onNotice(message); return }
                onNotice("창 정리에는 손쉬운 사용 권한이 필요해요. 설정을 열었어요. 켜면 방금 누른 동작을 바로 해 드려요.")
                guard !awaitingGrant else { return }
                awaitingGrant = true
                defer { awaitingGrant = false }
                if let answer = try? await WindowTiler.shared.perform(.accessibilitySettings), case .tile = command { onNotice(answer) }
            }
        }
    }
}

@MainActor
final class WindowTilingSuggestions {
    static let shared = WindowTilingSuggestions()
    static let enabledKey = "darvis.windows.suggest"
    private var suggester = WindowTilingSuggester()
    private var observer: NSObjectProtocol?
    var onSuggest: (String) -> Void = { _ in }

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                     object: nil, queue: .main) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated { WindowTilingSuggestions.shared.activated(pid) }
        }
    }

    private func activated(_ pid: pid_t?) {
        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true,
              let pid, pid != ProcessInfo.processInfo.processIdentifier,
              NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular else { return }
        let recent = Set(suggester.recentKeys.compactMap { pid_t($0) } + [pid])
        let overlapping = !WindowRow.isDisjoint(Self.frontWindows(of: recent))
        if let count = suggester.note(String(pid), at: Date(), overlapping: overlapping) {
            onSuggest(WindowTilingSuggester.message(count: count))
        }
    }

    private static func frontWindows(of pids: Set<pid_t>) -> [CGRect] {
        let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var seen = Set<pid_t>()
        return listed.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pids.contains(pid), seen.insert(pid).inserted,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 80, frame.height >= 60 else { return nil }
            return frame
        }
    }
}
