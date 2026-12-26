import SwiftUI
import DarvisCore
import DarvisUI

extension SettingsPage {
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .call: "phone"
        case .agents: "terminal"
        case .routines: "clock.arrow.circlepath"
        case .triggers: "bolt.horizontal"
        case .look: "circle.lefthalf.filled"
        case .voice: "waveform"
        case .shortcuts: "keyboard"
        case .models: "cpu"
        case .connections: "network"
        case .machines: "desktopcomputer"
        case .permissions: "lock.shield"
        case .about: "info.circle"
        }
    }
    static let alexOnly: Set<SettingsPage> = [.routines, .triggers]
    static var visible: [SettingsPage] { DarvisProfile.isGuest ? allCases.filter { !alexOnly.contains($0) } : allCases }
}

enum SettingsRowTitle {
    static let minimizeIdle = "마우스를 올리기 전에는 작게 표시"
    static let notchBubbles = "노치 알림"
    static let bubbleBar = "알림을 누르면 노치에서 바로 처리"
    static let answerStrip = "접힌 노치에 답 한 줄"
    static let resultCard = "작업이 끝나면 결과 카드"
    static let resultCardMode = "결과 카드"
    static let agentLiveLine = "일하는 동안 노치"
    static let workerChips = "노치 작업 표시"
    static let hideInFullscreen = "전체 화면에서 노치 숨기기"
    static let homeOnWake = "깨어나면 홈 보기"
    static let callWindow = "통화 창"
    static let agentWorkMode = "에이전트 작업 모드"
    static let agentDetail = "작업 과정 자세히 보기"
    static let signalWatch = "반복 실패를 Dasks 카드로 남기기"
    static let teamRun = "팀으로 만들기"
    static let glassIntensity = "유리 레벨"
    static let characterColor = "캐릭터 색"
    static let hideFromCapture = "화면 캡처에서 노치 숨기기"
    static let speechRecognition = "음성 인식"
    static let listeningLanguages = "알아들을 언어"
    static let replyByVoice = "음성으로 답하기"
    static let speakOpeningOnly = "긴 답은 앞부분만 말하기"
    static let koreanVoice = "한국어 목소리"
    static let englishVoice = "영어 목소리"
    static let cloudVoice = "외부 목소리"
    static let conversationModel = "대화 모델"
    static let codingTool = "코딩 기본 도구"
    static let phoneSharing = "휴대폰 연결"
    static let localAsk = "스크립트 맡기기"
    static let agentInbox = "에이전트 세션"
    static let approvalRules = "자동 허용 규칙"
    static let autoUpdate = "자동 업데이트"
    static let machines = "컴퓨터"
    static let contextShare = "지금 화면을 함께 보내기"
    static let calendar = "캘린더"
    static let usageGuide = "사용 가이드"
    static let onboarding = "처음 설정 안내"
    static let aboutMe = "나에 대해"
    static let learnFromWork = "작업 기록으로 나를 알려 주기"
    static let callStyle = "통화 창 모양"
    static let keepAwake = "에이전트 작업 중 잠자기 막기"
    static let goals = "목표"
    static let routineList = "루틴 목록"
    static let routineRuns = "최근 실행"
    static let triggerList = "트리거 목록"
    static let triggerLog = "트리거 기록"
    static let notchLookPerDisplay = "화면별 노치 모양"
    static let restoreDefaults = "기본값으로"
    static let talkShortcut = "말하기"
    static let pointShortcut = "가리키며 말하기"
    static let dictationShortcut = "받아쓰기"
    static let dictationStyle = "받아쓰기 문체"
    static let textGrabShortcut = "화면 글자 복사"
    static let thoughtShortcut = "생각 녹음"
    static let agentConnect = "에이전트 연결"
    static let healthCheck = "전체 점검"
    static let connectionStatus = "연결 상태"
    static let searchAndLaunch = "검색과 앱 실행"
    static let microphone = "마이크"
    static let accessibility = "손쉬운 사용"
    static let screenRecording = "화면 기록"
    static let version = "버전"
    static let releaseNotes = "이번 설치에서 바뀐 것"
    static let callRecall = "지난 통화 이어 듣기"
    static let cortexAutoRoute = "자동 모델 선택 (Cortex)"
    static let cortex = "Cortex"
    static let remoteAgent = "원격 에이전트 실행"
    static let acpWorkers = "ACP 에이전트"
    static let windowSuggest = "창 정렬 제안"
    static let weatherCity = "기본 날씨 도시"
    static let traceRecording = "실행 기록 (Trace)"
}

