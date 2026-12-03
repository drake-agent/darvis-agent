import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func dictationCheck() async throws {
    var failed: [String] = []
    func run(_ id: String, _ label: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            print("PASS \(id) \(label)")
        } catch {
            print("FAIL \(id) \(label): \(error)")
            failed.append(id)
        }
    }
    let choices: [ModelPreferences.Speech] = [.remote, .mac, .xai]

    await run("D1", "dictation lock starts only the on-device input, early start included") {
        for chosen in choices {
            let f = SwitchingFixture(chosen)
            f.input.lockOnDevice(false)
            f.input.startEarly()
            f.input.lockOnDevice(true)
            try require(!f.cloudEarlyLive, "\(chosen): early cloud capture dropped at the lock")
            try await f.input.start()
            f.input.stop()
            try require(f.mac.starts == 1, "\(chosen): on-device input started (\(f.mac.starts))")
            try require(f.cloudStarts == 0 && f.cloudStops == 0, "\(chosen): no cloud start or stop (\(f.cloudStarts), \(f.cloudStops))")
            f.input.lockOnDevice(false)
            try await f.input.start()
            try require(f.chosenStarts(chosen) == (chosen == .mac ? 2 : 1), "\(chosen): unlocked hold uses the Settings choice again")
        }
    }

    await run("D2", "view model: arm + dictation stays on device; a talk hold keeps the Settings choice") {
        for chosen in choices {
            let f = SwitchingFixture(chosen)
            let model = DarvisViewModel(speech: f.input, speechOutput: DictationCheckOutput())
            model.isConnected = true
            var typed: [String] = []
            model.onDictation = { typed.append($0) }
            model.armMicrophone()
            try require(f.chosenEarlyStarts(chosen) == 1, "\(chosen): arm starts the Settings input early")
            model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
            try await until("dictation capture") { model.isListening }
            model.endPushToTalk()
            try require(f.mac.starts == 1 && f.cloudStarts == 0 && f.cloudStops == 0 && !f.cloudEarlyLive,
                        "\(chosen): dictation on device only (mac \(f.mac.starts), cloud \(f.cloudStarts)/\(f.cloudStops))")
            f.mac.finish("내일 보자")   // copy:fixture
            try await until("dictation typed") { typed == ["내일 보자"] }   // copy:fixture
            model.armMicrophone()
            model.beginPushToTalk(pointing: nil, talkKey: true, dictate: false)
            try await until("talk capture") { model.isListening }
            try require(f.chosenStarts(chosen) == (chosen == .mac ? 2 : 1), "\(chosen): talk hold uses the Settings choice")
            model.stopListening()
        }
    }

    await run("D3", "on-device recognizer unavailable: error shown, nothing typed, no cloud fallback") {
        for chosen in [ModelPreferences.Speech.remote, .xai] {
            let f = SwitchingFixture(chosen)
            f.mac.failure = DictationCheckFailure.recognizerUnavailable
            let model = DarvisViewModel(speech: f.input, speechOutput: DictationCheckOutput())
            model.isConnected = true
            var typed: [String] = []
            model.onDictation = { typed.append($0) }
            model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
            try await until("error shown") { model.errorMessage != nil && !model.isBusy }
            model.endPushToTalk()
            try require(typed.isEmpty && f.cloudStarts == 0 && f.cloudEarlyStarts == 0, "\(chosen): nothing typed, no cloud input")
        }
    }

    await run("D4", "per-app profile from the seed; unlisted app typed unchanged with no model call") {
        let heard = "저는 지금 출발했어요"   // copy:fixture
        for (bundle, style) in [("com.kakao.KakaoTalkMac", DictationStyle.casual), ("com.apple.mail", .polite),
                                ("com.apple.Terminal", .terse), ("com.googlecode.iterm2", .terse)] {
            let h = DeliveryHarness(front: bundle)
            await h.delivery.deliver(heard)
            try require(h.styler.calls == [style], "\(bundle): styler asked for \(h.styler.calls)")
            try require(h.typed == ["[\(style.rawValue)] \(heard)"], "\(bundle): typed \(h.typed)")
        }
        let safari = DeliveryHarness(front: "com.apple.Safari")
        await safari.delivery.deliver(heard)
        try require(safari.styler.calls.isEmpty && safari.typed == [heard], "unlisted app: as heard, no model call")
    }

    await run("D5", "edited rules apply at the very next dictation; unreadable rules use the seed without overwrite") {
        let suite = "darvis.selftest.dictation.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("defaults suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        try require(DictationStyles.load(defaults) == .seed, "nothing saved: the seed")
        @MainActor func styleAtNextDictation(_ bundle: String) async -> [DictationStyle] {
            let h = DeliveryHarness(front: bundle, rules: { DictationStyles.load(defaults) })
            await h.delivery.deliver("확인했어")   // copy:fixture
            return h.styler.calls
        }
        var edited = DictationStyles.load(defaults)
        edited.setStyle(.polite, for: "com.kakao.KakaoTalkMac")
        edited.save(defaults)
        try require(await styleAtNextDictation("com.kakao.KakaoTalkMac") == [.polite], "change applies")
        edited.upsert(DictationStyleRule(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", style: .terse))
        edited.save(defaults)
        try require(await styleAtNextDictation("com.tinyspeck.slackmacgap") == [.terse], "add applies")
        edited.remove("com.apple.mail")
        edited.save(defaults)
        try require(await styleAtNextDictation("com.apple.mail").isEmpty, "delete applies: Mail typed as heard")
        edited.upsert(DictationStyleRule(bundleID: "com.kakao.KakaoTalkMac", name: "KakaoTalk", style: .terse))
        try require(edited.rules.filter { $0.id == "com.kakao.kakaotalkmac" }.count == 1, "one rule per bundle ID")
        let junk = Data("not json".utf8)
        defaults.set(junk, forKey: DictationStyles.storageKey)
        try require(DictationStyles.load(defaults) == .seed, "unreadable: the seed for this dictation")
        try require(defaults.data(forKey: DictationStyles.storageKey) == junk, "unreadable list not overwritten")
    }

    await run("D6", "fail-safe: the heard words are typed unchanged") {
        let heard = "src/main.swift 3번 줄 고쳐 주세요"   // copy:fixture
        let cases: [(String, DoubleStyler.Mode)] = [
            ("unavailable", .fail), ("error", .fail), ("timeout", .slow("[late]")), ("empty", .reply("   ")),
            ("runaway", .reply(String(repeating: "네 알겠습니다 ", count: 30))),   // copy:fixture
            ("lost path", .reply("메인 파일 3번 줄 고쳐")),   // copy:fixture
            ("lost number", .reply("src/main.swift 세 번째 줄 고쳐")),   // copy:fixture
        ]
        for (label, mode) in cases {
            let h = DeliveryHarness(front: "com.apple.Terminal", mode: mode, limit: .milliseconds(80))
            await h.delivery.deliver(heard)
            try await Task.sleep(for: .milliseconds(150))
            try require(h.typed == [heard], "\(label): typed \(h.typed)")
        }
        let shell = "cd .. 하고 python3 ./script.py -v 실행해 주세요"   // copy:fixture
        for reply in ["cd 하고 python3 ./script.py -v 실행해", "cd .. 하고 python3 script.py -v 실행해", "cd .. 하고 python3 ./script.py 실행해"] {   // copy:fixture
            let h = DeliveryHarness(front: "com.apple.Terminal", mode: .reply(reply))
            await h.delivery.deliver(shell)
            try require(h.typed == [shell], "shell token lost (\(reply)): typed \(h.typed)")
        }
        let kept = DeliveryHarness(front: "com.apple.Terminal", mode: .reply("\"src/main.swift 3번 줄 고쳐\""))   // copy:fixture
        await kept.delivery.deliver(heard)
        try require(kept.typed == ["src/main.swift 3번 줄 고쳐"], "a good restyle is typed, quotes dropped: \(kept.typed)")   // copy:fixture
    }

    await run("D7", "guards: password skipped, Darvis draft unchanged, no field → clipboard, app switch → clipboard") {
        let password = DeliveryHarness(front: "com.apple.mail", result: .passwordField)
        await password.delivery.deliver("비밀 문장")   // copy:fixture
        try require(password.reports == [DictationDelivery.passwordMessage] && password.copied.isEmpty, "password field skipped")
        let own = DeliveryHarness(front: "app.darvis", pid: DeliveryHarness.ownPID)
        await own.delivery.deliver("저는 좋아요")   // copy:fixture
        try require(own.drafts == ["저는 좋아요"] && own.styler.calls.isEmpty && own.typed.isEmpty, "Darvis: draft as heard")   // copy:fixture
        let noField = DeliveryHarness(front: "com.apple.Safari", result: .noField)
        await noField.delivery.deliver("메모")   // copy:fixture
        try require(noField.copied == ["메모"] && noField.reports == [DictationDelivery.clipboardMessage], "no field: clipboard")   // copy:fixture
        let switched = DeliveryHarness(front: "com.kakao.KakaoTalkMac")
        switched.styler.onCall = { switched.front = DictationFrontApp(processID: 999, bundleID: "com.apple.mail") }
        await switched.delivery.deliver("곧 갈게요")   // copy:fixture
        try require(switched.typed.isEmpty && switched.copied.count == 1 && switched.reports == [DictationDelivery.clipboardMessage],
                    "app switched mid-rewrite: nothing typed, clipboard")
    }

    await run("D8", "two quick dictations are typed in the order they were heard") {
        let h = DeliveryHarness(front: "com.kakao.KakaoTalkMac", mode: .perText(["첫 문장": 300, "다음 문장": 10]))   // copy:fixture
        let queue = DictationQueue()
        h.delivery.enqueue("첫 문장", on: queue)   // copy:fixture
        try await Task.sleep(for: .milliseconds(30))
        h.delivery.enqueue("다음 문장", on: queue)   // copy:fixture
        try await until("both typed") { h.typed.count == 2 }
        try require(h.typed == ["[casual] 첫 문장", "[casual] 다음 문장"], "order kept: \(h.typed)")   // copy:fixture
    }

    await run("D9", "a queued dictation keeps its app: switched away → clipboard, never the new app's style (also after a wait for the screen); Darvis → draft") {
        let h = DeliveryHarness(front: "com.kakao.KakaoTalkMac", mode: .perText(["첫 문장": 300, "다음 문장": 10]))   // copy:fixture
        h.onTyped = { h.front = DictationFrontApp(processID: 999, bundleID: "com.apple.mail") }
        let queue = DictationQueue()
        h.delivery.enqueue("첫 문장", on: queue)   // copy:fixture
        try await Task.sleep(for: .milliseconds(30))
        h.delivery.enqueue("다음 문장", on: queue)   // copy:fixture
        try await until("second delivered") { h.copied.count + h.typed.count == 2 }
        try require(h.typed == ["[casual] 첫 문장"], "only the first is typed, in KakaoTalk: \(h.typed)")   // copy:fixture
        try require(h.copied == ["[casual] 다음 문장"] && h.reports == [DictationDelivery.clipboardMessage],   // copy:fixture
                    "the second goes to the clipboard in KakaoTalk's style: \(h.copied)")
        try require(h.styler.calls == [.casual, .casual], "never restyled for Mail: \(h.styler.calls)")

        let back = DeliveryHarness(front: "com.kakao.KakaoTalkMac", mode: .perText(["첫 문장": 300]))   // copy:fixture
        let kakao = back.front
        let backQueue = DictationQueue()
        back.delivery.enqueue("첫 문장", on: backQueue)   // copy:fixture
        try await Task.sleep(for: .milliseconds(30))
        back.front = DictationFrontApp(processID: DeliveryHarness.ownPID, bundleID: "app.darvis")
        back.delivery.enqueue("메모 하나", on: backQueue)   // copy:fixture
        back.front = kakao
        try await until("note delivered") { back.typed.count + back.drafts.count + back.copied.count == 2 }
        try require(back.typed == ["[casual] 첫 문장"] && back.drafts == ["메모 하나"] && back.copied.isEmpty,   // copy:fixture
                    "a Darvis target stays a draft: typed \(back.typed), drafts \(back.drafts)")
        try require(back.styler.calls == [.casual], "the note is never restyled: \(back.styler.calls)")

        let driver = LeaseRecordingDriver()
        let control = SelfTest.leaseControl(driver, waitLimit: .seconds(2))
        let holder = SelfTest.leaseOwner("A")
        _ = await SelfTest.leaseRun(control, holder, .type("x"))
        let held = DeliveryHarness(front: "com.kakao.KakaoTalkMac")
        held.typer = { text, target in
            await control.typeDictation(text, into: target) { await MainActor.run { held.front?.processID } }
        }
        let waiting = Task { await held.delivery.deliver("곧 갈게요") }   // copy:fixture
        try await Task.sleep(for: .milliseconds(150))
        held.front = DictationFrontApp(processID: 999, bundleID: "com.apple.mail")
        control.screenLease.release(holder.id)
        await waiting.value
        let posted = await driver.events.map(\.tag)
        try require(posted == [holder.id], "only the other job's input was posted, nothing typed into Mail: \(posted)")
        try require(held.copied == ["[casual] 곧 갈게요"] && held.reports == [DictationDelivery.clipboardMessage],   // copy:fixture
                    "switched while waiting for the screen: clipboard in KakaoTalk's style: \(held.copied)")
    }

    if !failed.isEmpty { throw CheckError.failed("dictation: \(failed.joined(separator: " "))") }
    print("DICTATION_OK")
}

@MainActor private func until(_ label: String, _ predicate: () -> Bool) async throws {
    for _ in 0..<200 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("did not settle: \(label)")
}

private enum DictationCheckFailure: LocalizedError {
    case recognizerUnavailable
    var errorDescription: String? { "이 Mac 음성 인식 사용 불가" }   // copy:fixture
}

private final class DoubleStyler: DictationStyler, @unchecked Sendable {
    enum Mode { case echo, fail, slow(String), reply(String), perText([String: Int]) }
    let mode: Mode
    private(set) var asked: [DictationStyle] = []
    var onCall: (@MainActor () -> Void)?
    init(_ mode: Mode) { self.mode = mode }
    @MainActor var calls: [DictationStyle] { asked }

    func restyle(_ text: String, as style: DictationStyle) async throws -> String {
        await MainActor.run { asked.append(style); onCall?() }
        switch mode {
        case .echo: return "[\(style.rawValue)] \(text)"
        case .fail: throw DictationCheckFailure.recognizerUnavailable
        case .slow(let late): try? await Task.sleep(for: .milliseconds(120)); return late
        case .reply(let text): return text
        case .perText(let delays):
            try? await Task.sleep(for: .milliseconds(delays[text] ?? 0)); return "[\(style.rawValue)] \(text)"
        }
    }
}

@MainActor private final class DeliveryHarness {
    static let ownPID: Int32 = 4242
    var front: DictationFrontApp?
    var onTyped: (() -> Void)?
    var typer: ((String, DictationFrontApp?) async -> DictationTypeResult)?
    let styler: DoubleStyler
    var typed: [String] = [], drafts: [String] = [], copied: [String] = [], reports: [String] = []
    private let result: DictationTypeResult
    private let rules: () -> DictationStyles
    private let limit: Duration

    init(front bundle: String, pid: Int32 = 501, mode: DoubleStyler.Mode = .echo, limit: Duration = .seconds(3),
         result: DictationTypeResult = .typed, rules: @escaping () -> DictationStyles = { .seed }) {
        front = DictationFrontApp(processID: pid, bundleID: bundle)
        styler = DoubleStyler(mode)
        self.result = result
        self.rules = rules
        self.limit = limit
    }

    var delivery: DictationDelivery {
        DictationDelivery(frontApp: { [unowned self] in front }, ownProcessID: Self.ownPID, rules: rules, styler: styler, limit: limit,
                          type: { [unowned self] text, target in
                              if let typer { return await typer(text, target) }
                              if result == .typed { typed.append(text); onTyped?() }
                              return result
                          },
                          toDraft: { [unowned self] in drafts.append($0) }, copy: { [unowned self] in copied.append($0) },
                          report: { [unowned self] in reports.append($0) })
    }
}

@MainActor private final class SwitchingFixture {
    let studio = CountingInput(), mac = CountingInput(), xai = CountingInput()
    let input: SwitchingSpeechInput
    init(_ chosen: ModelPreferences.Speech) {
        input = SwitchingSpeechInput(remote: studio, mac: mac, xai: xai, choice: { chosen })
    }
    var cloudStarts: Int { studio.starts + xai.starts }
    var cloudStops: Int { studio.stops + xai.stops }
    var cloudEarlyStarts: Int { studio.earlyStarts + xai.earlyStarts }
    var cloudEarlyLive: Bool { studio.earlyLive || xai.earlyLive }
    func slot(_ chosen: ModelPreferences.Speech) -> CountingInput {
        switch chosen { case .remote: studio; case .mac: mac; case .xai: xai }
    }
    func chosenStarts(_ chosen: ModelPreferences.Speech) -> Int { slot(chosen).starts }
    func chosenEarlyStarts(_ chosen: ModelPreferences.Speech) -> Int { slot(chosen).earlyStarts }
}

@MainActor private final class CountingInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    var starts = 0, earlyStarts = 0, stops = 0
    var earlyLive = false
    var failure: Error?
    func start() async throws {
        if let failure { throw failure }
        starts += 1; earlyLive = false; isCapturing = true
    }
    func stop() { if isCapturing { stops += 1 }; isCapturing = false }
    func cancel() { isCapturing = false; earlyLive = false }
    func startEarly() { earlyStarts += 1; earlyLive = true; isCapturing = true }
    func discardEarlyStart() { cancel() }
    func finish(_ text: String) { onFinish?(text, nil) }
}

@MainActor private final class DictationCheckOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    func speak(_ text: String) -> Bool { true }
    func enqueue(_ text: String) -> Bool { true }
    func stop() { onSpeakingChange?(false) }
}
