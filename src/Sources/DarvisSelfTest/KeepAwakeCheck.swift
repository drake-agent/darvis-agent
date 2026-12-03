import Foundation
import DarvisCore
import DarvisUI

@MainActor
func keepAwakeCheck() async throws {
    func ok(_ value: Bool, _ detail: String) throws {
        if !value { print("FAIL: \(detail)"); fflush(stdout); throw CheckError.failed("keep-awake: \(detail)") }
    }
    let name = "Darvis keep-awake: agents running"

    let count = KeepAwake.activeCount(tasks: [.queued, .running, .cancelling, .awaitingInput, .awaitingApproval, .completed, .failed, .cancelled, .unknown])
    try ok(count == 3, "KA-1 activeCount is \(count), want 3")
    try ok(KeepAwake.assertionName == name, "KA-1 assertion name")
    try require(true, "KA-1 queued, running, cancelling tasks count; nothing else does")

    do {
        let rig = KeepAwakeRig()
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.fake.acquired == [name] && rig.controller.isHolding, "KA-2 first update acquires once")
        rig.controller.update(activeCount: 2, enabled: true)
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.fake.acquired.count == 1 && rig.fake.releases == 0, "KA-2 no second acquire (\(rig.fake.acquired.count)/\(rig.fake.releases))")
        try require(true, "KA-2 work starting acquires one named assertion and never stacks a second")
    }

    do {
        let rig = KeepAwakeRig()
        rig.controller.update(activeCount: 1, enabled: true)
        rig.controller.update(activeCount: 0, enabled: true)
        try ok(rig.fake.releases == 1 && !rig.controller.isHolding, "KA-3 released at 0")
        rig.controller.update(activeCount: 0, enabled: true)
        try ok(rig.fake.releases == 1, "KA-3 no second release")
        try require(true, "KA-3 work ending releases the assertion exactly once")
    }

    do {
        let rig = KeepAwakeRig()
        rig.controller.update(activeCount: 3, enabled: false)
        try ok(rig.fake.acquired.isEmpty && !rig.controller.isHolding, "KA-4 off never acquires")
        rig.controller.update(activeCount: 1, enabled: true)
        rig.controller.update(activeCount: 3, enabled: false)
        try ok(rig.fake.releases == 1 && !rig.controller.isHolding, "KA-4 off releases")
        try require(true, "KA-4 the setting off holds nothing and lets go of a held assertion")
    }

    do {
        let rig = KeepAwakeRig()
        rig.fake.succeeds = false
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(!rig.controller.isHolding, "KA-5 failed acquire is not holding")
        rig.fake.succeeds = true
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.fake.acquired.count == 2 && rig.controller.isHolding, "KA-5 retry acquires (\(rig.fake.acquired.count))")
        try require(true, "KA-5 a failed acquire is not counted as held and is retried")
    }

    do {
        let clt: [String: Any] = ["Display Name": "Command Line Tools for Xcode 27.2", "Display Version": "27.2",
                                  "Identifier": "Command Line Tools for Xcode 27.2"]
        let mac: [String: Any] = ["Display Name": "macOS\u{00A0}27.2", "Display Version": "27.2",
                                  "Identifier": "MSU_UPDATE_26B123_patch_27.2_minor", "MobileSoftwareUpdate": true]
        var macNumber = mac
        macNumber["MobileSoftwareUpdate"] = NSNumber(value: 1)
        try ok(KeepAwake.macOSUpdateName(["RecommendedUpdates": [clt, mac]]) == "macOS 27.2", "KA-6 Studio plist")
        try ok(KeepAwake.macOSUpdateName(["RecommendedUpdates": [clt, macNumber]]) == "macOS 27.2", "KA-6 NSNumber flag")
        try ok(KeepAwake.macOSUpdateName(["RecommendedUpdates": [clt]]) == nil, "KA-6 CLT only")
        try ok(KeepAwake.macOSUpdateName([:]) == nil, "KA-6 empty plist")
        try ok(KeepAwake.macOSUpdateName(nil) == nil, "KA-6 missing plist")
        try ok(KeepAwake.macOSUpdateName(["RecommendedUpdates": [["Identifier": "MSU_UPDATE_x"]]]) == "macOS", "KA-6 nameless item")
        try require(true, "KA-6 only a macOS item of RecommendedUpdates counts, its no-break space read as a space")
    }

    do {
        let both = RestartSignals(macOSUpdate: "macOS 27.2", fleetDrain: true)
        try ok(KeepAwake.warningLine(activeCount: 2, signals: both, poweringOff: true) == "Mac이 꺼지거나 재시작돼요 · 에이전트 작업 2개가 멈춰요", "KA-7 power-off")
        try ok(KeepAwake.warningLine(activeCount: 2, signals: both) == "이 Mac이 곧 재시작돼요 · 에이전트 작업 2개가 멈출 수 있어요", "KA-7 fleet drain")
        try ok(KeepAwake.warningLine(activeCount: 2, signals: RestartSignals(macOSUpdate: "macOS 27.2"))
               == "macOS 27.2 업데이트가 기다려요 · 설치하면 재시작돼 에이전트 작업 2개가 멈춰요", "KA-7 update")
        try ok(KeepAwake.warningLine(activeCount: 2, signals: RestartSignals()) == nil, "KA-7 no signal")
        try ok(KeepAwake.warningLine(activeCount: 0, signals: both, poweringOff: true) == nil, "KA-7 no work")
        try require(true, "KA-7 power-off beats fleet drain beats a pending update; no work, no line")
    }

    do {
        let rig = KeepAwakeRig()
        rig.update = "macOS 27.2"
        let t0 = rig.t
        rig.controller.update(activeCount: 0, enabled: true)
        try ok(rig.reads == 0 && rig.drainChecks == 0 && rig.warnings.isEmpty, "KA-8 idle reads nothing")
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.reads == 1 && rig.drainChecks == 1 && rig.warnings == ["macOS 27.2 업데이트가 기다려요 · 설치하면 재시작돼 에이전트 작업 1개가 멈춰요"],
               "KA-8 start reads once and warns (\(rig.reads)/\(rig.drainChecks)/\(rig.warnings))")
        rig.t = t0.addingTimeInterval(300)
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.reads == 1 && rig.drainChecks == 2 && rig.warnings.count == 1, "KA-8 t0+300 (\(rig.reads)/\(rig.drainChecks)/\(rig.warnings.count))")
        rig.t = t0.addingTimeInterval(600)
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.reads == 2 && rig.warnings.count == 1, "KA-8 t0+600 re-reads, same line not shown (\(rig.reads)/\(rig.warnings.count))")
        rig.controller.update(activeCount: 2, enabled: true)
        try ok(rig.reads == 2 && rig.warnings.count == 2 && rig.warnings.last?.contains("2개") == true,
               "KA-8 count change shows the new line without a read (\(rig.reads)/\(rig.warnings))")
        rig.t = t0.addingTimeInterval(1200)
        rig.controller.update(activeCount: 2, enabled: true)
        try ok(rig.reads == 3 && rig.warnings.count == 2, "KA-8 t0+1200 (\(rig.reads)/\(rig.warnings.count))")
        rig.t = t0.addingTimeInterval(4200)
        rig.controller.update(activeCount: 2, enabled: true)
        try ok(rig.reads == 4 && rig.warnings.count == 3, "KA-8 t0+4200 repeats after an hour (\(rig.reads)/\(rig.warnings.count))")
        try require(true, "KA-8 the plist is read at start and every 600 s, the drain marker every tick, a line repeats after 3600 s")
    }

    do {
        let rig = KeepAwakeRig()
        let t0 = rig.t
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.warnings.isEmpty, "KA-8b no signal, no warning")
        rig.drain = true
        rig.t = t0.addingTimeInterval(15)
        rig.controller.update(activeCount: 1, enabled: true)
        try ok(rig.warnings == ["이 Mac이 곧 재시작돼요 · 에이전트 작업 1개가 멈출 수 있어요"], "KA-8b drain warns (\(rig.warnings))")
        let checks = rig.drainChecks
        rig.controller.update(activeCount: 0, enabled: true)
        try ok(rig.drainChecks == checks, "KA-8b idle stops checking the marker")
        try require(true, "KA-8b the fleet drain marker warns on the next 15 s tick")
    }

    do {
        let rig = KeepAwakeRig()
        rig.controller.powerOff(activeCount: 2)
        try ok(rig.warnings == ["Mac이 꺼지거나 재시작돼요 · 에이전트 작업 2개가 멈춰요"], "KA-9 power-off line (\(rig.warnings))")
        try ok(rig.fake.acquired.isEmpty && rig.fake.releases == 0, "KA-9 no assertion change")
        rig.controller.powerOff(activeCount: 0)
        try ok(rig.warnings.count == 1, "KA-9 no work, no line")
        try require(true, "KA-9 power-off shows its line at once and never acquires, releases or vetoes")
    }

    do {
        let model = DarvisViewModel(speech: KeepAwakeSpeechInput(), speechOutput: KeepAwakeSpeechOutput())
        model.restartWarningSeconds = 0.1
        model.showRestartWarning("x")
        try ok(model.restartWarning == "x", "KA-10 warning shown")
        try await Task.sleep(for: .milliseconds(300))
        try ok(model.restartWarning == nil, "KA-10 warning cleared")
        try require(true, "KA-10 the restart warning shows in the view model and clears after its seconds")
    }

    do {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let mac = root.appendingPathComponent("src/Sources/DarvisMac", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: mac, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        try ok(!files.isEmpty, "KA-11 DarvisMac sources found (run from the repo root)")
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for banned in ["applicationShouldTerminate(", ".terminateCancel", ".terminateLater"] {
                try ok(!text.contains(banned), "KA-11 \(file.lastPathComponent) contains \(banned)")
            }
        }
        let live = try String(contentsOf: mac.appendingPathComponent("KeepAwakeLive.swift"), encoding: .utf8)
        try ok(live.contains("kIOPMAssertionTypePreventUserIdleSystemSleep"), "KA-11 live uses the idle-sleep assertion")
        for banned in ["kIOPMAssertionTypePreventSystemSleep", "kIOPMAssertPreventSystemSleep", "caffeinate",
                       "createFile", "removeItem", ".write(to", "moveItem"] {
            try ok(!live.contains(banned), "KA-11 KeepAwakeLive.swift contains \(banned)")
        }
        try require(true, "KA-11 nothing vetoes a quit; the live adapter holds only idle-sleep and only reads")
    }

    print("DARVIS_KEEP_AWAKE_OK")
}

@MainActor private final class KeepAwakeRig {
    let fake = FakeKeepAwakeAssertion()
    var t = Date(timeIntervalSince1970: 1_000_000)
    var update: String?
    var drain = false
    var reads = 0
    var drainChecks = 0
    var warnings: [String] = []
    lazy var controller = KeepAwakeController(
        assertion: fake,
        readUpdate: { [unowned self] in self.reads += 1; return self.update },
        drainExists: { [unowned self] in self.drainChecks += 1; return self.drain },
        now: { [unowned self] in self.t },
        showWarning: { [unowned self] in self.warnings.append($0) })
}

private final class FakeKeepAwakeAssertion: PowerAssertion {
    var acquired: [String] = []
    var releases = 0
    var succeeds = true
    func acquire(name: String) -> Bool { acquired.append(name); return succeeds }
    func release() { releases += 1 }
}

@MainActor private final class KeepAwakeSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

@MainActor private final class KeepAwakeSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    func speak(_ text: String) -> Bool { true }
    func enqueue(_ text: String) -> Bool { true }
    func stop() { onSpeakingChange?(false) }
}
