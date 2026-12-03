import Foundation
import DarvisCore

public enum PreviewStage: String, CaseIterable, Sendable {
    case idle, running, result, browser, reader, product, question, approval, recovery, recovered, research
    case limitWait = "limit-wait"
    case conversationContext = "conversation-context", conversationRunning = "conversation-running"
    case taskSelection = "task-selection", taskSelectionPicker = "task-selection-picker"
    case taskSelectionStale = "task-selection-stale", taskSelectionEmpty = "task-selection-empty"
    case agentModesCodexPlan = "agent-modes-codex-plan", agentModesClaudeReview = "agent-modes-claude-review"
    case agentModesCodexBuild = "agent-modes-codex-build"
    case codexDraft = "codex-draft", codexFlow = "codex-flow", codexSummaryFailed = "codex-summary-failed"
    case researchPartial = "research-partial", researchFollowUp = "research-followup"
    case fileApproval = "file-approval", approvalLong = "approval-long", questionMany = "question-many"
    case irreversibleApproval = "irreversible-approval"
    case teamRun = "team-run"
    case chromeTab = "chrome-tab", productMissing = "product-missing"
    case missionQueued = "mission-queued", missionRunning = "mission-running", missionCompleted = "mission-completed"
    case missionCancelled = "mission-cancelled", missionFailed = "mission-failed"
    case missionRunningSix = "mission-running-six", missionRunningWorst = "mission-running-worst"
    case missionPaused = "mission-paused"
}

extension DarvisViewModel {
    package var reachesMac: Bool { isConnected && !isDemo }

    package var showsDisconnected: Bool { !isConnected && !isDemo }

