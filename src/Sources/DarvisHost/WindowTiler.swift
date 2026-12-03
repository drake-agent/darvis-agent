import Foundation
import CoreGraphics
import DarvisCore

@MainActor public protocol WindowAccessProviding: AnyObject {
    func isTrusted() -> Bool
    func openAccessibilitySettings()
    func windows() throws -> [TileWindow]
    func visibleWindowKeys() -> [TileWindowKey]
    func displays() -> [TileDisplay]
    func frontmostWindowID() -> Int?
    func setFrame(_ id: Int, _ frame: CGRect) throws -> CGRect
    func focus(_ id: Int) throws
}

@MainActor public final class WindowTiler {
    public static let shared = WindowTiler(provider: SystemWindowAccess())

    public static let permissionMissing = "창을 나란히 놓으려면 Darvis의 손쉬운 사용 권한이 필요해요. ‘손쉬운 사용 설정 열어줘’라고 하면 시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용을 열어 드리고, 켜는 대로 방금 요청을 다시 해 볼게요."
    public static let settingsOpenedNoGrant = "시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용을 열었어요. Darvis를 켠 뒤 다시 요청해 주세요."

    public let provider: any WindowAccessProviding
    public var grantWait: Duration
    public var pollInterval: Duration
    public var pendingLife: TimeInterval = 300
    public private(set) var row: [Int] = []
    public private(set) var pending: (command: WindowTilingCommand, at: Date, windows: [TileWindowKey])?

    public init(provider: any WindowAccessProviding, grantWait: Duration = .seconds(60), pollInterval: Duration = .milliseconds(500)) {
        self.provider = provider; self.grantWait = grantWait; self.pollInterval = pollInterval
    }

    public func perform(_ command: WindowTilingCommand, isCancelled: @escaping () -> Bool = { false }) async throws -> String {
        if command == .accessibilitySettings { return try await openSettingsAndRetry(isCancelled: isCancelled) }
        return try run(command, snapshot: nil, isCancelled: isCancelled)
    }

    private func run(_ command: WindowTilingCommand, snapshot: [TileWindowKey]?, isCancelled: () -> Bool) throws -> String {
        guard provider.isTrusted() else {
            pending = (command, Date(), snapshot ?? provider.visibleWindowKeys())
            throw DarvisError.unsupported(Self.permissionMissing)
        }
        pending = nil
        guard !isCancelled() else { throw CancellationError() }
        switch command {
        case .tile(let count): return try tile(count: count, snapshot: snapshot)
        case .next: return try move(step: 1, snapshot: snapshot)
        case .previous: return try move(step: -1, snapshot: snapshot)
        case .accessibilitySettings: throw DarvisError.invalidRequest
        }
    }

