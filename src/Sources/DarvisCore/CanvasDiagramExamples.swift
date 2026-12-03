import Foundation

public enum CanvasDiagramExamples {
    public enum Shape: String, CaseIterable, Sendable {
        case flow, roundTrip = "round-trip", fanOut = "fan-out", branch, loop, queue, inside, layers
        case beforeAfter = "before-after", breakpoint

        public var guide: String {
            switch self {
            case .flow: "one thing moves through stages and changes hands. One chain; a group per owner, so each handoff steps down a band."
            case .roundTrip: "two or three parties take turns. One group per party; every line crosses to the other band, in time order, so later turns sit further right."
            case .fanOut: "one sender splits work across several and gathers the results. One box, 2-4 boxes after it, and their lines back into one box."
            case .branch: "one test decides the way. A box that asks the question; one line per answer, labelled with the answer; the paths may join again."
            case .loop: "work comes back round until something holds. The forward path, one line back to an earlier box labelled with why (send the box it leaves from last, so it sits below the path), and an exit line labelled with when it stops."
            case .queue: "work piles up between a maker and a taker. Maker, the waiting box, taker; line labels give the rates; a note says what grows when the rates differ."
            case .inside: "what holds what. Groups are the containers, boxes the parts inside; only the lines that cross a container wall."
            case .layers: "who relies on whom. One group per layer, the one Alex touches on top; lines point down to what each uses."
            case .beforeAfter: "what one change does. Two groups, now and after, the same boxes in each so only the changed part differs; a note names that part."
            case .breakpoint: "where it goes wrong. The normal path, the line or box where it fails, and a note on that spot saying what happened."
            }
        }
    }

    public struct Example: Sendable {
        public let id: String
        public let shape: Shape
        public let sentence: String
        public let shows: String
        public let fits: String
        public let notFor: String
        public let borrow: String
        public let avoid: String
        public let diagram: CanvasDiagram
    }

    public static let rules = """
    How to draw a good one: \
    (1) Before any box, write one sentence to yourself: "Alex sees [one change], which explains [one relationship]". \
    A list of parts is not a change; if you cannot write the sentence, answer in words instead. \
    (2) Pick the shape of that change: \(Shape.allCases.map(\.rawValue).joined(separator: ", ")). The shape decides the layout. \
    Time spans, sizes and shares cannot be drawn here; put the number in a note. \
    (3) Call this tool with action "examples" and that shape (or "" for the list) and borrow from the nearest one or two before you draw. \
    (4) One idea per diagram, 3-8 boxes. A second idea is a second drawing later, not more boxes. \
    (5) Never draw the default map: a row of every component joined by arrows says what exists, not what happens. \
    (6) Label every line with what travels along it (a diff, an approval, a retry, JSON), never "calls" or "then". \
    Box labels are short nouns Alex would say; a note holds the one point that needs a sentence.
    """

    public static func examples(_ shape: Shape) -> [Example] { all.filter { $0.shape == shape } }

    public static func lookup(_ query: String) -> String {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let found: [Example]
        if key.isEmpty {
            found = []
        } else if let shape = Shape(rawValue: key) {
            found = examples(shape)
        } else {
            found = all.filter { $0.id == key }
        }
        guard !found.isEmpty else {
            let head = key.isEmpty ? "" : "No shape or example is called '\(key.prefix(40))'. "
            let shapes = Shape.allCases.map { "- \($0.rawValue): \($0.guide)" }.joined(separator: "\n")
            let list = all.map { "- \($0.id) (\($0.shape.rawValue)): \($0.sentence)" }.joined(separator: "\n")
            return head + "Shapes (pick one, then ask for it):\n\(shapes)\nExamples:\n\(list)"
        }
        return found.map(entry).joined(separator: "\n\n")
    }

    static func entry(_ example: Example) -> String {
        """
        Example \(example.id) (shape \(example.shape.rawValue): \(example.shape.guide))
        Sentence: \(example.sentence)
        Shows: \(example.shows)
        Fits: \(example.fits)
        Not for: \(example.notFor)
        Borrow: \(example.borrow)
        Avoid: \(example.avoid)
        Diagram (draw arguments): \(arguments(example.diagram))
        """
    }

