import Foundation
import DarvisCore
import DarvisHost

@MainActor
func dictationSamples(to url: URL) async throws {
    let samples: [(DictationStyle, String)] = [
        (.terse, "음 혹시 src/app/main.swift 파일에서 빌드 에러 좀 확인해 주실 수 있을까요?"),   // copy:fixture
        (.terse, "그러니까 테스트를 전부 다시 돌려 주세요."),   // copy:fixture
        (.terse, "https://github.com/example-org/darvis 저장소에서 PR 314번 열어 주세요."),   // copy:fixture
        (.casual, "민수 씨, 저 지금 출발했어요. 10분 뒤에 도착해요."),   // copy:fixture
        (.casual, "오늘 저녁 7시에 강남역에서 만나요."),   // copy:fixture
        (.casual, "사진 잘 받았어요. 고마워요!"),   // copy:fixture
        (.polite, "내일 회의 자료 보내줘."),   // copy:fixture
        (.polite, "김 팀장님한테 3월 매출 보고서 확인했다고 전해줘."),   // copy:fixture
        (.polite, "그 건은 다음 주 화요일까지 끝낼게."),   // copy:fixture
        (.passthrough, "점심 뭐 먹을까"),   // copy:fixture
    ]
    let styler = OnDeviceDictationStyler()
    var lines = ["# Dictation style samples (on-device run)", "",
                 "Run: \(ISO8601DateFormatter().string(from: Date())) · host \(ProcessInfo.processInfo.hostName) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                 "", "| # | profile | before | after | ms | raw model output | result |", "|---|---|---|---|---|---|---|"]
    for (index, (style, heard)) in samples.enumerated() {
        let raw: String
        if style == .passthrough { raw = "(no call)" } else {
            do { raw = try await styler.restyle(heard, as: style) } catch { raw = "(error: \(error))" }
        }
        let start = ContinuousClock.now
        let typed = await DictationRestyle.run(heard, as: style, styler: styler)
        let elapsed = (ContinuousClock.now - start).components
        let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        let result = style == .passthrough ? "AS HEARD" : typed == heard ? "FALLBACK" : "STYLED"
        func cell(_ text: String) -> String { text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        lines.append("| \(index + 1) | \(style.title) | \(cell(heard)) | \(cell(typed)) | \(ms) | \(cell(raw)) | \(result) |")
        print("sample \(index + 1) \(style.rawValue): \(result)")
    }
    try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    print("DICTATION_SAMPLES_WRITTEN: \(url.path)")
}