    private func openSettingsAndRetry(isCancelled: @escaping () -> Bool) async throws -> String {
        if provider.isTrusted() {
            guard let retry = takePending() else { return "Darvis는 이미 손쉬운 사용 권한이 있어요. 창 정리를 바로 요청할 수 있어요." }
            return try run(retry.command, snapshot: retry.windows, isCancelled: isCancelled)
        }
        provider.openAccessibilitySettings()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: grantWait)
        while clock.now < deadline {
            if isCancelled() || Task.isCancelled { throw CancellationError() }
            try await Task.sleep(for: pollInterval)
            if provider.isTrusted() {
                guard let retry = takePending() else { return "손쉬운 사용 권한이 켜졌어요. 이제 창을 나란히 놓을 수 있어요." }
                return "손쉬운 사용 권한이 켜졌어요. " + (try run(retry.command, snapshot: retry.windows, isCancelled: isCancelled))
            }
        }
        return Self.settingsOpenedNoGrant
    }

    private func takePending() -> (command: WindowTilingCommand, windows: [TileWindowKey])? {
        defer { pending = nil }
        guard let pending, Date().timeIntervalSince(pending.at) <= pendingLife else { return nil }
        return (pending.command, pending.windows)
    }

    private func chosenWindows(snapshot: [TileWindowKey]?) throws -> [TileWindow] {
        let windows = try provider.windows()
        guard let snapshot else { return windows }
        let matched = WindowRow.match(windows, to: snapshot)
        guard !matched.isEmpty else { throw DarvisError.unsupported("그사이 창이 바뀌어서 다시 요청해 주세요.") } // copy:prompt
        return matched
    }

    private func tile(count: Int?, snapshot: [TileWindowKey]?) throws -> String {
        let windows = try chosenWindows(snapshot: snapshot)
        if let count, windows.count < count {
            throw DarvisError.unsupported("화면에 보이는 창이 \(windows.count)개라서 \(count)개를 나란히 놓지 못했어요.") // copy:prompt
        }
        guard windows.count >= 2 || (count == nil && windows.count == 1) else {
            throw DarvisError.unsupported(windows.isEmpty ? "나란히 놓을 창이 화면에 없어요." : "나란히 놓을 창이 하나뿐이에요.") // copy:prompt
        }
        let displays = provider.displays()
        guard var plan = WindowRow.plan(windows: windows, displays: displays, count: count) else {
            throw DarvisError.unsupported("창을 놓을 화면을 찾지 못했어요.") // copy:prompt
        }
        if let count, plan.placements.count < count {
            throw DarvisError.unsupported("이 화면에는 창을 \(plan.placements.count)개까지 겹치지 않게 나란히 놓을 수 있어요. 개수를 줄여 다시 요청해 주세요.") // copy:prompt
        }
        let front = snapshot == nil ? (provider.frontmostWindowID() ?? windows.first?.id) : windows.first?.id
        let original = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
        var floors: [Int: CGFloat] = [:]
        var actual: [Int: CGRect] = [:]
        var moved: [Int] = []
        func rollBack() { for id in moved { if let frame = original[id] { _ = try? provider.setFrame(id, frame) } } }
        do {
            for attempt in 1...3 {
                actual = [:]
                for placement in plan.placements {
                    if !moved.contains(placement.windowID) { moved.append(placement.windowID) }
                    actual[placement.windowID] = try provider.setFrame(placement.windowID, placement.frame)
                }
                let wider = plan.placements.filter { (actual[$0.windowID]?.width ?? 0) > $0.frame.width + 1 }
                guard !wider.isEmpty, attempt < 3 else { break }
                for placement in wider { floors[placement.windowID] = actual[placement.windowID]?.width }
                guard let again = WindowRow.plan(windows: windows, displays: displays, count: count, minimumWidths: floors),
                      again != plan else { break }
                plan = again
            }
        } catch {
            rollBack()
            throw error
        }
        let placed = plan.order.compactMap { actual[$0] }
        let visible = plan.display.visibleFrame.insetBy(dx: -1, dy: -1)
        guard placed.count == plan.order.count, WindowRow.isDisjoint(placed), placed.allSatisfy({ visible.contains($0) }),
              count.map({ plan.placements.count >= $0 }) ?? true,
              plan.order.count >= min(2, plan.order.count + plan.skipped.count) else {
            rollBack()
            throw DarvisError.unsupported("일부 앱이 더 좁아지지 않아 창 \(count ?? (plan.order.count + plan.skipped.count))개를 겹치지 않게 놓을 수 없어요. 창은 원래 자리로 돌려 놓았어요. 개수를 줄여 다시 요청해 주세요.") // copy:prompt
        }
        for id in moved where !plan.order.contains(id) {
            if let frame = original[id] { _ = try? provider.setFrame(id, frame) }
        }
        row = plan.order
        if let front, row.contains(front) { try? provider.focus(front) }
        let names = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.title) })
        let titles = row.compactMap { names[$0] }.filter { !$0.isEmpty }
        var answer = "창 \(row.count)개를 한 줄로 나란히 놓았어요"
        answer += titles.count == row.count ? ": " + titles.joined(separator: " · ") + "." : "."
        if !plan.skipped.isEmpty { answer += " 자리가 모자라 \(plan.skipped.count)개는 뒤에 그대로 두었어요." }
        return answer + " ⌃⌘→ / ⌃⌘←로 옆 창으로 옮겨 가요."
    }

    private func move(step: Int, snapshot: [TileWindowKey]?) throws -> String {
        let windows = try provider.windows()
        let present = Set(windows.map(\.id))
        let tiled = row.filter(present.contains)
        let order = tiled.count >= 2 ? tiled : WindowRow.order(windows: windows, displays: provider.displays())
        let current = snapshot.flatMap { WindowRow.match(windows, to: $0).first?.id } ?? provider.frontmostWindowID()
        guard order.count >= 2, let target = WindowRow.neighbor(in: order, from: current, step: step) else {
            throw DarvisError.unsupported("옮겨 갈 다른 창이 없어요.") // copy:prompt
        }
        try provider.focus(target)
        let title = windows.first { $0.id == target }?.title ?? ""
        let position = (order.firstIndex(of: target) ?? 0) + 1
        return "\(step > 0 ? "다음" : "이전") 창\(title.isEmpty ? "" : " ‘\(title)’")으로 옮겼어요 (\(position)/\(order.count))."
    }
}
