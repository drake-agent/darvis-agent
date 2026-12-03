import Foundation
import AppKit
import DarvisCore

public protocol MissionBrowserActivating: Sendable {
    func activateBrowser() async throws
}

public enum MissionWindowShot {
    static let noWindow = "공개 웹 임무 · 창 없음"
    static let unmatched = "임무 창 찾기 실패"
    static let busy = "그림 찍는 중"
    static let sensitive = "로그인 화면 · 새 그림 없음"
    static let otherTab = "임무 탭 가려짐"
    static let minimized = "임무 창 내려감"
    static let split = "임무 탭 분할 화면 · 새 그림 없음"
    static let loading = "페이지 여는 중 · 새 그림 없음"
    static let restricted = "그림 못 찍는 페이지"
    static let changed = "찍는 중 창 바뀜 · 그림 버림"
    static let tooLarge = "그림 크기 초과"
    static let failed = "그림 찍기 실패"

    static func message(for code: String) -> String? {
        switch code {
        case "shot_sensitive": return sensitive
        case "shot_other_tab": return otherTab
        case "shot_minimized": return minimized
        case "shot_split": return split
        case "shot_loading": return loading
        case "shot_restricted": return restricted
        case "shot_changed": return changed
        case "shot_too_large": return tooLarge
        case "shot_failed": return failed
        default: return nil
        }
    }
}

public struct ChromeActivation: MissionBrowserActivating {
    static let chromeBundles: Set<String> = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"]

    public init() {}

    public func activateBrowser() async throws {
        let activated = await MainActor.run { () -> Bool in
            guard let app = NSWorkspace.shared.runningApplications.first(where: { Self.chromeBundles.contains($0.bundleIdentifier ?? "") }) else { return false }
            return app.activate()
        }
        guard activated else { throw DarvisError.unsupported(MissionWindowShot.unmatched) }
    }
}
