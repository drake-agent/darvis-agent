import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callJobsCheck() async throws {
    let both = CallJobRegistry()
    let weather = both.add(text: "서울 날씨 알려줘")
    let news = both.add(text: "부산 뉴스 알려줘")
    let overlapped = weather.state == .running && news.state == .queued
        && weather.id != news.id && weather.text != news.text
    try require(overlapped, "a second research job waits")

    let screen = CallJobRegistry()
    let chrome = screen.add(text: "크롬 열어줘")
    let memo = screen.add(text: "메모 열어줘")
    let queued = chrome.state == .running && chrome.usesScreen && memo.state == .queued && memo.usesScreen
    let held = screen.releaseNext() == nil
    try require(queued && held, "a second screen job waits while the first holds the pointer")
    screen.markCancelled(chrome.id)
    let promoted = screen.releaseNext()
    let started = promoted == memo.id && screen.job(memo.id)?.state == .running
    let busyAgain = screen.releaseNext() == nil
    try require(started && busyAgain, "the queued screen job starts once, when the first one ends")

    let twelfth = CallJobRef.explicitID("열두번째 멈춰") == "12"
    let notOrdinal = CallJobRef.explicitID("1번째") == nil
    let bare = CallJobRef.explicitID(" 1 ") == "1"
    let twelve = CallJobRef.explicitID("12번") == "12"
    try require(twelfth && notOrdinal && bare && twelve, "existing spoken ids and Korean ordinals work, and 1번째 is not job 1")

    let chromeScreen = CallJobScreen.usesScreen("크롬 열어줘")
    let weatherChat = !CallJobScreen.usesScreen("서울 날씨 알려줘")
    try require(chromeScreen && weatherChat, "only lines that drive the mouse and keyboard use the screen")

    do {
        let registry = CallJobRegistry()
        let owner = registry.add(text: "크롬 열어줘")
        let next = registry.add(text: "메모 열어줘")

        let uncertain = TaskRecord(
            kind: .conversation,
            title: "screen owner",
            prompt: owner.text,
            target: "Darvis",
            status: .unknown
        )
        registry.bind(
            id: owner.id,
            taskID: uncertain.id,
            requestID: uncertain.requestID
        )
        _ = registry.apply(uncertain)

        try require(
            registry.job(owner.id)?.state == .failed
                && registry.job(owner.id)?.interrupted == true
                && registry.screenBusy
                && registry.releaseNext() == nil
                && registry.job(next.id)?.state == .queued,
            "unknown screen execution keeps its reservation until explicitly stopped"
        )
        try require(
            registry.markCancelled(owner.id)
                && registry.releaseNext() == next.id
                && registry.job(next.id)?.state == .running,
            "explicit stop releases uncertain screen ownership exactly once"
        )
    }

    try callLineRoutingCheck()
    try await callCodingPromptCheck()
}

@MainActor
private func callLineRoutingCheck() throws {
    let defaults = UserDefaults.standard
    let before = defaults.object(forKey: AgentWork.enabledKey)
    defer { if let before { defaults.set(before, forKey: AgentWork.enabledKey) } else { defaults.removeObject(forKey: AgentWork.enabledKey) } }
    let model = DarvisViewModel()
    let talk = ["오늘 서울 날씨 어때?", "고마워", "지금 화면에 뭐 있어?", "통화하자", "  "]
    let routedAlways = ["클로드한테 README 맞춤법 고쳐 달라고 해", "코덱스한테 테스트 돌려 달라고 해", "크롬 열어줘",
                        "src 폴더의 버그 고쳐서 커밋해 줘"]
    defaults.set(false, forKey: AgentWork.enabledKey)
    for line in talk { try require(!model.callLineNeedsRouting(line), "a plain call line stays a job: \(line)") }
    for line in routedAlways { try require(model.callLineNeedsRouting(line), "keeps push to talk's routing: \(line)") }
    defaults.set(true, forKey: AgentWork.enabledKey)
    try require(!model.callLineNeedsRouting("@claude-7 테스트 다시 돌려"), "mode on: an agent address is a plain call line")
    for line in talk { try require(!model.callLineNeedsRouting(line), "mode on: a plain call line stays a job: \(line)") }
}
