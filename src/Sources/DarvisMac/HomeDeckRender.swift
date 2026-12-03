import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor func renderHome(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    func kst(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "+09:00")! }
    let now = kst("2026-12-07T08:40:00")
    let turn = HomeDeck.Turn(id: "darvis.t-home-on-wake", title: "홈 카드 문구 고르기", // copy:fixture
                             ask: "깨어날 때 보이는 문장을 A와 B 중에서 골라 주세요.", since: kst("2026-12-05T10:00:00")) // copy:fixture
    let offer = HomeDeck.Offer(id: "ci|example-org/darvis|812|mac", question: "mac 검사 실패, 원인 먼저 볼까요?", // copy:fixture
                               reason: "일꾼 구독 PR #812 · 계획 모드로만 봄", canStart: true) // copy:fixture
    let goal = Goal(title: "여권 갱신 서류 챙기기", doneWhen: "서류 제출", state: "사진 규격 확인함", // copy:fixture
                    lastBeat: .init(at: kst("2026-12-07T07:00:00"), line: "구청 예약 빈자리 없음 · 내일 다시 확인"), // copy:fixture
                    createdAt: kst("2026-12-04T09:00:00"))
    let longTurn = HomeDeck.Turn(id: "shared.t-long", title: String(repeating: "아주 긴 카드 제목이 이어지는 경우 ", count: 6), // copy:fixture
                                 ask: String(repeating: "본문이 길어서 두 줄을 넘는 내용이 계속 이어져요. ", count: 8), since: kst("2026-12-01T10:00:00")) // copy:fixture
    let longGoal = Goal(title: String(repeating: "길게 이어지는 목표 이름 ", count: 6), doneWhen: "끝", // copy:fixture
                        lastBeat: .init(at: kst("2026-12-07T06:00:00"), line: String(repeating: "확인한 내용이 길게 이어지는 한 줄 ", count: 8)), // copy:fixture
                        createdAt: kst("2026-12-07T01:00:00"))

    var written: [String] = []
    func shot(_ name: String, _ input: HomeDeck.Input) async throws {
        let cards = HomeDeck.cards(input)
        let model = HomeDeckModel(cards: cards, dayLine: HomeDeck.dayLine(now))
        let width = HomeDeckView.cardWidth * CGFloat(max(cards.count, 1)) + 220 // design-ok:
        let view = ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.34), Color(red: 0.42, green: 0.36, blue: 0.40)],
                           startPoint: .top, endPoint: .bottom)
            UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(.black).frame(width: 190, height: 32)
            HomeDeckView(model: model).fixedSize().padding(.top, 44)
        }
        .environment(\.darvisReducedTransparency, CommandLine.arguments.contains("--reduce-transparency"))
        try await agentSnapshot(AnyView(view), size: CGSize(width: width, height: 380), to: directory.appendingPathComponent("\(name).png"))
        written.append("\(name)=\(cards.count)")
        guard !cards.isEmpty else { throw PanelCheckError.failed("\(name): no cards") }
    }
    try await shot("home-three", .init(turns: [turn], offer: offer, goals: [goal], now: now))
    try await shot("home-one", .init(turns: [turn], offer: nil, goals: [], now: now))
    try await shot("home-long", .init(turns: [longTurn], offer: nil, goals: [longGoal], now: now))
    print("DARVIS_HOME_RENDER_OK \(written.joined(separator: " "))")
}
