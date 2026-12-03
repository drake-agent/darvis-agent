import Foundation
import DarvisCore

func canvasElementEditCheck() throws {
    var failures: [String] = []
    func expect(_ ok: Bool, _ label: String) { if !ok { failures.append(label) } }
    let app = UUID()
    let page = URL(string: "http://localhost:5173/")!
    let buy = "body > main:nth-of-type(1) > button:nth-of-type(1)"

    let message: [String: Any] = [
        "selector": buy, "tag": "BUTTON", "text": "사기", // copy:fixture
        "styles": ["color": "rgb(0, 0, 0)", "padding": "8px", "border-radius": "0px", "position": "static"],
        "rect": ["x": 48, "y": 120, "width": 72, "height": 40],
    ]
    guard var edit = CanvasElementEdit.picked(message, app: app) else { throw CheckError.failed("canvas element edit: pick not read") }
    expect(edit.tag == "button" && edit.selector == buy && edit.text == "사기", "pick fields")
    expect(edit.original["position"] == nil && edit.original["padding"] == "8px", "only the card's properties kept")
    expect(edit.rect == CGRect(x: 48, y: 120, width: 72, height: 40), "rect")
    expect(edit.isEmpty, "a fresh pick has nothing to send")

    expect(CanvasElementEdit.picked(["tag": "P"], app: app) == nil, "no selector refused")
    expect(CanvasElementEdit.picked(["selector": "", "tag": "P"], app: app) == nil, "empty selector refused")
    expect(CanvasElementEdit.picked("<p>", app: app) == nil, "a string body refused")
    expect(CanvasElementEdit.picked(["selector": 3, "tag": "P"], app: app) == nil, "a number selector refused")
    for selector in ["#buy", "body > #buy", "button.primary", "body > button.primary", "body > button[data-k=\"TOKEN0\"]",
                     "body > button:nth-of-type(1)#x", "body > button:nth-child(1)", "body", "html > body > button:nth-of-type(1)",
                     "body > Button:nth-of-type(1)", "body > button:nth-of-type(0)", "body>button:nth-of-type(1)",
                     "body > " + Array(repeating: "div:nth-of-type(1)", count: 40).joined(separator: " > ")] {
        expect(CanvasElementEdit.picked(["selector": selector, "tag": "BUTTON"], app: app) == nil, "page selector refused: \(selector.prefix(60))")
    }
    expect(CanvasElementEdit.picked(["selector": buy, "tag": "DIV"], app: app) == nil, "a tag off the path refused")
    expect(CanvasElementEdit.picked(["selector": "body > ul:nth-of-type(1) > li:nth-of-type(2)", "tag": "LI"], app: app)?.selector
           == "body > ul:nth-of-type(1) > li:nth-of-type(2)", "a tag path read")
    let huge = CanvasElementEdit.picked(["selector": "body > p:nth-of-type(1)", "tag": "P", "text": String(repeating: "y", count: 9_999)], app: app)
    expect(huge?.text?.count == CanvasElementEdit.textLimit, "text cap")

    for bad in ["red; position:fixed", "red}body{display:none", "url(https://example.com/x.png)", "red /* x */", "a\nb", "<b>", "x\\y",
                "expression(alert(1))", String(repeating: "9", count: 81)] {
        expect(CanvasElementEdit.cleanValue(bad) == nil, "bad value passed: \(bad)")
        expect(!edit.set("color", bad), "set took a bad value: \(bad)")
    }
    for good in ["#ff8a3d", "rgb(255, 0, 0)", "16px", "8px 12px", "600", "var(--accent)", "calc(1rem + 2px)"] {
        expect(CanvasElementEdit.cleanValue(good) == good, "good value refused: \(good)")
    }
    expect(!edit.set("position", "fixed"), "a property off the card refused")

    expect(edit.set("background-color", "#ff8a3d") && edit.edits["background-color"] == "#ff8a3d", "background set")
    expect(edit.set("padding", "8px") && edit.edits["padding"] == nil, "the picked value drops the change")
    expect(edit.set("background-color", " ") && edit.edits["background-color"] == nil, "empty drops the change")
    expect(edit.set("background-color", "#ff8a3d") && edit.set("text", "지금 사기") && edit.edits["text"] == "지금 사기", "text set") // copy:fixture
    expect(edit.set("text", "사기") && edit.edits["text"] == nil, "the picked text drops the change")
    _ = edit.set("text", "지금 사기") // copy:fixture
    expect(!edit.isEmpty, "changes count")
    expect(edit.changeLines == ["- background-color → #ff8a3d", "- text → \"지금 사기\""], "change lines \(edit.changeLines)")

    var long = CanvasElementEdit(app: app, selector: "body > p:nth-of-type(1)", tag: "p", text: "메모", original: [:], rect: .zero)! // copy:fixture
    let longText = String(repeating: "새", count: 120) + " 마지막 문장" // copy:fixture
    expect(long.set("text", longText) && long.prompt(page: page)?.contains(longText) == true, "a long text reaches the prompt whole")

    var parent = CanvasElementEdit(app: app, selector: "body > div:nth-of-type(1)", tag: "div", text: nil, original: [:], rect: .zero)!
    expect(!parent.set("text", "b"), "a parent's text refused")
    parent.note = "  더 크게  "
    expect(!parent.isEmpty, "a note alone counts")

    edit.note = "버튼을 더 눈에 띄게"
    let prompt = edit.prompt(page: page) ?? ""
    expect(prompt.contains("캔버스에서 http://localhost:5173 화면") && prompt.contains("element: <button> \(buy)") && prompt.contains("- background-color → #ff8a3d")
           && prompt.contains("- text → \"지금 사기\"") && prompt.contains("더 바꿀 것: 버튼을 더 눈에 띄게"), "prompt \(prompt)")
    expect(!prompt.contains("rgb(0, 0, 0)") && !prompt.contains("8px") && !prompt.contains("\"사기\"") && !prompt.contains("```")
           && !prompt.contains(".png") && !prompt.contains("그림"), "no page value, page text, HTML or picture: \(prompt)")
    expect(edit.prompt(page: page, english: true)?.hasPrefix("On the canvas I picked") == true, "english prompt")

    let token = "T0kenAbc123XYZ"
    var r1 = CanvasElementEdit(app: app, selector: "body > p:nth-of-type(1)", tag: "p", text: "access_token: \(token)", original: ["color": token], rect: .zero)!
    _ = r1.set("color", "#ff8a3d")
    r1.note = "강조"
    let r1Prompt = r1.prompt(page: URL(string: "http://127.0.0.1:5173/callback#access_token=\(token)&token_type=Bearer")!) ?? ""
    expect(!r1Prompt.isEmpty && !r1Prompt.contains(token) && !r1Prompt.contains("Bearer") && r1Prompt.contains("http://127.0.0.1:5173 ") && !r1Prompt.contains("callback"), "R1: \(r1Prompt)")
    let href = "http://127.0.0.1:5173/cb?code=\(token)"
    var r2 = CanvasElementEdit(app: app, selector: "body > div:nth-of-type(2) > span:nth-of-type(1)", tag: "span", text: href, original: [:], rect: .zero)!
    _ = r2.set("font-size", "20px")
    let r2Prompt = r2.prompt(page: URL(string: href)!) ?? ""
    expect(!r2Prompt.isEmpty && !r2Prompt.contains(token) && r2Prompt.contains("http://127.0.0.1:5173 ") && !r2Prompt.contains("/cb"), "R2: \(r2Prompt)")

    let allauthKey = "MQ:1tAbCd:Xy9_zQ-8kLmNoPqRsTuVwXyZ0123"
    let pages: [(String, String, [String])] = [
        ("http://127.0.0.1:5173/callback?code=TOKEN1&state=s", "http://127.0.0.1:5173", ["TOKEN1", "callback"]),
        ("https://localhost:8443/upload?_csrf=TOKEN2", "https://localhost:8443", ["TOKEN2", "upload"]),
        ("http://localhost:3000/app/?access_token=TOKEN3#top", "http://localhost:3000", ["TOKEN3", "/app"]),
        ("http://localhost:3000/#access_token=TOKEN4", "http://localhost:3000", ["TOKEN4"]),
        ("http://localhost:3000?token=TOKEN7", "http://localhost:3000", ["TOKEN7"]),
        ("http://alex:" + "TOKEN5@localhost:8080/admin", "http://localhost:8080", ["TOKEN5", "alex", "admin"]),
        ("https://TOKEN13@127.0.0.1/x", "https://127.0.0.1", ["TOKEN13"]),
        ("http://[::1]:5173/a%20b?k=TOKEN6", "http://[::1]:5173", ["TOKEN6", "a%20b"]),
        ("https://[FE80::1]/settings/TOKEN14", "https://[fe80::1]", ["TOKEN14", "settings"]),
        ("http://localhost:80/TOKEN15", "http://localhost", ["TOKEN15", ":80"]),
        ("https://LOCALHOST:443/x?y=TOKEN16", "https://localhost", ["TOKEN16", ":443"]),
        ("https://localhost:80/x", "https://localhost:80", ["/x"]),
        ("http://app.test:8000", "http://app.test:8000", []),
        ("http://localhost:8000/reset-password/9f8e7d6c5b4a39281706f5e4d3c2b1a0?email=a", "http://localhost:8000", ["9f8e7d6c5b4a", "reset-password", ":token"]),
        ("http://127.0.0.1:8000/accounts/confirm-email/\(allauthKey)/", "http://127.0.0.1:8000", ["1tAbCd", "Xy9_zQ", "confirm-email", "MQ:"]),
        ("http://localhost:8000/invite/abc/", "http://localhost:8000", ["invite", "abc"]),
        ("http://localhost:8000/u/alex%40example.com/TOKEN17;jsessionid=TOKEN18", "http://localhost:8000", ["TOKEN17", "TOKEN18", "example.com", "alex"]),
    ]
    for (raw, address, gone) in pages {
        guard let url = URL(string: raw) else { failures.append("bad fixture \(raw)"); continue }
        let sent = edit.prompt(page: url) ?? ""
        expect(sent.contains("캔버스에서 \(address) 화면") && !gone.contains(where: { sent.contains($0) }), "page \(raw): \(sent.prefix(120))")
        expect(CanvasElementEdit.address(url) == address, "address of \(raw): \(CanvasElementEdit.address(url) ?? "nil")")
        expect(r1.prompt(page: url, english: true)?.contains("app at \(address) and") == true, "english address of \(raw)")
    }
    for raw in ["file:///tmp/site/../site/index.html?x=TOKEN8#TOKEN9", "file:///Users/alex/TOKEN19/index.html", "file://localhost/tmp/TOKEN20.html"] {
        let file = edit.prompt(page: URL(string: raw)!) ?? ""
        expect(file.contains("캔버스에서 file:// 화면") && !["TOKEN8", "TOKEN9", "TOKEN19", "TOKEN20", "/tmp", "/Users", "index.html", "alex"].contains { file.contains($0) },
               "file page \(raw): \(file.prefix(120))")
    }
    expect(CanvasElementEdit.address(URL(fileURLWithPath: "/Users/alex/TOKEN21/a.html")) == CanvasElementEdit.fileAddress, "file path address")
    for raw in ["javascript:alert(1)", "data:text/html,TOKEN10", "mailto:a@b.c?body=TOKEN11", "about:blank", "http:///x?code=TOKEN12", "file:",
                "http://[fe80::1%25en0]:5173/", "http://local%2Fhost/x", "http://café.local/x", "http://localhost:0/x", "ftp://localhost/x",
                "ws://localhost:5173/x"] {
        expect(URL(string: raw).map { edit.prompt(page: $0) == nil } != false, "no address, no prompt: \(raw)")
    }

    var typed = CanvasElementEdit(app: app, selector: "body > p:nth-of-type(1)", tag: "p", text: "a", original: [:], rect: .zero)!
    typed.note = "주소 ?code=mine 그대로" // copy:fixture
    expect(typed.prompt(page: page)?.contains("주소 ?code=mine 그대로") == true, "a plain note goes as written") // copy:fixture
    let key = "ghp_" + String(repeating: "A1b2C3d4", count: 5)
    typed.note = "이 키로 " + key // copy:fixture
    expect(typed.prompt(page: page) == nil, "a key-like note sends nothing")
    typed.note = ""
    _ = typed.set("text", "키 " + key) // copy:fixture
    expect(typed.prompt(page: page) == nil, "a key-like text sends nothing")

    if !failures.isEmpty { throw CheckError.failed("canvas element edit: " + failures.joined(separator: "; ")) }
    print("canvas element edit: pick, tag path, values, prompt, page address")
}
