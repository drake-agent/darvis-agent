import Foundation
import Observation
import DarvisCore
#if os(iOS)
import UIKit
#endif

public protocol MissionWindowSource: Sendable {
    func missionShot(_ id: UUID) async throws -> MissionShot
    func missionFront(_ id: UUID) async throws
    func missionResume(_ id: UUID) async throws
}

extension RemoteClient: MissionWindowSource {}

@MainActor @Observable package final class PhoneMissionWindow: Identifiable {
    package enum Action: Equatable { case front, resume }

    package static let interval: Duration = .milliseconds(2_500)

    package let taskID: UUID
    package nonisolated var id: UUID { taskID }
    package private(set) var shot: MissionShot?
    #if os(iOS)
    package private(set) var decodedImage: UIImage?
    #endif
    package private(set) var isOld = false
    package private(set) var notice: String?
    package private(set) var acting: Action?
    @ObservationIgnored private let source: any MissionWindowSource

    package init(taskID: UUID, source: any MissionWindowSource) {
        self.taskID = taskID
        self.source = source
    }

    package func run() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: Self.interval)
        }
    }

    package func refresh() async {
        do {
            let next = try await source.missionShot(taskID)
            guard !Task.isCancelled, next.taskID == taskID else { return }
            if shot.map({ next.takenAt > $0.takenAt }) ?? true {
                #if os(iOS)
                let jpeg = next.jpeg
                let prepared: UIImage? = await Task.detached(priority: .userInitiated) {
                    guard let raw = UIImage(data: jpeg) else { return nil }
                    return raw.preparingForDisplay() ?? raw
                }.value
                guard !Task.isCancelled else { return }
                decodedImage = prepared
                #endif
                shot = next
            }
            isOld = false
            notice = nil
        } catch {
            guard !Task.isCancelled else { return }
            isOld = shot != nil
            notice = error.localizedDescription
        }
    }

    package func perform(_ action: Action) async {
        guard acting == nil else { return }
        acting = action
        defer { acting = nil }
        do {
            switch action {
            case .front: try await source.missionFront(taskID)
            case .resume: try await source.missionResume(taskID)
            }
            notice = nil
        } catch {
            notice = error.localizedDescription
        }
    }
}

extension DarvisViewModel {
    package var offersMissionWindow: Bool {
        #if os(iOS)
        return isDemo || (reachesMac && supportsMissionWindow && remoteClient != nil)
        #else
        return false
        #endif
    }

    public func openMissionWindow(_ task: TaskRecord) {
        #if os(iOS)
        if isDemo {
            missionWindow = PhoneMissionWindow(taskID: task.id, source: PreviewMissionWindowSource(paused: task.mission?.needsPerson != nil))
            return
        }
        #endif
        guard offersMissionWindow, let source = remoteClient else { return }
        missionWindow = PhoneMissionWindow(taskID: task.id, source: source)
    }
}

#if os(iOS)
import SwiftUI
import UIKit