struct SettingsRowName {
    let screen: String
    let spoken: String
    var index: String?
    var indexTitle: String { index ?? screen }
}

enum SettingsRowNames {
    static let externalMonitor = SettingsRowName(screen: "외부 모니터", spoken: "외부 모니터에 노치")
    static let callShareScreen = SettingsRowName(screen: "화면 같이 보기", spoken: "통화 중 화면 같이 보기")
    static let callVoice = SettingsRowName(screen: "통화 음성", spoken: "통화 음성을 xAI 실시간(Grok)으로")
    static let callVoiceOnVoicePage = SettingsRowName(screen: "통화에서 듣고 말하기", spoken: callVoice.spoken)
    static let callAddressee = SettingsRowName(screen: "말 가려듣기", spoken: "통화 중 말 가려듣기")
    static let callAddresseeUnsure = SettingsRowName(screen: "애매할 때", spoken: "말 가려듣기에서 애매할 때")
    static let callAddresseeShowIgnored = SettingsRowName(screen: "무시한 말 보이기", spoken: "통화 중 무시한 말 보이기")
    static let cloudVoiceService = SettingsRowName(screen: "서비스", spoken: "외부 목소리 서비스")
    static let localModel = SettingsRowName(screen: "쓸 로컬 모델", spoken: "쓸 로컬 모델", index: "로컬 모델")
    static let deepReasoning = SettingsRowName(screen: "답하는 방식", spoken: "깊게 답하기")
    static let darvisSelf = SettingsRowName(screen: "본체로 이어 대화", spoken: "본체 대화", index: "본체로 이어 대화")
    static let chromeRegistration = SettingsRowName(screen: "Chrome 탭 읽기·클릭·입력", spoken: "Chrome 연결")
    static let codingProjectFolder = SettingsRowName(screen: "코딩 작업 프로젝트", spoken: "코딩 작업 프로젝트 폴더")
    static let dasksBoard = SettingsRowName(screen: "Dasks 보드", spoken: "Dasks 보드 주소·로그인")
}

struct SettingsIndexEntry: Identifiable, Hashable {
    let page: SettingsPage
    let title: String
    let keywords: String
    let source: Source
    var id: String { page.rawValue + "/" + title }

    struct Source: Hashable {
        let settings: [String]
        static func setting(_ ids: String...) -> Source { Source(settings: ids) }
        static let pageOnly = Source(settings: [])
    }

    init(page: SettingsPage, title: String, keywords: String, _ source: Source) {
        self.page = page; self.title = title; self.keywords = keywords; self.source = source
    }