    package static func missionPreview(_ stage: String) -> TaskRecord {
        let goal = "AI 비서가 필요한 창업자 다섯 명을 찾아서 표로 정리하고 인사 초안도 써 줘"
        let prompt = "임무: \(goal)"
        let now = Date()
        let examples: [MissionRow] = [
            .init(id: 1, cells: ["김하늘 · 예시", "Ledger 예시", "메일 정리에 하루 한 시간을 쓴다고 적었어요"], sourceURL: "https://example.com/posts/ledger"),
            .init(id: 2, cells: ["박도윤 · 예시", "Loop 예시", "고객 문의 답장이 계속 밀린다고 했어요"], sourceURL: "https://example.org/thread/42"),
            .init(id: 3, cells: ["이서연 · 예시", "North 예시", "비서 채용 공고를 새로 올렸어요"], sourceURL: "https://example.net/jobs/7"),
            .init(id: 4, cells: ["최지우 · 예시", "Quill 예시", "일정 조율이 가장 번거롭다고 했어요"], sourceURL: "https://example.com/posts/quill"),
            .init(id: 5, cells: ["정민준 · 예시", "Harbor 예시", "주간 보고서 정리를 줄이고 싶다고 적었어요"], sourceURL: "https://example.org/thread/77")
        ]
        let steps: [MissionStep] = [
            .init(at: now.addingTimeInterval(-410), text: "웹 검색"),
            .init(at: now.addingTimeInterval(-380), text: "메일 정리 고민을 적은 글 확인", url: "https://example.com/posts/ledger"),
            .init(at: now.addingTimeInterval(-300), text: "찾음: 김하늘 · 예시", url: "https://example.com/posts/ledger"),
            .init(at: now.addingTimeInterval(-220), text: "고객 응대 스레드 확인", url: "https://example.org/thread/42"),
            .init(at: now.addingTimeInterval(-150), text: "찾음: 박도윤 · 예시", url: "https://example.org/thread/42"),
            .init(at: now.addingTimeInterval(-90), text: "채용 공고 확인", url: "https://example.net/jobs/7"),
            .init(at: now.addingTimeInterval(-40), text: "찾음: 이서연 · 예시", url: "https://example.net/jobs/7")
        ]
        let message = ConversationMessage(role: .user, text: prompt, createdAt: now.addingTimeInterval(-420))
        var record = TaskRecord(kind: .mission, title: goal, prompt: prompt, target: "Chrome", status: .queued,
                                messages: [message], progress: "임무를 준비하고 있어요", createdAt: now.addingTimeInterval(-420))
        guard stage != "mission-queued" else { return record }
        var state = MissionState(goal: goal, browser: "chrome", columns: ["이름", "회사", "한 말"], rows: Array(examples.prefix(3)),
                                 steps: steps, narration: "example.net 채용 글에서 세 번째 후보를 확인했어요", pagesOpened: 4)
        record.status = .running
        record.progress = "3개 찾았어요" // copy:fixture
        switch stage {
        case "mission-completed":
            state.browser = "public"
            state.steps.insert(.init(at: now.addingTimeInterval(-415), text: "Chrome 임무 허용이 꺼져 있어 로그인 없이 공개 웹만 읽어요"), at: 0)
            state.rows = examples
            state.pagesOpened = 7
            state.narration = "다섯 명을 모두 찾았어요" // copy:fixture
            state.drafts = [
                .init(row: 1, recipient: "김하늘 · 예시", channel: "X 메시지", url: "https://example.com/posts/ledger",
                      text: "안녕하세요 하늘님, 메일 정리에 하루 한 시간을 쓰신다는 글을 읽었어요. 그 시간을 줄이는 방법을 짧게 이야기 나눠 볼 수 있을까요? (화면 예시)"),
                .init(row: 2, recipient: "박도윤 · 예시", channel: "LinkedIn 메시지",
                      text: "도윤님, 고객 문의 답장이 밀린다는 글을 봤어요. 비슷한 고민을 덜어 준 사례가 있어 공유드리고 싶어요. (화면 예시)")
            ]
            state.csvPath = "/tmp/darvis-mission-preview.csv"
            record.status = .completed
            record.progress = "임무를 마쳤어요" // copy:fixture
            record.result = "예시 사이트 일곱 곳을 읽고 후보 다섯 명을 표에 적었어요. 인사 초안 두 개도 만들어 뒀어요." // copy:fixture
            record.messages.append(.init(role: .assistant, text: record.result ?? ""))
        case "mission-paused":
            state.needsPerson = MissionState.loginNeeded
            state.addStep(.init(at: now.addingTimeInterval(-20), text: "로그인 필요 · 멈춤")) // copy:fixture
            state.narration = nil
            record.progress = "로그인 필요 · 멈춤" // copy:fixture
        case "mission-cancelled":
            state.rows = Array(examples.prefix(2))
            state.narration = "example.org 스레드를 읽고 있어요" // copy:fixture
            record.status = .cancelled
            record.progress = "임무를 멈췄어요" // copy:fixture
            record.result = "임무를 멈췄어요. 여기까지 찾은 내용은 표에 남아 있어요." // copy:fixture
        case "mission-failed":
            state.rows = Array(examples.prefix(1))
            record.status = .failed
            record.progress = "임무를 끝내지 못했어요" // copy:fixture
            record.error = "15분 안에 끝내지 못했어요. 여기까지 찾은 내용은 표에 남아 있어요. (화면 예시)" // copy:fixture
        default:
            break
        }
        if stage == "mission-running-six" || stage == "mission-running-worst" {
            let added = ["채널", "날짜", "메모"]
            state.columns += added
            let filler = stage == "mission-running-worst" ? String(repeating: "가", count: MissionState.maximumCellLength) : "예시"
            state.rows = state.rows.map { row in
                MissionRow(id: row.id, cells: row.cells + added.map { _ in filler }, sourceURL: row.sourceURL, quote: row.quote)
            }
            if stage == "mission-running-worst" {
                let sample = state.rows[0]
                state.rows = (1...MissionState.maximumRows).map { id in
                    MissionRow(id: id, cells: sample.cells.map { _ in filler }, sourceURL: sample.sourceURL, quote: sample.quote)
                }
            }
        }
        record.mission = state
        return record
    }

