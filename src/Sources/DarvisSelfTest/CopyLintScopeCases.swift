import Foundation

func copyLintScopeCases(_ check: (Bool, String) -> Void) {
    func rules(_ path: String, _ line: String) -> [[String]] {
        CopyLint.lineViolations(path: path, line: line).map(\.rules)
    }

    let c1 = rules("src/Sources/DarvisUI/X.swift", #".accessibilityLabel("연결돼 있어요")"#)
    check(c1.count == 1 && c1[0].contains("yo"), "C1 an accessibility label ending in 요 fails")

    let c2Line = #"return "답을 기다려요""#
    let c2 = rules("src/Sources/DarvisMac/X.swift", c2Line)
    check(c2.count == 1 && c2[0].contains("yo"), "C2 a returned string ending in 요 fails")

    let c3 = rules("src/iOS/X.swift", #"let hint = "다시 말해 주세요""#)
    check(c3.count == 1 && c3[0].contains("please") && c3[0].contains("yo"), "C3 an assigned string with 주세요 fails")

    let c3b = rules("src/Sources/DarvisUI/X.swift", #"errorMessage = "아직 보내지 않았어요. 폴더를 먼저 선택해 주세요.""#)
    check(c3b.count == 1 && c3b[0].contains("please") && c3b[0].contains("yo"), "C3b a reassigned string with 주세요 fails")

    let c3c = rules("src/Sources/DarvisUI/X.swift", #".accessibilityLabel(c ? "보냄" : "보냈어요, \(label). 확인 중")"#)
    check(c3c.count == 1 && c3c[0].contains("yo"), "C3c a 해요체 clause mid-text fails")
    check(CopyLint.rules(kind: .hint, text: "권한 필요, 설정 → 개인정보").isEmpty, "필요 mid-text is a noun")

    let c4 = rules("src/Sources/DarvisHost/X.swift", #"throw DarvisError.unsupported("파일을 읽지 못했어요.")"#)
    check(c4.count == 1 && c4[0].contains("yo"), "C4 a Host error message ending in 요 fails")

    let c5 = rules("src/Sources/DarvisHost/X.swift", #"fail("\(agent.name)이(가) 질문에 답을 기다려요 · 먼저 답해 주세요")"#)
    check(c5.count == 1 && c5[0].contains("yo") && c5[0].contains("please"), "C5 a Host fail notice with 요 and 주세요 fails")

    check(rules("src/Sources/DarvisMac/X.swift", c2Line + " // copy:prompt").isEmpty, "C6 // copy:prompt skips the line")
    check(rules("src/Sources/DarvisMac/X.swift", c2Line + " // copy:voice").isEmpty, "C6 // copy:voice skips the line")

    let c7 = CopyLint.lineViolations(path: "src/Sources/DarvisMac/UsageGuide.swift", line: #"body: "맥과 연결해요.\n설정 → 연결""#)
    check(c7.count == 1 && c7[0].rules.contains("yo") && c7[0].text == "맥과 연결해요.", "C7 a guide body is checked per line")
}
