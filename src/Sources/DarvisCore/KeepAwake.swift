import Foundation

public protocol PowerAssertion: AnyObject {
    func acquire(name: String) -> Bool
    func release()
}

public enum KeepAwake {
    public static let enabledKey = "darvis.keepAwake.enabled"
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static var enabled: Bool { enabledSetting.value() }
    public static let assertionName = "Darvis keep-awake: agents running"
    public static let drainMarkerPath = ".alex247/quiet-reboot/DRAIN"

    public static func activeCount(tasks: [TaskStatus]) -> Int {
        tasks.filter { [.queued, .running, .cancelling].contains($0) }.count
    }

    public static func macOSUpdateName(_ plist: [String: Any]?) -> String? {
        guard let items = plist?["RecommendedUpdates"] as? [[String: Any]] else { return nil }
        let item = items.first { item in
            if let flag = item["MobileSoftwareUpdate"] as? NSNumber, flag.intValue == 1 { return true }
            if let flag = item["MobileSoftwareUpdate"] as? Bool, flag { return true }
            return (item["Identifier"] as? String)?.hasPrefix("MSU_UPDATE_") == true
        }
        guard let item else { return nil }
        let name = ((item["Display Name"] as? String) ?? "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "macOS" : name
    }

    public static func warningLine(activeCount: Int, signals: RestartSignals, poweringOff: Bool = false) -> String? {
        guard activeCount > 0 else { return nil }
        if poweringOff { return "Mac이 꺼지거나 재시작돼요 · 에이전트 작업 \(activeCount)개가 멈춰요" }
        if signals.fleetDrain { return "이 Mac이 곧 재시작돼요 · 에이전트 작업 \(activeCount)개가 멈출 수 있어요" }
        if let name = signals.macOSUpdate {
            return "\(name) 업데이트가 기다려요 · 설치하면 재시작돼 에이전트 작업 \(activeCount)개가 멈춰요"
        }
        return nil
    }
}

public struct RestartSignals: Equatable, Sendable {
    public var macOSUpdate: String?
    public var fleetDrain: Bool
    public init(macOSUpdate: String? = nil, fleetDrain: Bool = false) {
        self.macOSUpdate = macOSUpdate; self.fleetDrain = fleetDrain
    }
}

@MainActor
public final class KeepAwakeController {
    public static let updateRereadSeconds: TimeInterval = 600
    public static let warningRepeatSeconds: TimeInterval = 3600

    private let assertion: PowerAssertion
    private let readUpdate: () -> String?
    private let drainExists: () -> Bool
    private let now: () -> Date
    private let showWarning: (String) -> Void
    public private(set) var isHolding = false
    private var lastActiveCount = 0
    private var cachedUpdate: String?
    private var lastUpdateRead: Date?
    private var lastLine: String?
    private var lastShown: Date?

    public init(assertion: PowerAssertion, readUpdate: @escaping () -> String?, drainExists: @escaping () -> Bool,
                now: @escaping () -> Date = Date.init, showWarning: @escaping (String) -> Void) {
        self.assertion = assertion; self.readUpdate = readUpdate; self.drainExists = drainExists
        self.now = now; self.showWarning = showWarning
    }

    public func update(activeCount: Int, enabled: Bool) {
        if enabled && activeCount > 0 {
            if !isHolding { isHolding = assertion.acquire(name: KeepAwake.assertionName) }
        } else if isHolding {
            assertion.release()
            isHolding = false
        }
        defer { lastActiveCount = activeCount }
        guard activeCount > 0 else { return }
        let time = now()
        if lastActiveCount == 0 || lastUpdateRead.map({ time.timeIntervalSince($0) >= Self.updateRereadSeconds }) ?? true {
            cachedUpdate = readUpdate()
            lastUpdateRead = time
        }
        let signals = RestartSignals(macOSUpdate: cachedUpdate, fleetDrain: drainExists())
        guard let line = KeepAwake.warningLine(activeCount: activeCount, signals: signals) else { return }
        if line != lastLine || lastShown.map({ time.timeIntervalSince($0) >= Self.warningRepeatSeconds }) ?? true {
            lastLine = line
            lastShown = time
            showWarning(line)
        }
    }

    public func powerOff(activeCount: Int) {
        guard let line = KeepAwake.warningLine(activeCount: activeCount, signals: RestartSignals(), poweringOff: true) else { return }
        showWarning(line)
    }

    public func stop() {
        guard isHolding else { return }
        assertion.release()
        isHolding = false
    }
}