    public static func arguments(_ diagram: CanvasDiagram) -> String {
        let object = wire(diagram)
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func wire(_ diagram: CanvasDiagram) -> [String: Any] {
        ["action": "draw", "example": "",
         "groups": diagram.groups.map { ["id": $0.id, "label": $0.label] },
         "boxes": diagram.boxes.map { ["id": $0.id, "label": $0.label, "group": $0.group ?? "", "kind": $0.kind ?? "",
                                       "style": $0.style?.rawValue ?? "box", "frame": $0.frame ?? ""] },
         "edges": diagram.edges.map { ["from": $0.from, "to": $0.to, "label": $0.label ?? ""] },
         "remove_boxes": [String](), "remove_edges": [[String: String]]()]
    }

    typealias Box = CanvasDiagram.Box
    typealias Edge = CanvasDiagram.Edge
    typealias Group = CanvasDiagram.Group

    public static let all: [Example] = [
        Example(
            id: "pr-path", shape: .flow,
            sentence: "Alex sees one request change hands from Darvis to GitHub, which explains the two gates it passes before main.",
            shows: "a coding job's path from Alex's words to a merged PR, stepping down a band each time it changes owner.",
            fits: "\"what happens after I ask for this\", a dispatch plan, any one thing moving through owners.",
            notFor: "several jobs at once (fan-out) or a step that repeats (loop).",
            borrow: "one group per owner, so a handoff is a step down; the line labels name what is handed over.",
            avoid: "a box per tool or file; listing CI checks one by one.",
            diagram: CanvasDiagram(
                groups: [Group(id: "darvis", label: "Darvis"), Group(id: "github", label: "GitHub")],
                boxes: [Box(id: "ask", label: "Alex의 말", group: "darvis"), Box(id: "job", label: "코딩 작업", group: "darvis", kind: "codex"),
                        Box(id: "pr", label: "PR", group: "github"), Box(id: "ci", label: "CI", group: "github"),
                        Box(id: "review", label: "교차 리뷰", group: "github"), Box(id: "main", label: "main", group: "github", kind: "branch")],
                edges: [Edge(from: "ask", to: "job", label: "할 일 한 줄"), Edge(from: "job", to: "pr", label: "커밋과 브랜치"),
                        Edge(from: "pr", to: "ci", label: "head 커밋"), Edge(from: "ci", to: "review", label: "초록"),
                        Edge(from: "review", to: "main", label: "막는 것 없음")])),
        Example(
            id: "approval-round-trip", shape: .roundTrip,
            sentence: "Alex sees a command wait for his answer, which explains that nothing runs until his yes comes back.",
            shows: "an approval as turns between Codex, Darvis and Alex, each turn a line crossing to the next party.",
            fits: "approvals, questions back to Alex, any ask-and-answer between two or three parties.",
            notFor: "one-way handoffs (flow) or more than three parties.",
            borrow: "a band per party in the order the first message travels; time runs left to right.",
            avoid: "drawing the answer as a second arrow between the same two boxes; one box per turn instead.",
            diagram: CanvasDiagram(
                groups: [Group(id: "codex", label: "Codex"), Group(id: "darvis", label: "Darvis"), Group(id: "alex", label: "Alex")],
                boxes: [Box(id: "asks", label: "명령 실행 요청", group: "codex"), Box(id: "card", label: "승인 카드", group: "darvis"),
                        Box(id: "decides", label: "허용 또는 거절", group: "alex"), Box(id: "answer", label: "결정 전달", group: "darvis"),
                        Box(id: "runs", label: "실행 또는 멈춤", group: "codex")],
                edges: [Edge(from: "asks", to: "card", label: "명령과 이유"), Edge(from: "card", to: "decides", label: "카드 한 장"),
                        Edge(from: "decides", to: "answer", label: "Alex의 답"), Edge(from: "answer", to: "runs", label: "허용·거절")])),
        Example(
            id: "call-to-bots", shape: .fanOut,
            sentence: "Alex sees one spoken request split across three bots, which explains where each part of the answer comes from.",
            shows: "a call routing work to bots and the results coming back into one reply.",
            fits: "parallel jobs, compare runs, a plan with independent parts.",
            notFor: "parts that depend on each other (flow) or a single job.",
            borrow: "the split box and the join box; every line out says what that worker gets, every line in what it returns.",
            avoid: "more than four workers; a line between workers when they never talk.",
            diagram: CanvasDiagram(
                boxes: [Box(id: "said", label: "통화 속 한 마디"), Box(id: "split", label: "Darvis가 나눔"),
                        Box(id: "architect", label: "설계자", kind: "bot"), Box(id: "coder", label: "코더", kind: "bot"),
                        Box(id: "scout", label: "리서치", kind: "bot"), Box(id: "reply", label: "한 줄 답")],
                edges: [Edge(from: "said", to: "split", label: "말 한 줄"), Edge(from: "split", to: "architect", label: "구조 질문"),
                        Edge(from: "split", to: "coder", label: "코딩 작업"), Edge(from: "split", to: "scout", label: "찾을 것"),
                        Edge(from: "architect", to: "reply", label: "구조도"), Edge(from: "coder", to: "reply", label: "PR"),
                        Edge(from: "scout", to: "reply", label: "출처 3개")])),
        Example(
            id: "cache-miss", shape: .branch,
            sentence: "Alex sees a request take the short or the long way, which explains why the first load is slow and the rest are fast.",
            shows: "a cache hit and miss: one question box, two labelled answers, the paths joining at the screen.",
            fits: "if/else behaviour, a fallback, a permission check, a cache.",
            notFor: "more than three outcomes (say them in words) or a repeat (loop).",
            borrow: "the question as a box label ending in ?, the answers as line labels.",
            avoid: "a separate box for \"yes\" and \"no\"; the line carries the answer.",
            diagram: CanvasDiagram(
                boxes: [Box(id: "asks", label: "화면이 값 요청"), Box(id: "cached", label: "캐시에 있나?"),
                        Box(id: "fast", label: "캐시 값"), Box(id: "board", label: "보드 API 읽고 캐시에 저장", kind: "api"),
                        Box(id: "shown", label: "화면에 표시", kind: "page")],
                edges: [Edge(from: "asks", to: "cached", label: "키"), Edge(from: "cached", to: "fast", label: "있음"),
                        Edge(from: "cached", to: "board", label: "없음"), Edge(from: "fast", to: "shown", label: "값 · 즉시"),
                        Edge(from: "board", to: "shown", label: "값 · 2초")])),
        Example(
            id: "retry-loop", shape: .loop,
            sentence: "Alex sees a failed step come back round to try again, which explains when it gives up and tells him.",
            shows: "a retry: the forward path, one line back labelled with why, two exits labelled with when it stops.",
            fits: "retries, review-and-fix rounds, polling until ready.",
            notFor: "a one-off failure (breakpoint) or steps that never repeat.",
            borrow: "the line back, its box sent last so it sits below the path and the line stays in sight; every exit labelled with its condition.",
            avoid: "unrolling the loop into try 1, try 2, try 3 boxes.",
            diagram: CanvasDiagram(
                boxes: [Box(id: "start", label: "작업 시작"), Box(id: "run", label: "실행"), Box(id: "check", label: "결과 확인"),
                        Box(id: "done", label: "끝"), Box(id: "tell", label: "멈추고 알림"), Box(id: "wait", label: "잠깐 쉼")],
                edges: [Edge(from: "start", to: "run", label: "할 일"), Edge(from: "run", to: "check", label: "결과"),
                        Edge(from: "check", to: "wait", label: "실패 · 3번 미만"), Edge(from: "check", to: "done", label: "성공"),
                        Edge(from: "check", to: "tell", label: "3번 실패"), Edge(from: "wait", to: "run", label: "다시 시도")])),
        Example(
            id: "card-backlog", shape: .queue,
            sentence: "Alex sees cards pile up between the writers and the runners, which explains why the waiting list grows.",
            shows: "a backlog: cards made faster than runners take them, with the rates on the lines.",
            fits: "a queue, a backlog, an inbox, anything that fills when one side is slower.",
            notFor: "one item's path (flow); exact counts over time (say them in words).",
            borrow: "the waiting box in the middle, rates as line labels, a note on what grows.",
            avoid: "one box per waiting card.",
            diagram: CanvasDiagram(
                boxes: [Box(id: "writers", label: "카드 쓰는 쪽"), Box(id: "ready", label: "준비된 카드", kind: "queue"),
                        Box(id: "runners", label: "러너 3대"), Box(id: "merged", label: "머지된 PR"),
                        Box(id: "why", label: "하루 10장이 들어오고 6장이 나가면 준비 칸이 하루 4장씩 길어져요.", style: .note)],
                edges: [Edge(from: "writers", to: "ready", label: "하루 10장"), Edge(from: "ready", to: "runners", label: "하루 6장"),
                        Edge(from: "runners", to: "merged", label: "PR")])),
        Example(
            id: "mac-holds-phone", shape: .inside,
            sentence: "Alex sees everything kept inside the Mac, which explains why the phone stops when the Mac is off.",
            shows: "what lives where: the Mac holds the records and sessions, the phone only views and asks.",
            fits: "where data lives, what runs on which machine, what a feature contains.",
            notFor: "the order things happen in (flow, round-trip).",
            borrow: "groups as the containers; only the lines that cross a wall.",
            avoid: "lines between parts in the same container.",
            diagram: CanvasDiagram(
                groups: [Group(id: "mac", label: "Mac · 전부 저장"), Group(id: "phone", label: "iPhone · 보기만")],
                boxes: [Box(id: "records", label: "작업 기록", group: "mac", kind: "store"), Box(id: "sessions", label: "코딩 세션", group: "mac"),
                        Box(id: "relay", label: "휴대폰 중계", group: "mac"), Box(id: "view", label: "작업 보기", group: "phone"),
                        Box(id: "voice", label: "말로 맡기기", group: "phone")],
                edges: [Edge(from: "relay", to: "view", label: "가린 기록"), Edge(from: "voice", to: "relay", label: "할 일")])),
        Example(
            id: "app-layers", shape: .layers,
            sentence: "Alex sees each layer of Darvis lean on the one below, which explains why a Core change reaches every screen.",
            shows: "the app's layers, top to bottom, each pointing at what it uses.",
            fits: "dependencies, which part a change touches, why something must change first.",
            notFor: "what happens at run time (flow) or more than four layers.",
            borrow: "one group per layer, the part Alex touches on top; lines point down only.",
            avoid: "every file or class; lines that go up.",
            diagram: CanvasDiagram(
                groups: [Group(id: "app", label: "Mac 앱"), Group(id: "screens", label: "화면"), Group(id: "host", label: "호스트"),
                         Group(id: "core", label: "Core")],
                boxes: [Box(id: "notch", label: "노치와 통화 창", group: "app"), Box(id: "views", label: "대화·캔버스 화면", group: "screens"),
                        Box(id: "tools", label: "대화 도구", group: "host"), Box(id: "sessions", label: "코딩 세션", group: "host"),
                        Box(id: "store", label: "작업 기록", group: "core", kind: "store")],
                edges: [Edge(from: "notch", to: "views", label: "창 상태"), Edge(from: "views", to: "tools", label: "Alex의 말"),
                        Edge(from: "tools", to: "sessions", label: "코딩 작업"), Edge(from: "sessions", to: "store", label: "단계·결과")])),
        Example(
            id: "gate-before-main", shape: .beforeAfter,
            sentence: "Alex sees a CI gate appear in front of main, which explains why a red PR no longer lands.",
            shows: "one change side by side: the same path now and after, differing in one box.",
            fits: "a proposed change, a fix, \"what does this PR change\".",
            notFor: "a change that touches everything (say it in words) or two unrelated changes.",
            borrow: "two groups with the same boxes in the same order; a note naming the one difference.",
            avoid: "redrawing parts that do not change.",
            diagram: CanvasDiagram(
                groups: [Group(id: "now", label: "지금"), Group(id: "after", label: "바뀐 뒤")],
                boxes: [Box(id: "now-pr", label: "PR", group: "now"), Box(id: "now-main", label: "main", group: "now", kind: "branch"),
                        Box(id: "after-pr", label: "PR", group: "after"), Box(id: "after-ci", label: "CI", group: "after"),
                        Box(id: "after-main", label: "main", group: "after", kind: "branch"),
                        Box(id: "diff", label: "바뀌는 것은 하나: main 앞에 CI가 서서 빨간 PR은 머지되지 않아요.", style: .note)],
                edges: [Edge(from: "now-pr", to: "now-main", label: "바로 머지"), Edge(from: "after-pr", to: "after-ci", label: "head 커밋"),
                        Edge(from: "after-ci", to: "after-main", label: "초록일 때만")])),
        Example(
            id: "approval-skipped", shape: .breakpoint,
            sentence: "Alex sees one line skip the approval card, which explains how a command ran before his yes.",
            shows: "the approval path as it should run, and below it what really ran, with a note on where the trace broke.",
            fits: "a bug, a failed run, a trace check that broke a rule.",
            notFor: "how it should work when nothing is wrong (flow, round-trip).",
            borrow: "the expected path in one band, what happened in the band below, the bad line labelled with what went wrong.",
            avoid: "drawing the whole system around the bug; a shortcut line drawn across the boxes it skips.",
            diagram: CanvasDiagram(
                groups: [Group(id: "rule", label: "규칙대로"), Group(id: "real", label: "실제로")],
                boxes: [Box(id: "asks", label: "Codex 명령 요청", group: "rule"), Box(id: "card", label: "승인 카드", group: "rule"),
                        Box(id: "yes", label: "Alex 허용", group: "rule"), Box(id: "runs", label: "명령 실행", group: "rule"),
                        Box(id: "ran", label: "명령 실행", group: "real"),
                        Box(id: "where", label: "trace 41줄: 카드가 뜨기 전에 실행됐어요. 승인 규칙이 여기서 깨져요.", group: "real", style: .note)],
                edges: [Edge(from: "asks", to: "card", label: "명령과 이유"), Edge(from: "card", to: "yes", label: "카드"),
                        Edge(from: "yes", to: "runs", label: "허용"), Edge(from: "asks", to: "ran", label: "카드 없이 실행"),
                        Edge(from: "ran", to: "where", label: "깨진 곳")]))
    ]
}