    static let all: [SettingsIndexEntry] = {
        var entries: [SettingsIndexEntry] = [
        .init(page: .general, title: SettingsRowTitle.minimizeIdle, keywords: "노치 동작 작게 최소화 조작부 마우스 호버", .setting("minimize_when_idle")),
        .init(page: .general, title: SettingsRowTitle.notchBubbles, keywords: "알림 옆 방울 Claude Codex 일하는 확인 필요 메뉴 막대", .setting("notch_bubbles")),
        .init(page: .general, title: SettingsRowTitle.bubbleBar, keywords: "알림 방울 방울을 조작 막대 허용 거절 멈춤 바로 처리 노치 승인 실행 확인", .setting("bubble_bar")),
        .init(page: .general, title: SettingsRowTitle.answerStrip, keywords: "답 한 줄 첫 문장 접힌 노치 자막 알림", .setting("answer_strip")),
        .init(page: .general, title: SettingsRowTitle.resultCard, keywords: "결과 카드 끝 완료 실패 알림 오른쪽 아래 썸네일 Claude Codex", .setting("result_card")),
        .init(page: .general, title: SettingsRowTitle.resultCardMode, keywords: "결과 카드 봐야 할 것만 모두 조용히 확인 무작위 주의", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.agentLiveLine, keywords: "Claude Codex 작업 진행 넓게 계속 처음 몇 초 알림만 방울만 경과 시간 타이머", .setting("agent_live_line")),
        .init(page: .general, title: SettingsRowTitle.workerChips, keywords: "에이전트 일꾼 칩 표시 여러 Claude Codex 작업 고르기 경과 질문 끝남 펼친 노치", .setting("worker_chips")),
        .init(page: .general, title: SettingsRowTitle.hideInFullscreen, keywords: "전체 화면 풀스크린 영상 발표 숨기기 노치 가리기 내려오기", .setting("hide_in_fullscreen")),
        .init(page: .general, title: SettingsRowNames.externalMonitor.indexTitle, keywords: "외부 모니터 디스플레이 노치 없는 화면 말할 때만 안 띄움 쓸 때만 항상 숨기기", .setting("external_monitor")),
        .init(page: .general, title: SettingsRowTitle.contextShare, keywords: "맥락 컨텍스트 지금 앱 창 제목 선택한 글자 클립보드 복사 다음 일정 moment 이거 여기 지금 이 순간", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.calendar, keywords: "캘린더 일정 연결 EventKit 권한 다음 일정 만들기", .pageOnly),
        ]
        entries += [
        .init(page: .general, title: SettingsRowTitle.usageGuide, keywords: "사용법 가이드 도움말 둘러보기 튜토리얼 단축키 말하기 가리키기 통화 에이전트 help guide", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.onboarding, keywords: "다시 보기 온보딩 권한 연결 색 목소리 안내", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.aboutMe, keywords: "내 소개 프로필 이름 취향 나와 일하는 법 고치기 안내", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.learnFromWork, keywords: "작업 기록 내 소개 후보 Claude Code Codex 메시지 배우기 learn 안내", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.windowSuggest, keywords: "창 정렬 제안 나란히 단축키 고급", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.weatherCity, keywords: "날씨 기본 도시 서울 고급", .pageOnly),
        .init(page: .general, title: SettingsRowTitle.traceRecording, keywords: "실행 기록 트레이스 trace 디버그 고급", .pageOnly),
        .init(page: .call, title: SettingsRowTitle.callWindow, keywords: "통화 창 통화하자 통화 모드 대화 창 손 안 대고 핸즈프리 hands-free call ⌃⌥C 끼어들기", .setting("call_window")),
        .init(page: .call, title: SettingsRowTitle.callStyle, keywords: "통화 창 모양 크게 작게 라이트 lite 알약 막대 미니", .setting("call_style")),
        .init(page: .call, title: SettingsRowNames.callVoice.indexTitle, keywords: "통화 음성 xAI Grok 그록 실시간 realtime 음성에서 바꾸기", .setting("call_xai_realtime")),
        .init(page: .call, title: SettingsRowNames.callShareScreen.indexTitle, keywords: "통화 화면 같이 보기 지금 앱 보고 있는 것 눈 공유 share screen", .setting("call_share_screen")),
        .init(page: .call, title: SettingsRowNames.callAddressee.indexTitle, keywords: "말 가려듣기 통화 나한테 한 말 옆 대화 부르는 말 깨우는 말 wake word addressee 가려 듣기", .setting("call_addressee")),
        .init(page: .call, title: SettingsRowNames.callAddresseeUnsure.indexTitle, keywords: "말 가려듣기 애매할 때 애매함 물어보기 보내기 버리기 주황 줄 확인", .setting("call_addressee_unsure")),
        .init(page: .call, title: SettingsRowNames.callAddresseeShowIgnored.indexTitle, keywords: "말 가려듣기 무시한 말 흐린 줄 들은 말 더 보기", .setting("call_addressee_show_ignored")),
        .init(page: .call, title: SettingsRowTitle.callRecall, keywords: "지난 통화 이어 듣기 이어 듣는 시간 recap 기억 통화", .setting("call_recall")),
        ]
        entries += [
        .init(page: .agents, title: SettingsRowTitle.keepAwake, keywords: "잠자기 잠 슬립 sleep 깨어 있기 절전 재시작 업데이트 keep awake", .pageOnly),
        .init(page: .agents, title: SettingsRowTitle.agentWorkMode, keywords: "에이전트 작업 모드 Dasks 보드 카드 내 차례", .setting("agent_work_mode")),
        .init(page: .agents, title: SettingsRowTitle.agentDetail, keywords: "Claude Codex 작업 카드 계획 단계 진행 도구 기록 설명 자세히 간단히", .setting("agent_detail")),
        .init(page: .agents, title: SettingsRowTitle.signalWatch, keywords: "반복 실패 오류 에러 실행 기록 trace 규칙 위반 Dasks 보드 카드 감시 signal", .setting("signal_watch")),
        .init(page: .agents, title: SettingsRowTitle.teamRun, keywords: "팀 공격 교차 리뷰 고치기 재리뷰 Claude Codex 같이 만들기 위험 목록 risk team run", .setting("team_run")),
        .init(page: .routines, title: SettingsRowTitle.homeOnWake, keywords: "홈 깨어나기 잠 깨면 아침 오늘 카드 세 가지 내 차례 맡길 일 목표 wake home", .pageOnly),
        .init(page: .routines, title: SettingsRowTitle.goals, keywords: "목표 챙기기 매시간 끝까지 완료 조건 멈춤 다시 그만", .pageOnly),
        .init(page: .routines, title: SettingsRowTitle.routineList, keywords: "루틴 예약 반복 알림 리마인더 일시정지 재개 테스트 삭제", .pageOnly),
        .init(page: .routines, title: SettingsRowTitle.routineRuns, keywords: "루틴 실행 기록 놓친 실패", .pageOnly),
        .init(page: .triggers, title: SettingsRowTitle.triggerList, keywords: "트리거 이벤트 폴더 파일 캘린더 일정 CI PR 카드 Dasks 일시정지 재개 삭제", .pageOnly),
        .init(page: .triggers, title: SettingsRowTitle.triggerLog, keywords: "트리거 기록 중복 자기 변경 한도 거절 끝남", .pageOnly),
        .init(page: .look, title: SettingsRowTitle.notchLookPerDisplay, keywords: "검정 유리 노치 있는 화면 노치 없는 화면 외부 화면 고르기 선택 배경", .setting("notch_look_notched", "notch_look_plain", "notch_look_external")),
        .init(page: .look, title: SettingsRowTitle.glassIntensity, keywords: "유리 효과 투명도 배경 진하게 투명하게 검정 미리보기 노치 있는 화면 외부 화면", .setting("glass_intensity")),
        .init(page: .look, title: SettingsRowTitle.characterColor, keywords: "색 얼굴 몸 색상 팔레트", .setting("character_color")),
        ]
        entries += [
        .init(page: .look, title: SettingsRowTitle.hideFromCapture, keywords: "스크린샷 화면 기록 화면 공유 캡처 숨기기", .setting("hide_from_capture")),
        .init(page: .look, title: SettingsRowTitle.restoreDefaults, keywords: "초기화 기본값 되돌리기", .pageOnly),
        .init(page: .voice, title: SettingsRowTitle.speechRecognition, keywords: "음성 인식 듣기 Whisper 컴퓨터 이 Mac xAI Grok 받아쓰기 API 키", .setting("speech_recognition")),
        .init(page: .voice, title: SettingsRowTitle.listeningLanguages, keywords: "언어 한국어 영어 일본어 중국어 받아쓰기 인식", .setting("listening_languages")),
        .init(page: .voice, title: SettingsRowTitle.replyByVoice, keywords: "음성 답변 읽기 말하기", .setting("reply_by_voice")),
        .init(page: .voice, title: SettingsRowTitle.speakOpeningOnly, keywords: "앞부분 짧게 읽기", .setting("speak_opening_only")),
        .init(page: .voice, title: SettingsRowTitle.koreanVoice, keywords: "목소리 voice Siri Qwen 시스템 음성 들어보기", .setting("korean_voice")),
        .init(page: .voice, title: SettingsRowTitle.englishVoice, keywords: "목소리 voice English Siri 들어보기", .setting("english_voice")),
        .init(page: .voice, title: "Cortex 목소리", keywords: "Cortex Drama-3 Ara Eve 아라 이브 목소리 TTS", .setting("cortex_tts_voice")),
        .init(page: .voice, title: SettingsRowNames.callVoiceOnVoicePage.indexTitle, keywords: "통화 음성 xAI Grok 그록 실시간 realtime 듣고 말하기 API 키", .setting("call_xai_realtime")),
        .init(page: .voice, title: SettingsRowTitle.cloudVoice, keywords: "ElevenLabs 일레븐랩스 Typecast 타입캐스트 OpenAI xAI API 키 목소리 TTS", .setting("cloud_voice_service", "cloud_voice", "api_keys")),
        .init(page: .shortcuts, title: SettingsRowTitle.talkShortcut, keywords: "단축키 누를 때만 듣기 키 조합 바꾸기 ⌃⌥", .setting("shortcuts")),
        .init(page: .shortcuts, title: SettingsRowTitle.pointShortcut, keywords: "단축키 가리키기 그리기 키 조합 ⌃⇧", .setting("shortcuts")),
        .init(page: .shortcuts, title: SettingsRowTitle.dictationShortcut, keywords: "단축키 받아쓰기 dictate dictation 입력 다른 앱 커서 칸 키 조합 ⌥⌘", .setting("shortcuts")),
        .init(page: .shortcuts, title: SettingsRowTitle.dictationStyle, keywords: "문체 말투 반말 캐주얼 존댓말 짧은 지시문 그대로 카카오톡 메일 터미널 앱별 규칙 번들 ID 기본값 이 Mac 온디바이스 Apple Intelligence dictation style", .pageOnly),
        .init(page: .shortcuts, title: SettingsRowTitle.restoreDefaults, keywords: "단축키 초기화 되돌리기", .pageOnly),
        .init(page: .shortcuts, title: SettingsRowTitle.textGrabShortcut, keywords: "단축키 화면 글자 복사 OCR 캡처 드래그 클립보드 ⇧⌘2", .setting("shortcuts")),
        .init(page: .shortcuts, title: SettingsRowTitle.thoughtShortcut, keywords: "단축키 생각 녹음 메모 정리 램블 ramble 길게 말하기 ⌃⌥R", .setting("shortcuts")),
        .init(page: .models, title: SettingsRowTitle.cortexAutoRoute, keywords: "Cortex 코텍스 자동 모델 선택 라우팅 Qwen4 Neon Opus Sol Astra Fable", .setting("cortex_auto_route")),
        .init(page: .models, title: SettingsRowTitle.conversationModel, keywords: "모델 GPT Claude Antigravity Gemini agy 로컬 컴퓨터 대화", .setting("conversation_model")),
        .init(page: .models, title: SettingsRowTitle.codingTool, keywords: "모델 Codex Claude Code 코딩", .setting("coding_tool")),
        .init(page: .models, title: SettingsRowNames.localModel.indexTitle, keywords: "로컬 모델 local Ollama 올라마 LM Studio llama.cpp MLX vLLM DS4 Qwen4 Cortex 컴퓨터 주소 추가 OpenAI 호환", .setting("local_model", "add_local_model")),
        .init(page: .models, title: SettingsRowTitle.acpWorkers, keywords: "ACP 일꾼 Antigravity Gemini OpenCode agy 워커 에이전트", .pageOnly),
        .init(page: .models, title: SettingsRowTitle.agentConnect, keywords: "에이전트 연결 Claude ChatGPT Grok OpenAI Anthropic xAI API 키 키체인 connect agent", .pageOnly),
        .init(page: .models, title: SettingsRowNames.deepReasoning.indexTitle, keywords: "빠르게 깊게 추론 대화", .setting("deep_reasoning")),
        .init(page: .models, title: SettingsRowNames.darvisSelf.indexTitle, keywords: "본체 세대 PAS persistent 이어 대화 기억 모델 순서 대체 한도 리셋", .setting("darvis_self")),
        .init(page: .connections, title: SettingsRowTitle.healthCheck, keywords: "점검 권한 로그인 엔진 상태 컴퓨터", .pageOnly),
        .init(page: .connections, title: SettingsRowTitle.connectionStatus, keywords: "컴퓨터 Codex Claude Cortex Chrome Aside Whisper Qwen3-ASR 다시 확인 연결", .pageOnly),
        .init(page: .machines, title: SettingsRowTitle.cortex, keywords: "Cortex 코텍스 고속 음성 Drama-3 Qwen3-ASR Qwen4 주소 18090 18080", .pageOnly),
        .init(page: .machines, title: SettingsRowTitle.remoteAgent, keywords: "원격 에이전트 실행 thin client remote-1 ssh Claude Codex Antigravity agy 작업 폴더", .pageOnly),
        .init(page: .machines, title: SettingsRowNames.dasksBoard.indexTitle, keywords: "Dasks 대스크 보드 board 내 차례 카드 주소 비밀번호 로그인 로그아웃 goalboard 꺼짐", .setting("dasks_board")),
        .init(page: .machines, title: SettingsRowTitle.machines, keywords: "컴퓨터 Mac mini ssh 주소 원격 로컬 모델 DS4 기억 추가 편집 지우기 machine host", .pageOnly),
        .init(page: .connections, title: SettingsRowNames.codingProjectFolder.indexTitle, keywords: "폴더 프로젝트 선택", .setting("coding_project_folder")),
        .init(page: .connections, title: SettingsRowTitle.phoneSharing, keywords: "iPhone 아이폰 휴대폰 페어링 공유 주소", .setting("phone_sharing")),
        .init(page: .connections, title: SettingsRowTitle.agentInbox, keywords: "에이전트 세션 Claude Code Codex hook 노치 기다리는 중 다른 터미널 inbox", .pageOnly),
        .init(page: .connections, title: SettingsRowTitle.localAsk, keywords: "darvis-ask 스크립트 터미널 명령 자동화 다른 프로그램 에이전트 맡기기 소켓 automation", .pageOnly),
        .init(page: .connections, title: SettingsRowNames.chromeRegistration.indexTitle, keywords: "Chrome 크롬 확장 탭 도움말", .setting("chrome_registration")),
        .init(page: .connections, title: SettingsRowTitle.searchAndLaunch, keywords: "검색 앱 열기 Aside 도움말", .pageOnly),
        .init(page: .permissions, title: SettingsRowTitle.microphone, keywords: "권한 마이크 말로 요청", .setting("macos_permissions")),
        .init(page: .permissions, title: SettingsRowTitle.accessibility, keywords: "권한 손쉬운 사용 접근성 단축키 클릭 입력 화면 조작", .setting("macos_permissions")),
        .init(page: .permissions, title: SettingsRowTitle.screenRecording, keywords: "권한 화면 기록 화면 읽기 가리키기 다시 실행", .setting("macos_permissions")),
        .init(page: .permissions, title: SettingsRowTitle.approvalRules, keywords: "규칙 명령 실행 파일 변경 허용 해제", .setting("approval_rules")),
        .init(page: .about, title: SettingsRowTitle.version, keywords: "버전 빌드 번호 만든 사람 Alex", .pageOnly),
        .init(page: .about, title: SettingsRowTitle.autoUpdate, keywords: "자동 업데이트 새 버전 지금 확인 Sparkle 마지막 확인 update", .pageOnly),
        .init(page: .about, title: SettingsRowTitle.releaseNotes, keywords: "바뀐 것 변경 내역 릴리스 노트 업데이트", .pageOnly),
        ]
        return entries
    }()

