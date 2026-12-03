import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
func renderMission(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let panel = NotchPanelController.frame(screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeTopInset: 12, expanded: true)
    let panelWidth = panel.width - 64
    let workspaceHeight = NotchPanelController.expandedHeight - 12 - 80
    var heights: [String: CGFloat] = [:]
    var files: [String] = []

    let expectations: [(String, (TaskRecord) -> Bool)] = [
        ("queued", { $0.status == .queued && $0.mission == nil && $0.missionStatusLine == "임무 중 · 0 찾음" }),
        ("running", { $0.status == .running && $0.mission?.rows.count == 3 && $0.missionStatusLine == "임무 중 · 3 찾음" }),
        ("completed", { $0.status == .completed && $0.mission?.drafts.count == 2 && $0.mission?.csvPath != nil && $0.missionStatusLine == nil }),
        ("cancelled", { $0.status == .cancelled && $0.mission?.rows.count == 2 && $0.result?.contains("표에 남아") == true && $0.missionStatusLine == nil }),
        ("failed", { $0.status == .failed && $0.error != nil && $0.mission?.rows.count == 1 && $0.missionStatusLine == nil })
    ]
    for (stage, expected) in expectations {
        let model = DarvisViewModel()
        model.loadPreview("mission-\(stage)")
        model.guideLook = renderGuideLook
        guard model.tasks.count == 1, let record = model.tasks.first, record.kind == .mission, expected(record) else {
            throw PanelCheckError.failed("Mission preview \(stage) does not hold the expected record")
        }
        let panelName = "mission-\(stage)-panel.png", phoneName = "mission-\(stage)-phone.png"
        heights[stage] = try await renderMissionPanel(model, width: panelWidth, height: workspaceHeight,
                                                      to: directory.appendingPathComponent(panelName))
        try await renderMissionPhone(model, to: directory.appendingPathComponent(phoneName))
        files += [panelName, phoneName]
    }

    let sixColumns = DarvisViewModel()
    sixColumns.guideLook = renderGuideLook
    sixColumns.loadPreview("mission-running-six")
    guard let six = sixColumns.tasks.first?.mission, six.columns.count == 6,
          !MissionTableLayout.isWide(containerWidth: 375, columns: 6) else {
        throw PanelCheckError.failed("six mission columns on a phone would use the wide table")
    }
    let sixName = "mission-running-six-columns-phone.png"
    try await renderMissionPhone(sixColumns, to: directory.appendingPathComponent(sixName))
    files.append(sixName)

    let worst = DarvisViewModel()
    worst.guideLook = renderGuideLook
    worst.loadPreview("mission-running-worst")
    guard let worstMission = worst.tasks.first?.mission, worstMission.columns.count == 6,
          worstMission.rows.count == MissionState.maximumRows,
          worstMission.rows.allSatisfy({ $0.cells.allSatisfy { $0.count == MissionState.maximumCellLength } }) else {
        throw PanelCheckError.failed("worst-case mission preview is not six full columns")
    }
    let worstName = "mission-running-worst-phone.png"
    try await renderMissionPhone(worst, to: directory.appendingPathComponent(worstName))
    files.append(worstName)

    let full = DarvisViewModel()
    full.guideLook = renderGuideLook
    full.loadPreview("mission-running")
    guard var state = full.tasks.first?.mission, let sample = state.rows.first else { throw PanelCheckError.failed("Missing running mission") }
    state.rows = (1...MissionState.maximumRows).map { MissionRow(id: $0, cells: sample.cells, sourceURL: sample.sourceURL) }
    full.tasks[0].mission = state
    heights["running-50-rows"] = try await renderMissionPanel(full, width: panelWidth, height: workspaceHeight,
                                                              to: directory.appendingPathComponent("mission-running-50-rows-panel.png"))
    files.append("mission-running-50-rows-panel.png")
    guard let few = heights["running"], let many = heights["running-50-rows"], few > 0, many > 0,
          many - few <= MissionCard.tableMaxHeight else {
        throw PanelCheckError.failed("Mission table did not stay bounded: 3 rows \(heights["running"] ?? 0), 50 rows \(heights["running-50-rows"] ?? 0)")
    }
    let summary = heights.sorted { $0.key < $1.key }.map { "\($0.key)=\(Int($0.value))" }.joined(separator: " ")
    print("DARVIS_MISSION_RENDER_OK: \(files.count) files; panel content heights (workspace \(Int(workspaceHeight))): \(summary)")
}

private final class ReportedHeight { var value: CGFloat = 0 }

@MainActor
private func renderMissionPanel(_ model: DarvisViewModel, width: CGFloat, height: CGFloat, to url: URL) async throws -> CGFloat {
    let reported = ReportedHeight()
    let content = DarvisNotchWorkspace(model: model, expanded: true, presentsPrompts: true, selectedTaskID: .constant(nil),
                                       onContentHeightChange: { reported.value = $0 })
        .frame(width: width, height: height)
        .background(DarvisTheme.notchCanvas)
        .environment(\.colorScheme, .dark)
        .environment(\.darvisNotch, true)
    try await renderMissionWindow(content, size: CGSize(width: width, height: height), dark: true, to: url)
    return reported.value
}

@MainActor
private func renderMissionPhone(_ model: DarvisViewModel, to url: URL) async throws {
    let size = CGSize(width: 375, height: 812)
    let content = DarvisConversationView(model: model)
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .light)
    try await renderMissionWindow(content, size: size, dark: false, to: url)
}

@MainActor
private func renderMissionWindow(_ content: some View, size: CGSize, dark: Bool, to url: URL) async throws {
    let hosting = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = hosting
    window.setFrameOrigin(NSPoint(x: 120, y: 100))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(600))
    hosting.layoutSubtreeIfNeeded()
    hosting.displayIfNeeded()
    do {
        try await captureNativeWindow(window, to: url)
    } catch {
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw error }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw error }
        try png.write(to: url, options: .atomic)
        print("MISSION_RENDER_VIEW_DRAW \(url.lastPathComponent): window capture failed (\(error))")
    }
}
