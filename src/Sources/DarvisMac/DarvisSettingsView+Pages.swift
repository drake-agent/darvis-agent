import Combine
import SwiftUI
import AppKit
import EventKit
import DarvisCore
import DarvisHost
import DarvisUI

extension DarvisSettingsView {
    @ViewBuilder var connectionSettings: some View {
        HealthCheckSection(injected: injectedHealth)
        Section {
            ConnectionRows(statuses: connections, checking: checkingConnections) { await checkConnections() }
            Button { Task { await checkConnections() } } label: {
                Label(checkingConnections ? "확인하는 중…" : "지금 다시 확인", systemImage: "arrow.clockwise")
            }
            .disabled(checkingConnections)
        } header: {
            Text(SettingsRowTitle.connectionStatus)
        }
        Section {
            LabeledContent("폴더") {
                Text(model.projectPath.isEmpty ? "선택 안 함" : model.projectPath)
                    .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            }
            Button("폴더 선택…") { chooseProject() }
        } header: {
            Text(SettingsRowNames.codingProjectFolder.screen)
        }
        MacSharingView(sharing: sharing, host: host)
        if !DarvisProfile.isGuest { LocalAskSettings() }
        AgentInboxSettings()
        Section("도움말") {
            DisclosureGroup(SettingsRowNames.chromeRegistration.screen) {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    Text("확장의 ‘이 탭 연결하기’ → ‘크롬 현재 탭 읽어 줘’")
                    Text("읽은 글은 Mac 기록에 저장 · 휴대폰에서도 보기")
                    Text("다른 사이트로 가거나 Chrome을 다시 열면 탭 다시 연결")
                    Text("화면의 이름은 따옴표로 · 최대 8단계 · 단계마다 확인")
                    Text("예: ‘크롬에서 ‘검색’에 ‘무선 키보드’ 입력하고 ‘검색하기’ 클릭해 줘’")
                }
                .font(.callout).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if !DarvisProfile.isGuest { DisclosureGroup(SettingsRowTitle.searchAndLaunch) {
                VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                    Text("여는 앱: 메모·Safari·Chrome·Codex·계산기·Claude")
                    Text("예: ‘크롬에서 무선 키보드 검색해 줘’ · ‘https://example.com 읽어 줘’")
                    if ConnectionItem.asideInstalled { Text("‘~ 비교해 줘’: Aside로 Google 검색 · 이 Mac 로컬 모델로 비교") }
                    Text("본문은 로컬 모델만 읽음 · 코딩 사용량 안 씀")
                }
                .font(.callout).foregroundStyle(.darvisSecondary).fixedSize(horizontal: false, vertical: true)
            } }
        }
    }

    @ViewBuilder var machineSettings: some View {
        MachineSettings(defaults: defaults)
        if !DarvisProfile.isGuest {
            CortexServerSettings(defaults: defaults) { Task { await checkConnections() } }
            RemoteAgentSettings(defaults: defaults) { Task { await checkConnections() } }
            DasksBoardSettings(model: Self.dasksModel)
        }
    }

    @ViewBuilder var permissionSettings: some View {
        Section {
            ForEach(PermissionItem.allCases) { item in
                LabeledContent {
                    if permissions[item] == true {
                        NativeAccessStatus(isTrusted: true)
                    } else {
                        Button("켜기…") { Task { await item.request(); refreshPermissions(); nativeAccess = NativeAppAccess.isTrusted } }
                    }
                } label: {
                    Text(item.title)
                    if permissions[item] != true {
                        Text("꺼져 있으면 \(item.withoutIt)")
                            .foregroundStyle(DarvisTheme.attention(for: colorScheme))
                    }
                    if item.needsRelaunch, permissions[item] != true {
                        Label("켠 뒤 Darvis 다시 열기 필요", systemImage: "arrow.clockwise")
                            .font(.callout).foregroundStyle(.darvisSecondary)
                    }
                }
            }
        }
        Section {
            PermissionColumns(rules: automaticRules.map(ruleSummary))
        } header: {
            Text("혼자 하는 일과 묻는 일")
        }
        Section {
            Picker("종류", selection: $newRuleKind) {
                Text("명령 실행").tag(CodexApprovalKind.command)
                Text("파일 변경").tag(CodexApprovalKind.fileChange)
            }
            .pickerStyle(.segmented)
            if newRuleKind == .command {
                TextField("명령", text: $newRuleCommand, prompt: Text("예: swift build"))
                    .font(.body.monospaced())
            }
            LabeledContent("폴더") {
                HStack {
                    Text(newRuleFolder?.path ?? (model.projectPath.isEmpty ? "선택 안 함" : model.projectPath))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.darvisSecondary)
                    Button("선택…") { chooseRuleFolder() }
                }
            }
            if let newRuleError {
                Text(newRuleError).font(.callout).foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            Button("규칙 추가") { Task { await addRule() } }
                .disabled(newRuleKind == .command && newRuleCommand.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("자동 허용 규칙 만들기")
        } footer: {
            Text(newRuleKind == .command
                 ? "이 폴더·하위 폴더 · 이 명령으로 시작하는 명령 · ‘&&’ ‘;’ ‘|’ ‘>’ 붙으면 늘 확인 · 짧을수록 넓게 허용"
                 : "이 프로젝트 안 · 삭제·보호 파일(.git·.env)·프로젝트 밖은 늘 확인")
                .foregroundStyle(.darvisSecondary)
        }
        Section {
            if automaticRules.isEmpty {
                Text("자동 허용 기록 없음").foregroundStyle(.darvisSecondary)
            }
            ForEach(automaticRules) { rule in
                LabeledContent {
                    Button("해제…", role: .destructive) { ruleToRemove = rule }
                        .buttonStyle(.bordered).controlSize(.large)
                        .accessibilityLabel("자동 허용 해제. \(ruleText(rule))")
                } label: {
                    Text(verbatim: ruleText(rule)).font(.callout).textSelection(.enabled)
                }
            }
        } header: {
            Text(SettingsRowTitle.approvalRules)
        } footer: {
            Text("삭제·메시지·결제·비밀번호는 규칙과 상관없이 늘 확인")
                .foregroundStyle(.darvisSecondary)
        }
    }

    private var talk: TalkShortcutCenter { TalkShortcutCenter.shared }
    private var conflictShown: Bool { talk.recording != nil && (talk.message.map { $0.contains("쓰는 중") || $0.contains("쓰고 있어요") } ?? false) } // copy:prompt

    @ViewBuilder var shortcutSettings: some View {
        Section {
            ForEach(TalkShortcut.Role.allCases, id: \.self) { role in
                LabeledContent(role.title) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Text(talk.recording == role ? "새 키 기다리는 중…" : talk.isRegistered(role) ? talk.display(role) : "설치 안 됨")
                            .monospacedDigit()
                            .foregroundStyle(talk.recording == role ? DarvisTheme.accent(for: colorScheme) : .primary)
                        Button(talk.recording == role ? "취소" : "바꾸기") {
                            if talk.recording == role { talk.cancelRecording() } else { talk.startRecording(role) }
                        }
                        .disabled((talk.recording != nil && talk.recording != role) || textGrab.recording || thought.recording)
                        if talk.recording != role, talk.current[role] != role.standard || !talk.isRegistered(role) {
                            Button("기본값") { talk.reset(role) }.disabled(talk.recording != nil)
                        }
                    }
                }
            }
        } header: {
            Text("누를 때만 듣기")
        } footer: {
            if let note = (conflictShown ? nil : talk.message)
                ?? (talk.needsAccessibility ? "손쉬운 사용 권한 필요 · 설정 → 권한 · 그동안 말하기는 \(TalkShortcut.legacyLetter.display)" : nil) {
                Text(note)
                    .foregroundStyle(talk.needsAccessibility && talk.message == nil ? DarvisTheme.attention(for: colorScheme) : .secondary)
            }
        }
        Section {
            if conflictShown, let message = talk.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(DarvisTheme.attention(for: colorScheme))
            }
            Button(SettingsRowTitle.restoreDefaults) { TalkShortcut.Role.allCases.forEach(talk.reset) }
                .disabled(talk.recording != nil || TalkShortcut.Role.allCases.allSatisfy {
                    talk.current[$0] == $0.standard && talk.isRegistered($0) })
        }
        DictationStyleSettings(defaults: defaults)
        textGrabShortcutSettings
    }

    private var textGrab: TextGrabShortcutCenter { TextGrabShortcutCenter.shared }

    @ViewBuilder private var textGrabShortcutSettings: some View {
        Section {
            LabeledContent(SettingsRowTitle.textGrabShortcut) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Text(textGrab.recording ? "새 키 기다리는 중…" : textGrab.registered ? textGrab.current.display : "설치 안 됨")
                        .monospacedDigit()
                        .foregroundStyle(textGrab.recording ? DarvisTheme.accent(for: colorScheme) : .primary)
                    Button(textGrab.recording ? "취소" : "바꾸기") {
                        if textGrab.recording { textGrab.cancelRecording() } else { textGrab.startRecording() }
                    }
                    .disabled(talk.recording != nil || thought.recording)
                    if !textGrab.recording, textGrab.current != TextGrabController.standard || !textGrab.registered {
                        Button("기본값") { textGrab.reset() }
                    }
                }
            }
        } header: {
            Text("한 번 누르기")
        } footer: {
            if let message = textGrab.message { Text(message).foregroundStyle(.darvisSecondary) }
        }
        thoughtShortcutSettings
    }

    private var thought: ThoughtShortcutCenter { ThoughtShortcutCenter.shared }

    @ViewBuilder private var thoughtShortcutSettings: some View {
        Section {
            LabeledContent(SettingsRowTitle.thoughtShortcut) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Text(thought.recording ? "새 키 기다리는 중…" : thought.registered ? thought.current.display : "설치 안 됨")
                        .monospacedDigit()
                        .foregroundStyle(thought.recording ? DarvisTheme.accent(for: colorScheme) : .primary)
                    Button(thought.recording ? "취소" : "바꾸기") {
                        if thought.recording { thought.cancelRecording() } else { thought.startRecording() }
                    }
                    .disabled(talk.recording != nil || textGrab.recording)
                    if !thought.recording, thought.current != ThoughtShortcut.standard || !thought.registered {
                        Button("기본값") { thought.reset() }
                    }
                }
            }
        } footer: {
            if let message = thought.message { Text(message).foregroundStyle(.darvisSecondary) }
        }
    }
}
