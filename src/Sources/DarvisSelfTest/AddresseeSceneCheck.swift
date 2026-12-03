import DarvisCore
import DarvisHost
import Foundation

func addresseeSceneCheck() async throws {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    guard let path = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex", "\(home)/.local/bin/codex", "/opt/homebrew/bin/codex"]
        .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { print("DARVIS_ADDRESSEE_SCENES_SKIPPED: no codex"); return }
    let logs = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-addressee-scenes-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: logs) }
    let warm = AddresseeLuna(executable: URL(fileURLWithPath: path), logDirectory: logs)
    await warm.warmUp()
    defer { Task { await warm.stop() } }

    enum Step { case heard(String, String, follow: Bool = false); case darvis(String) }
    let scenes: [(String, String, [Step])] = [
        ("저녁 상의", "Safari", [
            .heard("여보 저녁 뭐 먹을까?", "not"), .heard("음 파스타 괜찮은데", "not"), .heard("근처 파스타집 찾아줘", "darvis"),
            .darvis("걸어서 8분 안에 두 곳 있어요. 오스테리아 도우 리뷰가 더 좋아요."),
            .heard("오 좋다 거기 가자", "not", follow: true),
            .heard("첫 번째 거 몇 시까지 해?", "darvis", follow: true),
            .darvis("밤 10시까지 해요."),
            .heard("오 거기 가봤어 맛있어", "not", follow: true), .heard("그럼 7시에 가자", "not", follow: true),
            .heard("거기 주차 돼?", "darvis"), .heard("7시 반 두 명 예약 화면 열어줘", "darvis")]),
        ("혼자 작업", "Xcode", [
            .heard("아 이거 왜 안 되지", "not"), .heard("빌드 로그 열어봐", "darvis"), .heard("어디 뒀더라 충전기", "not"),
            .heard("슬랙에서 민수 메시지 읽어줘", "darvis"), .heard("아 맞다 엄마한테 전화해야 되는데", "not"),
            .heard("엄마 생일 언제였지 캘린더에서 찾아줘", "darvis"), .heard("하 진짜 피곤하다", "not")]),
        ("TV 켜진 거실", "Finder", [
            .heard("오늘 밤부터 전국에 강한 비가 내리겠습니다", "not"), .heard("내일 우산 챙겨야 돼?", "darvis"),
            .heard("여보 TV 소리 너무 커", "not"), .heard("그거 좀 줄여줘", "either"), .heard("볼륨 좀 줄여줘", "either"),
            .heard("자기야 리모컨 어디 있어?", "not")]),
        ("Darvis 대답 뒤", "Safari", [
            .heard("이번 주말 서울 날씨 어때?", "darvis"),
            .darvis("토요일은 맑고 일요일 오후에 비가 와요."),
            .heard("아 일요일 비 온대", "not", follow: true), .heard("그럼 토요일에 가자", "not", follow: true),
            .heard("토요일 몇 도야?", "darvis", follow: true), .heard("응 그걸로 캘린더에 넣어줘", "darvis", follow: true)]),
        ("함정", "Safari", [
            .heard("다비스한테 물어보자", "either"), .heard("Hey, what's the weather tomorrow?", "darvis"),
            .heard("너 내일 몇 시에 퇴근해?", "not"), .heard("응응 알았어", "not"), .heard("이거 무슨 뜻이야?", "either"),
            .heard("민수야 이것 좀 봐", "not"), .heard("지금 몇 시야?", "darvis"), .heard("이 페이지 요약해줘", "darvis")])
    ]

    var right = 0, total = 0, asks = 0, falseSends = 0, missedRequests = 0, either = 0
    var latencies: [Double] = []
    for (name, app, steps) in scenes {
        print("── \(name)")
        var context = AddresseeContext(frontApp: app)
        for step in steps {
            switch step {
            case .darvis(let text):
                context.lines.append(.init(speaker: .darvis, text: text, verdict: nil))
                print("   Darvis: \(text)")
            case .heard(let line, let label, let follow):
                let now = Date()
                let started = Date()
                let verdict: AddresseeVerdict, source: String
                if let rule = AddresseeRules.local(line, heardAt: now, darvisFinishedAt: follow ? now.addingTimeInterval(-3) : nil) {
                    verdict = rule; source = "rule"
                } else {
                    var hinted = context; hinted.secondsSinceDarvis = follow ? 3 : nil
                    verdict = await AddresseeJudge.judge(line, context: hinted, writer: warm.writer); source = "model"
                    latencies.append(Date().timeIntervalSince(started))
                }
                let got: String, shown: String
                switch verdict {
                case .toDarvis: got = "darvis"; shown = "보냄"
                case .notForDarvis: got = "not"; shown = "무시함"
                case .unsure(let why): got = "unsure"; shown = why == AddresseeReason.failed ? "애매함(시간초과)" : "애매함"
                }
                if got == "unsure" { asks += 1 }
                let ok: Bool
                switch label {
                case "darvis": ok = got == "darvis"; if !ok { missedRequests += 1 }
                case "not": ok = got != "darvis"; if !ok { falseSends += 1 }
                default: ok = true; either += 1
                }
                if label != "either" { total += 1; if ok { right += 1 } }
                print(String(format: "   %@ %@ %-6@ %.2fs  %@  (label %@)", ok ? "OK  " : "MISS", shown, source,
                             source == "rule" ? 0 : Date().timeIntervalSince(started), line, label))
                context.lines.append(.init(speaker: .heard, text: line, verdict: shown))
            }
        }
    }
    latencies.sort()
    let p50 = latencies.isEmpty ? 0 : latencies[latencies.count / 2]
    let p90 = latencies.isEmpty ? 0 : latencies[min(latencies.count - 1, Int(Double(latencies.count) * 0.9))]
    print(String(format: "DARVIS_ADDRESSEE_SCENES: %d/%d right · false sends %d · missed requests %d · asked %d · either-lines %d · model p50 %.2fs p90 %.2fs",
                 right, total, falseSends, missedRequests, asks, either, p50, p90))
}