    static let alexOnlyTitles: Set<String> = [SettingsRowTitle.searchAndLaunch, SettingsRowNames.dasksBoard.indexTitle,
                                               SettingsRowNames.callVoice.indexTitle, SettingsRowNames.localModel.indexTitle,
                                               SettingsRowTitle.speechRecognition, SettingsRowNames.callVoiceOnVoicePage.indexTitle,
                                               SettingsRowTitle.routineList, SettingsRowTitle.routineRuns, SettingsRowTitle.triggerList,
                                               SettingsRowTitle.triggerLog, SettingsRowTitle.homeOnWake, SettingsRowTitle.goals,
                                               SettingsRowNames.darvisSelf.indexTitle, SettingsRowTitle.acpWorkers,
                                               "Cortex 목소리", SettingsRowTitle.cortexAutoRoute, SettingsRowTitle.cortex, SettingsRowTitle.remoteAgent]
    static let guestOnlyTitles: Set<String> = [SettingsRowTitle.aboutMe, SettingsRowTitle.learnFromWork, "다른 컴퓨터", "연결"]
    static let ownProfileTitles: Set<String> = [SettingsRowTitle.aboutMe, SettingsRowTitle.learnFromWork]

    static func matches(_ query: String) -> [SettingsIndexEntry] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return all.filter { entry in
            if alexOnlyTitles.contains(entry.title) && DarvisProfile.isGuest { return false }
            if guestOnlyTitles.contains(entry.title) && !DarvisProfile.isGuest
                && !(DarvisProfile.newUser && ownProfileTitles.contains(entry.title)) { return false }
            let text = entry.title + " " + entry.page.rawValue + " " + entry.keywords
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }
}