    nonisolated static func namesScreen(_ text: String) -> Bool {
        text.range(of: #"화면|스크린|사이드바|(?:^|\s)앱|어플|창(?:을|에|의|이|\s)|윈도우|띄워|가리켜|클릭|\b(?:screen|app|window|sidebar)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    public func loadDemo() { loadPreview(.result) }

    public func loadPreview(_ stage: PreviewStage) { loadPreview(stage.rawValue) }

    public func loadPreview(_ stage: String) {
        resetVoiceReplies()
        abandonResultTimings()
        connectionGeneration += 1
        refreshTask?.cancel()
        isRefreshing = false
        stopListening()
        isDemo = true
        busy = .idle
        isConnected = false
        connectionLabel = "화면 미리보기"
        errorMessage = nil
        draft = ""
        followUpTaskID = nil
        recentConversationID = nil
        lastSubmittedTaskID = nil
        messages = []
        showTaskPicker = false
        tasks = []
        guard stage != "idle" else { return }
        if stage.hasPrefix("conversation-context") {
            let other = TaskRecord(kind: .conversation, title: "회의 준비", prompt: "회의 준비를 도와줘", target: "Darvis",
                                   status: .completed, result: "화면 예시입니다.")
            let recent = TaskRecord(kind: .conversation, title: "영어 인사 번역", prompt: "Hello, how are you?를 한국어로 번역해 줘", target: "Darvis",
                                    status: .completed, progress: "Mac에서 답변했어요",
                                    result: "안녕하세요, 어떻게 지내세요?\n\n화면 구성을 확인하기 위한 예시 답변입니다. 실제 요청을 보내지 않았습니다.")
            tasks = [other, recent]
            recentConversationID = recent.id
            showTaskPicker = stage.contains("picker")
            return
        }
        if stage.hasPrefix("task-selection") {
            projectPath = "/Projects/Darvis"
            showTaskPicker = stage.contains("picker") || stage.contains("empty")
            guard !stage.contains("empty") else { return }
            let now = Date()
            let thread = UUID().uuidString
            let earlier = TaskRecord(kind: .codex, title: "이전 로그인 조사", prompt: "로그인 오류를 조사해 줘", target: "Codex",
                projectPath: projectPath, status: .completed, createdAt: now.addingTimeInterval(-500), threadID: thread)
            var selected = TaskRecord(kind: .codex, title: "로그인 오류 조사", prompt: "로그인 오류를 조사해 줘", target: "Codex",
                projectPath: projectPath, status: .completed, progress: "실제 실행이 없는 화면 예시예요",
                result: "화면 예시입니다. 선택한 작업에 이어서 글이나 음성으로 지시할 수 있어요.",
                createdAt: now.addingTimeInterval(-300), updatedAt: now.addingTimeInterval(-240), threadID: thread)
            selected.parentTaskID = earlier.id
            let other = TaskRecord(kind: .codex, title: "테스트 정리", prompt: "테스트를 정리해 줘", target: "Codex",
                projectPath: projectPath, status: .completed, progress: "실제 실행이 없는 화면 예시예요",
                createdAt: now.addingTimeInterval(-400), threadID: UUID().uuidString)
            let running = TaskRecord(kind: .codex, title: "검색 화면 개선", prompt: "검색 화면을 정리해 줘", target: "Codex",
                projectPath: "/Projects/DirectorCanvas", status: .running, progress: "진행 상태를 보여 주는 화면 예시예요",
                createdAt: now.addingTimeInterval(-200), threadID: UUID().uuidString)
            tasks = [earlier, other, selected, running]
            followUpTaskID = stage.contains("stale") ? earlier.id : selected.id
            draft = showTaskPicker ? "" : "같은 문제의 테스트도 추가해 줘"
            return
        }
        if stage.hasPrefix("agent-modes-") {
            let claude = stage.contains("claude")
            let mode: AgentMode = stage.hasSuffix("plan") ? .plan : stage.hasSuffix("review") ? .review : .build
            let words: (original: String, text: String) = switch mode {
            case .plan: ("코덱스한테 계획 모드로 로그인 버그 고칠 방법 정리해", "로그인 버그 고칠 방법 정리해")
            case .review: ("클로드한테 리뷰 모드로 Sources/Auth/Session.swift 봐줘", "Sources/Auth/Session.swift 봐줘")
            case .build: ("코덱스한테 README에 설치 방법 추가해", "README에 설치 방법 추가해")
            }
            projectPath = "/Projects/Darvis"
            let agent: CodingAgent = claude ? .claude : .codex
            var request = TaskRequest(kind: agent.taskKind, prompt: words.text, target: agent.title, projectPath: projectPath)
            request.agentMode = AgentMode.stored(mode.rawValue)?.rawValue
            codingPrompt = .ready(.init(request: request, prepared: .init(original: words.original, text: words.text, note: "화면 예시예요. 실제로 보내지 않습니다."), // copy:fixture
                                        preparationID: nil, speaksReply: false))
            codexPromptText = words.text
            codexPromptMode = mode
            return
        }
        if stage == "team-run" {
            let now = Date()
            projectPath = "/Projects/Darvis"
            var record = TaskRecord(kind: .codex, title: "저장 경합 고치기", prompt: "작업 저장이 두 번 겹칠 때 하나만 남게 고쳐 줘", target: "Codex", // copy:fixture
                projectPath: projectPath, status: .completed, progress: "화면 예시", // copy:fixture
                result: "화면 예시입니다. 테스트 두 개를 먼저 쓰고 저장 순서를 고쳤어요.", createdAt: now.addingTimeInterval(-420)) // copy:fixture
            record.threadID = UUID().uuidString
            record.agentOutcome = .succeeded
            record.crossReview = CrossReviewState(state: .findings)
            record.teamRun = TeamRunState(attack: .done, cases: "A1 [race] 예시", fix: .pending) // copy:fixture
            record.stepSummary = AgentStepSummary(count: 14, added: 42, removed: 7, finishedAt: now.addingTimeInterval(-120))
            tasks = [record]
            return
        }
        if stage == "keep-going-cap" {
            projectPath = "/Projects/Darvis"
            var record = TaskRecord(kind: .codex, title: "리팩터 3단계", prompt: "리팩터 3단계 진행해 줘", target: "Codex", // copy:fixture
                projectPath: projectPath, status: .completed, progress: KeepGoing.Reason.capReached.shownLine ?? "",
                result: "화면 예시입니다. 2단계까지 끝냈어요. 3단계도 이어서 할까요?") // copy:fixture
            record.threadID = UUID().uuidString
            record.keepGoing = KeepGoingMark(stopped: .capReached)
            tasks = [record]
            return
        }
        if stage.hasPrefix("codex-") {
            let original = "로그인 오류를 조사해 줘. 수정 전에 원인부터 알려 줘."
            let prepared = CodexPromptParts.joined(original: original, reference: "Darvis 프로젝트의 로그인 오류 원인과 관련 코드를 조사해 주세요. 확인한 근거와 아직 확인하지 못한 점을 나누어 설명해 주세요. 파일은 수정하지 마세요.") // copy:fixture
            projectPath = "/Projects/Darvis"
            codingPrompt = .ready(.init(
                request: .init(kind: .codex, prompt: original, target: "Codex", projectPath: projectPath),
                prepared: .init(original: original, text: prepared, model: "로컬 모델 · 화면 예시"),
                preparationID: nil, speaksReply: false))
            codexPromptText = prepared
            if stage == "codex-draft" { return }
            let message = ConversationMessage(role: .user, text: original)
            var record = TaskRecord(kind: .codex, title: "로그인 오류 조사", prompt: prepared, target: "Codex",
                status: .completed, messages: [message], progress: "실제 코드를 조사하지 않은 화면 예시예요",
                result: "화면 구성을 확인하기 위한 예시 답변입니다. 실제 파일을 읽거나 수정하지 않았습니다.\n\n실제 작업에서는 Codex의 최종 답변 전체가 이곳에 보존됩니다. 요약에서 생략된 설명과 확인하지 못한 점도 원문에서 읽을 수 있습니다.")
            record.projectPath = projectPath
            record.threadID = UUID().uuidString
            record.codexPrompt = codexDraft
            record.codexSummary = stage == "codex-summary-failed"
                ? .init(state: .unavailable, note: "로컬 요약을 만들지 못했어요. 아래에서 답변 원문을 읽을 수 있어요.")
                : .init(state: .ready, text: "화면 예시입니다. 실제 코드 조사·수정·검증은 하지 않았어요. 완료한 작업은 이곳에서 요약과 원문으로 읽을 수 있어요.", model: "로컬 모델 · 화면 예시")
            tasks = [record]; messages = [message]
            return
        }
        if stage == "research" || stage == "research-partial" || stage == "research-followup" {
            let partial = stage == "research-partial"
            let prompt = "조용한 키보드 검색해서 비교해 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            let quote = "Quiet keys. Bluetooth connection."
            let points = [ResearchPoint(label: "소음", value: "조용한 키를 사용해요.", quote: "Quiet keys."),  // copy:fixture
                          ResearchPoint(label: "연결", value: "Bluetooth 연결을 지원해요.", quote: "Bluetooth connection.")]  // copy:fixture
            let first = ResearchSource(name: "후보 A · 화면 예시", sourceURL: URL(string: "https://example.com/a")!, points: points,
                                       page: .init(title: "후보 A 소개 · 예시", sourceURL: URL(string: "https://example.com/a")!, text: quote))
            let second = ResearchSource(name: "후보 B · 화면 예시", sourceURL: URL(string: "https://example.com/b")!, points: partial ? [] : points,
                                        page: partial ? nil : .init(title: "후보 B 소개 · 예시", sourceURL: URL(string: "https://example.com/b")!, text: quote),
                                        issue: partial ? "이 페이지에서 근거 문구를 찾지 못했어요." : nil)
            var task = TaskRecord(kind: .research, title: "키보드 비교", prompt: prompt, target: "공개 웹",
                                  status: partial ? .failed : .completed, messages: [message], progress: "실제 검색이 아닌 화면 예시예요")
            task.research = .init(summary: partial ? nil : "후보 둘 모두 조용한 키와 Bluetooth 연결을 제공해요. 크기와 가격은 원문에서 더 확인해 주세요.", // copy:fixture
                                  candidates: [first, second], caveats: ["가격과 재고는 확인하지 않았어요."])
            tasks = [task]; messages = [message]
            if stage == "research-followup" {
                let question = "두 번째 제품의 연결 방식을 더 알아봐"
                let nextMessage = ConversationMessage(role: .user, text: question)
                var next = TaskRecord(kind: .research, title: question, prompt: question, target: "공개 웹", status: .completed,
                                      messages: [nextMessage], progress: "실제 검색이 아닌 화면 예시예요")
                next.parentTaskID = task.id
                next.research = .init(summary: "후보 B의 소개 페이지에는 Bluetooth 연결을 지원한다고 나와 있어요. 유선 연결 여부는 읽은 글에서 확인하지 못했어요.", candidates: [second], // copy:fixture
                                     caveats: ["가격·재고·구매 가능 여부는 검증하지 않았어요."], engine: "로컬 모델 · 화면 예시", isFollowUp: true)
                tasks.append(next); messages.append(nextMessage)
            }
            return
        }
        if stage == "approval" || stage == "file-approval" || stage == "approval-long" {
            let file = stage == "file-approval"
            let prompt = file ? "README의 오타를 수정해 줘" : "이 프로젝트의 검사를 돌려 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            var record = TaskRecord(kind: .codex, title: file ? "README 수정" : "프로젝트 검사", prompt: prompt, target: "Codex",
                                    status: .awaitingApproval, messages: [message], progress: "실제 명령을 실행하지 않는 화면 예시예요")
            record.pendingApproval = file
                ? .init(kind: .fileChange, files: [.init(path: "/Projects/Darvis/README.md", operation: "update", diff: "@@ -1 +1 @@\n-Darvsi\n+Darvis")])
                : .init(kind: .command,
                        command: stage == "approval-long" ? ApprovalCommandLayout.trailingPipeFixture : "swift test",
                        cwd: "/Projects/Darvis", reason: "변경한 코드의 검사를 실행하려고 해요.")
            tasks = [record]; messages = [message]
            return
        }
        if stage == "irreversible-approval" {
            let prompt = "아침 요약 루틴 지워 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            var record = TaskRecord(kind: .conversation, title: "루틴 지우기", prompt: prompt, target: "Darvis",
                                    status: .awaitingApproval, messages: [message], progress: "실제로 지우지 않는 화면 예시예요") // copy:fixture
            var card = CodexApprovalRequest(kind: .browser, command: "루틴 지우기: 매일 08:00 · 아침 요약 · 노치로 알려요", cwd: "Darvis 루틴", // copy:fixture
                                            reason: "되돌릴 수 없어요 · 요청: \u{201C}\(prompt)\u{201D}") // copy:fixture
            card.irreversible = "delete_routine"
            record.pendingApproval = card
            tasks = [record]; messages = [message]
            return
        }
        if stage == "limit-wait" {
            let prompt = "설정 화면 검색을 고쳐 줘" // copy:fixture
            let message = ConversationMessage(role: .user, text: prompt)
            let reset = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: Date()) ?? Date()
            var record = TaskRecord(kind: .claude, title: "설정 검색 수정", prompt: prompt, target: "Claude Code", // copy:fixture
                                    status: .failed, messages: [message], progress: "검색 색인 고치는 중") // copy:fixture
            record.error = UsageLimitStop.line(.claude, resetsAt: reset)
            record.usageLimitResetAt = reset
            record.threadID = "preview-session"
            tasks = [record]; messages = [message]
            return
        }
        if stage == "recovery" || stage == "recovered" {
            let restored = stage == "recovered"
            let prompt = "음성 입력 문제를 조사해 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            var record = TaskRecord(kind: .codex, title: "음성 입력 문제 조사", prompt: prompt, target: "Codex",
                                    status: restored ? .completed : .unknown, messages: [message],
                                    progress: restored ? "저장된 결과를 복원했어요" : TaskStore.restartQuestionLine("마이크 권한 팝업을 다시 띄워 볼까요?"), // copy:fixture
                                    result: restored ? "복원된 결과를 보여 주는 화면 예시입니다. 실제 Codex를 실행하지 않았어요." : nil)
            record.threadID = "preview-thread"; record.turnID = "preview-turn"
            if restored { record.recoveryCheckedAt = Date() }
            tasks = [record]; messages = [message]
            return
        }
        if stage == "question-yesno" {
            let prompt = "음성 입력 문제를 고쳐 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            var record = TaskRecord(kind: .codex, title: "음성 입력 문제 수정", prompt: prompt, target: "Codex",
                                    status: .awaitingInput, messages: [message], progress: "질문 화면 예시예요. 실제 요청은 보내지 않습니다.")
            record.pendingInput = CodexInputRequest(questions: [.init(id: "pr", header: "PR", // copy:fixture
                question: "고친 내용을 커밋했어요. 이 브랜치로 PR 열까요?", options: [], allowsFreeText: true)], isBlocking: true) // copy:fixture
            tasks = [record]; messages = [message]
            return
        }
        if stage == "question" || stage == "question-many" {
            let prompt = "음성 입력 문제를 조사해 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            let many = stage == "question-many"
            let options = many
                ? [CodexInputOption(label: "Mac notch", description: "노치 패널"),
                   .init(label: "Mac call window", description: "통화 창"),
                   .init(label: "iPhone portrait", description: "아이폰 세로"),
                   .init(label: "iPhone landscape", description: "아이폰 가로"),
                   .init(label: "Widget small", description: "작은 위젯"),
                   .init(label: "Widget medium", description: "중간 위젯"),
                   .init(label: "Phone relay", description: "휴대폰 릴레이"),
                   .init(label: "Guest build", description: "게스트 빌드")]
                : [CodexInputOption(label: "Mac", description: "Mac 앱과 단축키를 확인해요"),  // copy:fixture
                   .init(label: "iPhone", description: "휴대폰의 음성 입력을 확인해요"),  // copy:fixture
                   .init(label: "둘 다", description: "공통 음성 입력 코드를 확인해요")]  // copy:fixture
            var record = TaskRecord(kind: .codex, title: "음성 입력 문제 조사", prompt: prompt, target: "Codex",
                                    status: .awaitingInput, messages: [message], progress: "질문 화면 예시예요. 실제 요청은 보내지 않습니다.")
            record.pendingInput = CodexInputRequest(questions: [.init(id: "device", header: "기기", // copy:fixture
                question: many ? "어느 화면에 이 변경을 넣을까요?" : "어느 기기에서 문제가 생기나요?",
                options: options, allowsFreeText: true)], isBlocking: true)
            tasks = [record]; messages = [message]
            return
        }
        if ["reader", "chrome-tab", "product", "product-missing"].contains(stage) {
            let isChrome = stage != "reader"
            let prompt = isChrome ? "크롬 현재 탭 읽어 줘" : "https://example.com 읽어 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            var record = TaskRecord(kind: isChrome ? .readChromeTab : .readPage, title: "페이지 읽기", prompt: prompt, target: isChrome ? "Chrome" : "공개 웹",
                                    status: .completed, messages: [message], progress: "실제 페이지를 읽지 않은 화면 예시예요")
            record.pageURL = URL(string: "https://example.com")!
            record.page = WebPageContent(title: "Example Domain", sourceURL: record.pageURL!,
                                         text: "This domain is for use in documentation examples without needing permission. Avoid use in operations.")
            if stage.hasPrefix("product") {
                let missing = stage == "product-missing"
                record.page = WebPageContent(title: "Keychron K3", sourceURL: URL(string: "https://www.keychron.com/products/keychron-k3-wireless-mechanical-keyboard")!,
                    text: "화면 확인용 상품 예시입니다. 실제 탭을 읽은 결과가 아닙니다.",
                    product: ProductSnapshot(title: "Keychron K3 Ultra-slim Wireless Mechanical Keyboard (Version 2)",
                        displayedPrice: missing ? nil : "$84.99", availabilityText: missing ? nil : "Sold out",
                        options: missing ? [] : [.init(name: "Version", value: "White Backlight"),
                            .init(name: "Switch Type", value: "Low Profile Gateron Mechanical"), .init(name: "Switch Option", value: "Red")]))
                record.pageURL = record.page?.sourceURL
            }
            tasks = [record]; messages = [message]
            return
        }
        if stage.hasPrefix("mission") {
            let record = Self.missionPreview(stage)
            tasks = [record]; messages = record.messages
            return
        }
        if stage == "conversation-running" {
            let now = Date()
            let first = ConversationMessage(role: .user, text: "오늘 서울 날씨 어때?", createdAt: now.addingTimeInterval(-60))
            var done = TaskRecord(kind: .conversation, title: "서울 날씨", prompt: first.text, target: "Darvis", status: .completed,
                                  messages: [first], progress: "Mac에서 답변했어요",
                                  result: "화면 예시예요. 오늘 서울은 맑고 낮 최고 22도예요. 저녁엔 조금 쌀쌀하니 겉옷을 챙기세요.",
                                  createdAt: now.addingTimeInterval(-60))
            done.answeredBy = AnswerSource(model: "claude", requested: "claude")
            let second = ConversationMessage(role: .user, text: "내일 우산 챙겨야 돼?", createdAt: now)
            var running = TaskRecord(kind: .conversation, title: "내일 비", prompt: second.text, target: "Darvis", status: .running,
                                     messages: [second], progress: "날씨를 찾아보고 있어요", createdAt: now)
            running.activity = "검색 중"
            tasks = [done, running]; messages = [first, second]
            recentConversationID = done.id
            return
        }
        if stage == "browser" {
            let prompt = "크롬에서 무선 키보드 검색해 줘"
            let message = ConversationMessage(role: .user, text: prompt)
            var record = TaskRecord(kind: .browser, title: "무선 키보드 검색", prompt: prompt, target: "Chrome",
                                    status: .completed, messages: [message], progress: "브라우저에 전달한 상태의 예시예요",
                                    result: "실제 브라우저를 열지 않은 화면 예시입니다.")
            record.browserAction = BrowserAction(browser: .chrome, operation: .search, value: "무선 키보드")
            tasks = [record]; messages = [message]
            return
        }
        let prompt = "Darvis 프로젝트의 로그인 오류를 조사해 줘. 수정 전에 원인부터 알려줘."
        let message = ConversationMessage(id: UUID(), role: .user, text: prompt, createdAt: Date())
        var record = TaskRecord(id: UUID(), requestID: UUID(), kind: .codex, title: "로그인 오류 조사", prompt: prompt, target: "Codex")
        record.messages = [message]
        record.status = stage == "running" ? .running : .completed
        record.progress = stage == "running" ? "관련 코드를 확인하고 있어요" : "결과를 읽고 다음 지시를 보낼 수 있어요" // copy:fixture
        if stage != "running" {
            record.result = "이것은 화면 구성을 확인하기 위한 예시 결과입니다. 실제 코드를 조사하지 않았어요.\n\n작업이 끝나면 이 자리에 원인과 확인한 근거가 표시됩니다. 긴 답변은 스크롤해서 읽고 같은 작업에 추가 지시를 보낼 수 있어요." // copy:fixture
        }
        tasks = [record]
        messages = [message]
    }

    public func clearDemo() {
        connectionGeneration += 1
        isDemo = false
        guideLook = false
        tasks = []
        messages = []
        connectionLabel = client == nil ? "연결되지 않음" : configuredLabel
        errorMessage = nil
        refresh()
    }

}
