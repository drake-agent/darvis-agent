import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    private struct SecretRuleRow {
        let label: String
        let text: String
        var nearMiss = false
        var expectedChanges: Set<String> = []
    }

    private struct SecretRuleCaller {
        let name: String
        let before: (String) -> Bool
        let after: (String) async -> Bool
    }

    private final class AskedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        func set() { lock.withLock { asked = true } }
        var value: Bool { lock.withLock { asked } }
    }

    private static let fakeBearer = ["Bear", "er ", "FAKEabcdef", "1234567890xyz"].joined()
    private static let fakeAWSKeyID = ["AKIA", "FAKEFAKE", "FAKE1234"].joined()
    private static let fakeJWT = ["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiJGQUtFIn0", "FAKEsignaturePart"].joined(separator: ".")
    static let fakeHF = ["hf", "_", "FAKEabcdEFGH", "1234ijklMNOP", "5678qrstUV"].joined()

    private static let secretRuleRows: [SecretRuleRow] = [
        .init(label: "memory: remember a GitHub token", text: "내 GitHub 토큰은 ghp_FAKEabcdefghijklmnop1234 이거 기억해 둬"),
        .init(label: "memory: tokens used: 123", text: "Claude 답에 tokens used: 123 이라고 나왔어, 기억해 둬", nearMiss: true),
        .init(label: "moment clipboard: export OPENAI_API_KEY", text: "export OPENAI_API_KEY=sk-FAKEtest1234567890abcdef"),
        .init(label: "moment selection: Bearer header", text: "curl -H 'Authorization: \(fakeBearer)' https://api.example.com"),
        .init(label: "moment title: password, no value", text: "System Settings — Passwords — password", nearMiss: true),
        .init(label: "estate: **password**: value", text: "## 기본 정보\n**password**: FAKEhunter2hunter2\n- 이름: 알렉스"),
        .init(label: "estate: lowercase key BEGIN line", text: "## 메모\n-----begin rsa private key-----\nMIIEFAKEFAKEFAKE\n-----end rsa private key-----",
              nearMiss: true),
        .init(label: "estate: value on the next line", text: "## 계정\npassword:\nFAKEvalue12345"),
        .init(label: "estate: plain section", text: "## 선호\n- 아침 8시에 브리핑\n- 회의는 30분 이하", nearMiss: true),
        .init(label: "health: refresh_token in detail", text: "codex login 확인 실패: refresh_token=rt_FAKE0000111122223333"),
        .init(label: "health: credential after the cut", text: String(repeating: "로그 줄이 깁니다 ", count: 20) + "api_key=FAKEabcdef123456",
              nearMiss: true),
        .init(label: "health fix: AWS key id", text: "aws configure 다시 실행 (\(fakeAWSKeyID) 만료)"),
        .init(label: "call: spoken password", text: "내 비밀번호는 Fake1234!pass 야 저장해줘"),
        .init(label: "call: how to change a password", text: "비밀번호 바꾸는 법 알려줘", nearMiss: true),
        .init(label: "work fact: URL credential", text: "Ember 배포에 https://alex:FAKEpass99@git.example.com/repo.git 를 썼다"),
        .init(label: "work fact: JWT", text: "세션 토큰 \(fakeJWT) 로 확인했다"),
        .init(label: "work fact: PIN: 0000", text: "현관 PIN: 0000"),
        .init(label: "work fact: plain", text: "어제 darvis CI 실패를 고쳤다", nearMiss: true),
        .init(label: "memory: remember a Hugging Face token", text: "HF 토큰 \(fakeHF) 이거 기억해 둬"),
        .init(label: "work fact: hf_hub_download", text: "모델은 hf_hub_download 로 받았다", nearMiss: true),
        .init(label: "estate: HF_HOME path", text: "## 환경\n- HF_HOME=/Users/x/.cache/huggingface", nearMiss: true),
        .init(label: "call: model id", text: "meta-llama/Llama-3-8B 로 돌려줘", nearMiss: true),
    ]

    private static func oldMemory(_ text: String) -> Bool {
        SecretText.containsCredentials(text) || SecretText.redact(text).text != text
    }

    private static let momentLimit = 2_000

    private static func oldMoment(_ text: String) -> Bool {
        let trimmed = MomentContext.byteCapped(text, momentLimit * 4 + 64).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return !(SecretText.redact(trimmed).removed == 0 && !SecretText.containsCredentials(trimmed))
    }

    private static func estatePlain(_ line: String) -> String {
        String(String.UnicodeScalarView(line.unicodeScalars.filter { !["*", "_", "`", "~"].contains($0) }))
    }

    private static let estateValueOnNextLine = try! NSRegularExpression(
        pattern: #"(?i)(?:key|secret|token|password|passwd|pwd|비밀번호|인증키|시크릿)['"]?\s*[:=]\s*['"]?\s*$"#)

    private static func estateValueFollows(_ line: String) -> Bool {
        estateValueOnNextLine.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    private static func estateFirstSecret(in text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return ([SecretText.privateKeyExpression] + SecretText.expressions).contains {
            ($0.firstMatch(in: text, range: range)?.range.length ?? 0) > 0
        }
    }

    private static func oldEstateRefusal(_ text: String) -> Bool {
        let body = text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
        let lines = body.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        for line in lines {
            if line.unicodeScalars.contains(where: { ["\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"].contains($0) }) { return true }
            if line.contains("<!--") || line.contains("-->") { return true }
            if line.contains("-----BEGIN") { return true }
            for form in [line, estatePlain(line)] {
                if SecretText.containsCredentials(form) || estateValueFollows(form) { return true }
            }
        }
        return estateFirstSecret(in: lines.joined(separator: "\n")) || estateFirstSecret(in: lines.map(estatePlain).joined(separator: "\n"))
    }

    private static func estateDocument(_ text: String) -> (document: String, body: [String]) {
        let body = text.components(separatedBy: "\n").filter { !$0.hasPrefix("#") }
        return ((["## 1. 기본"] + body).joined(separator: "\n"), body)
    }

    private static func oldEstateSliceDrops(_ text: String) -> Bool {
        let (document, body) = estateDocument(text)
        return oldEstateRefusal(document) || body.contains { SecretText.containsCredentials($0) || estateValueFollows($0) }
    }

    private static func estateSliceDrops(_ text: String) -> Bool {
        let (document, body) = estateDocument(text)
        guard let slice = EstateProfile.slice(document) else { return true }
        let kept = Set(slice.text.components(separatedBy: "\n"))
        return body.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !kept.contains($0) }
    }

    private static func oldHealth(_ text: String, limit: Int) -> Bool {
        let cut = String(text.prefix(limit))
        return SecretText.containsCredentials(text) || SecretText.containsCredentials(cut)
    }

    private static func deskPrompt(line: String, recap: String?) -> String {
        CallFrontDesk.input(line: line, context: AddresseeContext(), jobs: [], recap: recap)
    }

    private static func oldDesk(line: String, recap: String?) -> Bool {
        SecretText.containsCredentials(line) || SecretText.containsCredentials(deskPrompt(line: line, recap: recap))
    }

    private static func deskSkipsModel(line: String, recap: String?) async -> Bool {
        let session = CallFrontDeskSession()
        session.setRecap(recap)
        let asked = AskedFlag()
        session.setWriter { _, _ in asked.set(); return "{}" }
        _ = await session.judgeLine(line, context: AddresseeContext())
        return !asked.value
    }

    private static var secretRuleCallers: [SecretRuleCaller] {
        let neutralLine = "오늘 일정 알려줘"
        return [
            .init(name: "MemorySuggestionGuard.carriesCredential", before: oldMemory,
                  after: { MemorySuggestionGuard.carriesCredential($0) }),
            .init(name: "MomentContext.clean", before: oldMoment, after: { MomentContext.clean($0, limit: momentLimit) == nil }),
            .init(name: "EstateProfile.refusal", before: oldEstateRefusal, after: { EstateProfile.refusal($0) != nil }),
            .init(name: "EstateProfile.slice", before: oldEstateSliceDrops, after: estateSliceDrops),
            .init(name: "HealthItem.safe (detail)", before: { oldHealth($0, limit: HealthItem.detailLimit) },
                  after: { HealthItem(machine: HealthCheck.remoteKey, id: "secret-rule", title: "t", state: .blocked, detail: $0, fix: nil).detail == HealthItem.hidden }),
            .init(name: "HealthItem.safe (fix)", before: { oldHealth($0, limit: HealthItem.fixLimit) },
                  after: { HealthItem(machine: HealthCheck.remoteKey, id: "secret-rule", title: "t", state: .blocked, detail: "", fix: $0).fix == HealthItem.hidden }),
            .init(name: "CallFrontDesk.judgeLine (line)", before: { oldDesk(line: $0, recap: nil) },
                  after: { await deskSkipsModel(line: $0, recap: nil) }),
            .init(name: "CallFrontDesk.judgeLine (prompt)", before: { oldDesk(line: neutralLine, recap: $0) },
                  after: { await deskSkipsModel(line: neutralLine, recap: $0) }),
            .init(name: "SecretLabelRule.refuses",
                  before: { oldEstateRefusal($0) || SecretText.containsCredentials($0) || SecretLabelRule.violates($0) || SecretLabelRule.keyBody($0) },
                  after: { SecretLabelRule.refuses($0) }),
        ]
    }

    static func secretRuleCheck() async throws {
        let callers = secretRuleCallers
        try require(secretRuleRows.count >= 10, "secret rule: 10+ rows")
        try require(SecretText.containsCredentials(fakeBearer), "the runtime Bearer fake is a credential to containsCredentials")
        try require(SecretText.containsCredentials(fakeJWT), "the runtime JWT fake is a credential to containsCredentials")
        try require(SecretText.containsCredentials(fakeAWSKeyID), "the runtime AWS key id fake is a credential to containsCredentials")
        try huggingFaceTokenCheck()
        try commandLineCheck()
        var table = ["| row | " + callers.map(\.name).joined(separator: " | ") + " |",
                     "|---|" + String(repeating: "---|", count: callers.count)]
        var leaks: [String] = []
        var unexpected: [String] = []
        var changed: [String] = []
        for row in secretRuleRows {
            var cells: [String] = []
            for caller in callers {
                let before = caller.before(row.text)
                let after = await caller.after(row.text)
                if before && !after { leaks.append("\(row.label) @ \(caller.name)") }
                if before != after {
                    changed.append("\(row.label) @ \(caller.name)")
                    if row.nearMiss && !row.expectedChanges.contains(caller.name) { unexpected.append("\(row.label) @ \(caller.name)") }
                }
                cells.append("\(before ? "secret" : "ok") → \(after ? "secret" : "ok")")
            }
            table.append("| \(row.label)\(row.nearMiss ? " (near miss)" : "") | " + cells.joined(separator: " | ") + " |")
        }
        print(table.joined(separator: "\n"))
        print(changed.isEmpty ? "changed: none" : "changed: " + changed.joined(separator: "; "))
        for row in secretRuleRows {
            try require(SecretText.isSecret(row.text) == oldMemory(row.text), "isSecret matches containsCredentials || redact: \(row.label)")
        }
        try require(leaks.isEmpty, "no caller lets through a text it refused before: \(leaks.joined(separator: "; "))")
        try require(unexpected.isEmpty, "near-miss rows keep their verdict unless marked: \(unexpected.joined(separator: "; "))")
        print("secret-rule: \(secretRuleRows.count) rows × \(callers.count) callers, no leak, no unmarked near-miss change")
        try memoryGuardTextCheck()
    }

    private static func commandLineCheck() throws {
        let mark = SecretText.mark
        let fake = ["FAKEcmd", "Value0987"].joined()
        let short = ["Zq", "7k9"].joined()
        let tail = ["ta", "il9Q"].joined()
        let cuts: [(String, String)] = [
            ("kubectl --token \(short) get pods", "kubectl --token \(mark)"),
            ("hf auth login --token \(fake)", "hf auth login --token \(mark)"),
            ("kubectl --token -\(short) get pods", "kubectl --token \(mark)"),
            ("docker login --password --\(tail) registry.example", "docker login --password \(mark)"),
            ("tool --token --verbose \(tail)", "tool --token \(mark)"),
            ("docker login --password ' two \(tail)' registry.example", "docker login --password \(mark)"),
            ("docker login --password ' two'\"'\"'\(tail)' registry.example", "docker login --password \(mark)"),
            ("docker login --password ' a',\(tail) registry.example", "docker login --password \(mark)"),
            ("docker login --password '' \u{00A0}\(tail) registry.example", "docker login --password \(mark)"),
            ("docker login --password '' registry.example", "docker login --password \(mark)"),
            ("docker login --password ' one 'https://dev:\(fake)@host.example'\(tail)' registry.example", "docker login --password \(mark)"),
            ("docker login --password \u{200B}\(tail) registry.example", "docker login --password \(mark)"),
            ("docker login --password \u{00A0}\(tail) registry.example", "docker login --password \(mark)"),
            ("docker login --password $(cat<<<'\(tail)') registry.example", "docker login --password \(mark)"),
            ("docker login --password '\(tail)';echo done", "docker login --password \(mark)"),
            ("kubectl --token=\(short) get pods", "kubectl --token=\(mark)"),
            ("docker login '--password' \(tail) registry.example", "docker login '--password' \(mark)"),
            ("docker login \"--password\" \(tail) registry.example", "docker login \"--password\" \(mark)"),
            ("tool --PASSWORD \(fake)", "tool --PASSWORD \(mark)"),
            ("tool --client-secret\t\(fake) --verbose", "tool --client-secret\t\(mark)"),
            ("docker login --password \\\n  \(tail) registry.example", "docker login --password \\\n  \(mark)"),
            ("tool --password \(fake) \\\n  --verbose\nnext line", "tool --password \(mark)\nnext line"),
            ("docker login --password \(tail)\\\\\necho done", "docker login --password \(mark)\necho done"),
            ("docker login --password \(tail)\r", "docker login --password \(mark)\r"),
            ("curl https://dev:\(fake)@host.example; docker login --password \(tail)\r",
             "curl https://dev:\(mark)@host.example; docker login --password \(mark)\r"),
        ]
        for (text, expected) in cuts {
            let cut = SecretText.scrubCommand(text)
            try require(cut == expected, "scrubCommand cuts the rest of the line: \(expected) (got \(cut))")
            try require(!cut.contains(fake) && !cut.contains(short) && !cut.contains(tail), "the fake value is gone: \(expected)")
            try require(SecretText.scrubCommand(cut) == cut, "scrubCommand twice changes nothing: \(expected)")
        }
        for text in ["hf auth login --token-file ./config/hf.txt", "tool --token\nnext line", "the my_hf_tokens table",
                     "docker login --password-stdin < pw.txt", "git commit -m \"explain password flags\"", "git log --oneline"] {
            try require(SecretText.scrubCommand(text) == text, "not a command credential: \(text)")
        }
        try require(SecretText.scrub("kubectl --token \(short) get pods") == "kubectl --token \(short) get pods", "scrub keeps its old reach")
        let command = "docker login --username dev --password \(tail) registry.example"
        try require(!ToolActivity.line(tool: "Bash", input: ["command": command]).contains(tail), "the Bash tool line holds no password")
        try require(!ToolActivity.step(tool: "Bash", input: ["command": command]).detail.contains(tail), "the Bash step holds no password")
        try require(!(ToolActivity.step(codexItem: ["type": "commandExecution", "command": command])?.detail.contains(tail) ?? true),
                    "the Codex command step holds no password")
        let wire = #"{"method":"item/started","params":{"item":{"type":"commandExecution","command":"kubectl --token "# + short
            + #" get pods","id":"123"}}}"#
        let traced = TraceRecorder.sanitize(wire, wire: true)
        let object = try? JSONSerialization.jsonObject(with: Data(traced.utf8)) as? [String: Any]
        let item = (object?["params"] as? [String: Any])?["item"] as? [String: Any]
        try require(!traced.contains(short) && item?["id"] as? String == "123"
                    && item?["command"] as? String == "kubectl --token \(mark)", "the trace line cuts the token and stays JSON: \(traced)")
        for command in ["docker login --password '\(fake) \(tail)' registry.example", "docker login --password=\(tail)"] {
            let line = #"{"method":"item/started","params":{"item":{"type":"commandExecution","command":""# + command + #"","id":"123"}}}"#
            let out = TraceRecorder.sanitize(line, wire: true)
            let parsed = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any]
            let entry = (parsed?["params"] as? [String: Any])?["item"] as? [String: Any]
            try require(!out.contains(fake) && !out.contains(tail) && entry?["id"] as? String == "123", "the trace command is cut whole and stays JSON: \(out)")
        }
        let multi = #"{"method":"item/started","params":{"item":{"type":"commandExecution","command":"docker login --password '"#
            + fake + " " + tail + #"' registry.example\necho done","id":"123"}}}"#
        let multiOut = TraceRecorder.sanitize(multi, wire: true)
        let multiParsed = try? JSONSerialization.jsonObject(with: Data(multiOut.utf8)) as? [String: Any]
        let multiItem = (multiParsed?["params"] as? [String: Any])?["item"] as? [String: Any]
        try require(!multiOut.contains(fake) && !multiOut.contains(tail) && multiOut.contains("echo done")
                    && multiItem?["id"] as? String == "123", "a multi-line trace command is cut whole and stays JSON: \(multiOut)")
        let update = #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","title":"kubectl --token "# + short + #" get pods"}}}"#
        try require(!TraceRecorder.sanitize(update, wire: true).contains(short), "the ACP tool title in a trace is cut")
        let note = #"{"action":"open","target":"note","title":"kubectl --token 사용법","markdown":"테스트 절차"}"#
        try require(TraceRecorder.sanitize(note, wire: false) == note, "a note title in a trace stays")
        try require(ToolActivity.line(tool: "WebSearch", input: ["query": "kubectl --token examples for staging"])
                    == "WebSearch · kubectl --token examples for staging", "a search query stays")
        print("command lines: \(cuts.count) cuts, 6 near misses, scrub unchanged, Bash line and step, Codex step, trace JSON (4 cut incl. multi-line, note title kept), search query kept")
    }

    private static func huggingFaceTokenCheck() throws {
        let token = fakeHF
        let secret: [(String, String)] = [
            ("bare token", token),
            ("NAME=value", "HF_AUTH=\(token)"),
            ("URL query", "https://huggingface.co/api/whoami-v2?auth=\(token)&x=1"),
            ("sentence", "내 HF 토큰은 \(token) 이야"),
            ("argument", "--hf-auth=\(token)"),
            ("path segment", "/Users/x/\(token)/model"),
            ("longer token with digits", token + "9z8Y7x6W"),
            ("glued to a word", "acp" + token),
            ("glued to a suffix", token + "_v2"),
        ]
        let plain: [(String, String)] = [
            ("hf_hub_download", "hf_hub_download"),
            ("hf_transfer", "pip install hf_transfer"),
            ("HF_HOME path", "HF_HOME=/Users/x/.cache/huggingface"),
            ("model id", "meta-llama/Llama-3-8B"),
            ("hub URL", "https://huggingface.co/meta-llama/Llama-3-8B"),
            ("33 characters", String(token.dropLast())),
        ]
        var table = ["| case | expected | isSecret |", "|---|---|---|"]
        for (label, text) in secret { table.append("| \(label) | secret | \(SecretText.isSecret(text) ? "secret" : "ok") |") }
        for (label, text) in plain { table.append("| \(label) (near miss) | ok | \(SecretText.isSecret(text) ? "secret" : "ok") |") }
        print(table.joined(separator: "\n"))
        for (label, text) in secret {
            try require(SecretText.containsCredentials(text) && SecretText.isSecret(text), "a Hugging Face token is a credential: \(label)")
            try require(!SecretText.redact(text).text.contains(token), "redact cuts the Hugging Face token: \(label)")
        }
        for (label, text) in plain { try require(!SecretText.isSecret(text), "not a Hugging Face token: \(label)") }
    }

    private static func memoryGuardTextCheck() throws {
        typealias G = MemorySuggestionGuard
        let groups: [[String]] = [["건강", "병원", "질병", "투병", "병명", "지병", "진단", "약을", "약물", "복용", "처방", "혈압약",
                                   "당뇨", "고혈압", "우울", "불안장애", "공황", "ADHD", "알레르기", "수술", "임신", "장애"],
                                  ["계좌", "카드", "대출", "연봉", "월급", "주식", "투자", "코인", "비트코인", "자산", "재산", "부채", "빚", "수입", "소득", "세금"],
                                  ["주소", "집 주소", "번지", "우편"],
                                  ["전화", "번호", "이메일"], ["비밀번호", "암호", "계정", "아이디"],
                                  ["health", "diagnos", "medic", "account", "password", "address", "phone", "email", "salary",
                                   "diabetes", "cancer", "depressed", "anxiety", "surgery", "pregnant", "stock", "invest", "crypto", "debt", "loan", "income", "tax"]]
        for word in groups.joined() {
            let text = "아메리카노만 \(word) 관련"
            guard G.isSensitive(text) || (G.carriesCredential(text) && ["password", "비밀번호", "암호"].contains(word)) else {
                throw CheckError.failed("sensitive word \(word) not caught")
            }
        }
        try require(G.isSensitive("아메리카노만 Health 체크"), "every sensitive word group is caught (case-insensitive)")
        for text in ["아침마다 혈압약 먹는다", "저녁에 비타민약 먹는다", "자기 전에 약을 먹는다", "매일 약 챙겨 먹는다", "혈압약 먹는다",
                     "당뇨가 있다", "매년 주식에 1억을 투자한다", "엄마가 암이다", "위암 수술을 받았다", "점심은 늘 12,000원 이하",
                     "Pays taxes every April", "위암(2기)이 있다", "매일 약, 먹는다", "위암[2기]이 있다", "혈압약/먹는다", "당뇨(1형)가 있다"] {
            try require(G.isSensitive(text), "\(text): medicine taken, health and money facts are sensitive; brackets, commas and slashes do not hide them")
        }
        for text in ["약속 시간은 늘 10분 일찍 간다", "예약은 항상 앱으로 한다", "병합 커밋은 항상 스쿼시", "절약하려고 도시락 싼다",
                     "여행 예약·챙겨갈 물품 목록은 노션에 정리한다", "절약 챙겨 보는 편이다", "영어 단어 암기는 아침에 한다", "기억력이 좋은 편",
                     "Likes Swift syntax", "C++를 쓴다", "업무 코드는 C++로 짠다", "아침엔 아메리카노만 마신다"] {
            try require(!G.isSensitive(text) && !G.carriesCredential(text), "\(text): 약속, 예약, 병합, 절약, 암기, 기억, syntax and C++ are not sensitive")
        }
        for text in ["아메리카노만 " + ["pass", "word=Hun", "ter2!x"].joined(), "아메리카노만 " + ["sk-", "abcdefghijklm", "nopqrstuvwxyz123456"].joined()] {
            try require(G.carriesCredential(text), "credential-looking text is caught")
        }
        try require(G.normalized("C++ 를 쓴다!") != G.normalized("C# 를 쓴다") && G.normalized("  C++를\t쓴다.!  ") == "c++를 쓴다"
                    && G.normalized("e\u{301}") == G.normalized("\u{e9}"),
                    "normalization keeps symbols (C++ is not C#): only case, NFC, whitespace and trailing . , ! ? 。 ~")
        print("memory-guard text: \(groups.joined().count) sensitive words, patterns, credentials, normalization")
    }
}
