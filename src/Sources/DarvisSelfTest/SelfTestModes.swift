import Foundation

struct SelfTestMode {
    enum CI: String, CaseIterable {
        case laneB = "light-b"
        case pinsC = "pins-c"
        case laneD = "light-d"
        case laneE = "light-e"
        case traceIsolation = "trace-isolation"
    }
    let flag: String
    let ci: Set<CI>
    let run: @MainActor () async throws -> Void

    init(_ flag: String, ci: Set<CI>, run: @escaping @MainActor () async throws -> Void) {
        self.flag = flag
        self.ci = ci
        self.run = run
    }
}

extension SelfTest {
    @MainActor static func runFirstMode(slot: Int) async throws -> Bool {
        guard let mode = modeSlots[slot].first(where: { CommandLine.arguments.contains($0.flag) }) else { return false }
        try await mode.run()
        return true
    }

    @MainActor static func listModes() {
        for mode in modeSlots.joined() {
            let tags = SelfTestMode.CI.allCases.filter(mode.ci.contains).map(\.rawValue)
            print("\(mode.flag)\t\(tags.isEmpty ? "none" : tags.joined(separator: ","))")
        }
    }

    @MainActor static let modeSlots: [[SelfTestMode]] = [
        modeSlot00,
        modeSlot01,
        modeSlot02,
        modeSlot03,
        modeSlot04,
        modeSlot05,
        modeSlot06,
        modeSlot07,
        modeSlot08,
        modeSlot09,
        modeSlot10,
        modeSlot11,
        modeSlot12,
        modeSlot13,
        modeSlot14,
        modeSlot15,
        modeSlot16,
        modeSlot17,
        modeSlot18,
        modeSlot19,
        modeSlot20,
        modeSlot21,
        modeSlot22,
        modeSlot23,
        modeSlot24,
        modeSlot25,
        modeSlot26,
        modeSlot27,
        modeSlot28,
        modeSlot29,
        modeSlot30,
        modeSlot31,
        modeSlot32,
        modeSlot33,
        modeSlot34,
    ]
}