enum ReleaseNotes {
    static var text: String? {
        guard let url = Bundle.main.url(forResource: "ReleaseNotes", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func items(_ text: String) -> [(title: String, detail: String?)] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("·") || line.hasPrefix("-") || line.hasPrefix("•") { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            guard !line.isEmpty else { return nil }
            guard let colon = line.range(of: ": ") else { return (line, nil) }
            let detail = line[colon.upperBound...].trimmingCharacters(in: .whitespaces)
            return (String(line[..<colon.lowerBound]), detail.isEmpty ? nil : detail)
        }
    }
}

struct ReleaseNotesList: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            ForEach(Array(ReleaseNotes.items(text).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    Text(item.title).font(.callout.weight(.medium))
                    if let detail = item.detail {
                        Text(detail).font(.callout).foregroundStyle(.darvisSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
        .darvisPadding(.vertical, .tight)
    }
}

struct SettingsSidebar: View {
    @Binding var page: SettingsPage
    @Binding var search: String
    var statuses: [ConnectionItem: ConnectionStatus]
    var phoneOn: Bool
    var cortexOn = false
    @Environment(\.colorScheme) private var scheme

    private struct SidebarGroup: Identifiable {
        let id: String
        let title: String
        let pages: [SettingsPage]
    }

    private var groups: [SidebarGroup] {
        var list: [SidebarGroup] = [
            SidebarGroup(id: "core", title: "기본", pages: [.general, .look, .shortcuts]),
            SidebarGroup(id: "work", title: "대화 · 작업", pages: [.call, .voice, .agents, .models]),
        ]
        if !DarvisProfile.isGuest {
            list.append(SidebarGroup(id: "auto", title: "자동화", pages: [.routines, .triggers]))
        }
        list.append(SidebarGroup(id: "system", title: "시스템", pages: [.connections, .machines, .permissions, .about]))
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: "magnifyingglass").foregroundStyle(.darvisSecondary)
                TextField("설정 검색", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.darvisSecondary) }
                        .buttonStyle(.borderless).accessibilityLabel("검색 지우기")
                }
            }
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .compact)
            .background(Color.primary.opacity(DarvisOpacity.wash.value), in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).strokeBorder(Color.primary.opacity(DarvisOpacity.edge.value)))
            statusCard
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    if search.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            Text(group.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.darvisSecondary)
                                .darvisPadding(.horizontal, .compact)
                                .darvisPadding(.top, index == 0 ? .tight : .regular)
                                .darvisPadding(.bottom, .hairline)
                            ForEach(group.pages, id: \.self) { item in
                                row(item.rawValue, symbol: item.symbol, selected: page == item) { page = item }
                            }
                        }
                    } else {
                        results
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .darvisPadding(.leading, .roomy).darvisPadding(.trailing, .regular)
    }

    @ViewBuilder private var results: some View {
        let found = SettingsIndexEntry.matches(search)
        if found.isEmpty {
            Text("설정 없음").font(.callout).foregroundStyle(.darvisSecondary).darvisPadding(.horizontal, .compact).darvisPadding(.top, .tight)
        }
        ForEach(found) { entry in
            Button { page = entry.page } label: {
                VStack(alignment: .leading, spacing: 1) {  // design-ok:
                    Text(entry.title).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                    Text(entry.page.rawValue).font(.caption).foregroundStyle(.darvisSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
                .background(page == entry.page ? Color.primary.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value, selected: page == entry.page))
            .accessibilityLabel("\(entry.page.rawValue), \(entry.title)")
        }
    }

    private func row(_ name: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(name)
            } icon: {
                Image(systemName: symbol).frame(width: DarvisSpace.section.value)
            }
                .font(.body.weight(selected ? .medium : .regular))
                .frame(maxWidth: .infinity, alignment: .leading)
                .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .compact)
                .background(selected ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.control.value, selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var statusCard: some View {
        let machines = MachineRegistry.load()
        let machineName = MachineRegistry.chipTitle(machines)
        let chip = MachineRegistry.chipParts(machines)
        return Button { search = ""; page = .connections } label: {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                if !DarvisProfile.isGuest {
                    HStack(spacing: DarvisSpace.compact.value) {
                        dot(chip.name, machineColor(machines), more: chip.more)
                        Spacer(minLength: DarvisSpace.tight.value)
                        dot("iPhone", phoneOn ? DarvisTheme.success(for: scheme) : .secondary).fixedSize()
                    }
                } else if !machines.isEmpty {
                    dot(chip.name, machineColor(machines), more: chip.more)
                }
                HStack(spacing: DarvisSpace.compact.value) {
                    dot("Claude", color(statuses[.claude]?.state))
                    Spacer(minLength: DarvisSpace.tight.value)
                    dot("Codex", color(statuses[.codex]?.state))
                }
                if !DarvisProfile.isGuest, cortexOn {
                    dot("Cortex", color(statuses[.cortex]?.state))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .darvisPadding(.regular)
            .background(Color.primary.opacity(DarvisOpacity.wash.value), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(Color.primary.opacity(DarvisOpacity.edge.value)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.darvisRow(cornerRadius: DarvisRadius.field.value))
        .accessibilityLabel("연결 상태: " + accessibilityParts(machines, machineName).joined(separator: ", "))
        .accessibilityHint("연결 설정 열기")
        .help("연결 설정 열기")
    }

    private func machineColor(_ machines: [Machine]) -> Color {
        if machines.isEmpty { return DarvisTheme.success(for: scheme) }
        return MachineRegistry.machine(for: .localModel, in: machines) == nil ? .secondary : color(statuses[.machine]?.state)
    }

    private func accessibilityParts(_ machines: [Machine], _ machineName: String) -> [String] {
        var parts: [String] = []
        if !DarvisProfile.isGuest || !machines.isEmpty { parts.append("\(machineName) \(machineWord(machines))") }
        if !DarvisProfile.isGuest { parts.append("iPhone \(phoneOn ? "켜짐" : "꺼짐")") }
        return parts + ["Claude \(word(statuses[.claude]?.state))", "Codex \(word(statuses[.codex]?.state))"]
    }

    private func machineWord(_ machines: [Machine]) -> String {
        if machines.isEmpty { return "켜짐" }
        return MachineRegistry.machine(for: .localModel, in: machines) == nil ? "확인 안 함" : word(statuses[.machine]?.state)
    }

    private func dot(_ name: String, _ color: Color, more: Int = 0) -> some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(name).font(.caption).lineLimit(1)
            if more > 0 { Text("+\(more)").font(.caption).foregroundStyle(.darvisSecondary).fixedSize() }
        }
    }

    private func color(_ state: ConnectionStatus.State?) -> Color {
        switch state {
        case .ready: DarvisTheme.success(for: scheme)
        case .missing: DarvisTheme.attention(for: scheme)
        default: .secondary
        }
    }

    private func word(_ state: ConnectionStatus.State?) -> String {
        switch state {
        case .ready: "연결됨"
        case .missing: "확인 필요"
        case .off: "꺼짐"
        default: "확인 중"
        }
    }
}
