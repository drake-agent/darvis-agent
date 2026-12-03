import Combine
import SwiftUI
import AppKit
import EventKit
import DarvisCore
import DarvisHost
import DarvisUI

extension DarvisSettingsView {
    func refreshPermissions() {
        permissions = Dictionary(uniqueKeysWithValues: PermissionItem.allCases.map { ($0, $0.granted) })
    }

    func checkConnections() async {
        connectionCheck += 1
        let mine = connectionCheck
        checkingConnections = true
        let report: ConnectionReport
        if let injected { report = injected } else { report = await ConnectionChecks.all() }
        guard mine == connectionCheck else { return }
        connections = report.statuses
        availability = report.availability
        checkingConnections = false
    }

    func chooseRuleFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "이 폴더에 적용"
        if panel.runModal() == .OK { newRuleFolder = panel.url }
    }

    func addRule() async {
        guard let host else { newRuleError = "Darvis 준비 중 · 잠시 뒤 다시 추가"; return }
        guard let folder = newRuleFolder ?? (model.projectPath.isEmpty ? nil : URL(fileURLWithPath: model.projectPath)) else {
            newRuleError = "규칙 적용할 폴더 필요 · 폴더 고르기"; return
        }
        do {
            try await host.addApprovalRule(kind: newRuleKind, command: newRuleKind == .command ? newRuleCommand : nil, folder: folder)
            newRuleError = nil
            newRuleCommand = ""
            automaticRules = await host.approvalRules()
        } catch DarvisError.unsupported(let message) {
            newRuleError = message
        } catch {
            newRuleError = "규칙 저장 실패 · 다시 추가 · \(error.localizedDescription)"
        }
    }

    func clashLabel(_ state: DarvisCharacterState) -> String {
        switch state {
        case .error: return "오류(빨강)"
        case .needsYou: return "확인 필요(주황)"
        default: return "완료(초록)"
        }
    }

    func ruleSummary(_ rule: ApprovalRule) -> PermissionColumns.Item {
        rule.kind == .command
            ? .init(title: (rule.command ?? "") + (rule.matchPrefix == true ? " …" : ""), detail: "항상 허용 · " + ((rule.cwd ?? "") as NSString).lastPathComponent)
            : .init(title: "파일 변경", detail: "항상 허용 · " + ((rule.project ?? "") as NSString).lastPathComponent + " · 삭제 빼고")
    }

    func ruleText(_ rule: ApprovalRule) -> String {
        rule.kind == .command
            ? "\(rule.command ?? "")\(rule.matchPrefix == true ? " …" : "") · \(rule.cwd ?? "")\(rule.includeSubfolders == true ? " 안" : "")"
            : "파일 변경 · \(rule.project ?? "")"
    }
}