package struct PhoneMissionWindowView: View {
    @Bindable var window: PhoneMissionWindow
    let model: DarvisViewModel
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    package init(window: PhoneMissionWindow, model: DarvisViewModel, onClose: @escaping () -> Void) {
        self.window = window; self.model = model; self.onClose = onClose
    }

    private var task: TaskRecord? { model.task(id: window.taskID) }
    private var waiting: Bool { task?.status == .running && task?.mission?.needsPerson != nil }

    private var stateLine: String {
        guard let task else { return "임무 없음" }
        if let reason = task.mission?.needsPerson, task.status == .running { return "\(reason) · \(StatusWord.stopped)" }
        if task.status.isTerminal { return task.status.title }
        return "\(StatusWord.working) · \(task.mission?.rows.count ?? 0) 찾음"
    }

    package var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
                    if let task {
                        Text(verbatim: task.title)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    picture
                    HStack(spacing: DarvisSpace.compact.value) {
                        if waiting {
                            Image(systemName: "lock.fill").foregroundStyle(DarvisTheme.attention(for: scheme))
                        } else if task?.status == .running {
                            ProgressView().controlSize(.small)
                        }
                        Text(verbatim: stateLine)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(waiting ? DarvisTheme.attention(for: scheme) : Color.primary)
                    }
                    .accessibilityElement(children: .combine)
                    if let notice = window.notice {
                        Text(verbatim: notice)
                            .font(.caption)
                            .foregroundStyle(.darvisSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if waiting { actions }
                }
                .darvisPadding(.regular)
            }
            .navigationTitle("창 보기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기", systemImage: "xmark") { onClose() }.labelStyle(.iconOnly).accessibilityLabel("창 보기 닫기")
                }
            }
        }
        .tint(DarvisTheme.accent(for: scheme))
        .task { await window.run() }
    }

    @ViewBuilder private var picture: some View {
        if let shot = window.shot, let image = window.decodedImage {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .darvisCorner(.field)
                    .opacity(window.isOld ? DarvisOpacity.disabled.value : 1)
                    .overlay(alignment: .topLeading) {
                        if window.isOld {
                            Text("이전 그림")
                                .font(.caption.weight(.semibold))
                                .darvisPadding(.horizontal, .compact)
                                .darvisPadding(.vertical, .tight)
                                .background(.thinMaterial, in: Capsule())
                                .darvisPadding(.compact)
                        }
                    }
                    .accessibilityLabel("Mac의 Chrome 임무 창")
                Text(verbatim: "\(shot.takenAt.formatted(date: .omitted, time: .standard)) 그림\(window.isOld ? " · 이전 그림" : "")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.darvisSecondary)
            }
        } else {
            VStack(spacing: DarvisSpace.compact.value) {
                if window.notice == nil { ProgressView() }
                Text(window.notice == nil ? "그림 기다리는 중" : "그림 없음")
                    .font(.callout)
                    .foregroundStyle(.darvisSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 220) // design-ok:
            .background(DarvisTheme.cardFill(for: scheme), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value))
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text("Mac에서 로그인 · 끝나면 다시 맡기기")
                .font(.caption)
                .foregroundStyle(.darvisSecondary)
            HStack(spacing: DarvisSpace.regular.value) {
                Button {
                    Task { await window.perform(.front) }
                } label: {
                    Label("Mac에서 하기", systemImage: "macbook")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    Task { await window.perform(.resume) }
                } label: {
                    Group {
                        if window.acting == .resume { ProgressView() } else { Label("다시 맡기기", systemImage: "play.fill") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .disabled(window.acting != nil || !model.reachesMac && !model.isDemo)
        }
    }
}

package actor PreviewMissionWindowSource: MissionWindowSource {
    package let paused: Bool
    private var served = false
    package init(paused: Bool) { self.paused = paused }

    package func missionShot(_ id: UUID) async throws -> MissionShot {
        if paused {
            guard !served else { throw DarvisError.unsupported("로그인 화면 · 새 그림 없음") }
            served = true
        }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 590, height: 430))
        let image = renderer.image { context in
            UIColor.systemGray6.setFill(); context.fill(CGRect(x: 0, y: 0, width: 590, height: 430))
            UIColor.systemGray4.setFill(); context.fill(CGRect(x: 0, y: 0, width: 590, height: 34))
            UIColor.white.setFill(); context.fill(CGRect(x: 90, y: 8, width: 410, height: 18))
            let title: NSString = "예시 카페 · 회원 후기 게시판" // copy:fixture
            title.draw(at: CGPoint(x: 30, y: 60), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 26)]) // design-ok:
            for row in 0..<6 {
                UIColor.systemGray3.setFill(); context.fill(CGRect(x: 30, y: 120 + row * 46, width: 380 - row * 30, height: 16))
                UIColor.systemGray5.setFill(); context.fill(CGRect(x: 30, y: 142 + row * 46, width: 520, height: 10))
            }
        }
        guard let data = image.jpegData(compressionQuality: 0.7) else { throw DarvisError.invalidRequest }
        return MissionShot(taskID: id, jpeg: data, takenAt: paused ? Date().addingTimeInterval(-40) : Date()) // pattern-ok:
    }

    package func missionFront(_ id: UUID) async throws {}
    package func missionResume(_ id: UUID) async throws {}
}
#endif
