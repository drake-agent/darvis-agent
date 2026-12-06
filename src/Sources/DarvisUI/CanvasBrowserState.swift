#if os(macOS)
import Foundation
import SwiftUI
import CoreGraphics
import DarvisCore

@MainActor @Observable
package final class CanvasBrowserWorkspace {
    package var notes: [CanvasBrowserNote] = []
    package var tiles: [CanvasBrowserTile] = []
    package var activity: [CanvasBrowserActivityEntry] = []
    package var runState: CanvasBrowserRunState = .idle
    package var activityExpanded = true
    package var focusedTileID: UUID?
    package var selectedTileID: UUID?
    package var autoFollow = true
    package var followTarget: (tileID: UUID, token: UUID)?
    package var barInput = ""
    package var barOpen = false
    package var previewImages: [UUID: CGImage] = [:]

    @ObservationIgnored package var webViewProvider: ((UUID) -> AnyView?)?
    @ObservationIgnored package var onExplore: ((String) -> Void)?
    @ObservationIgnored package var onDo: ((String) -> Void)?
    @ObservationIgnored package var onStop: (() -> Void)?
    @ObservationIgnored package var onResumeLogin: (() -> Void)?
    @ObservationIgnored package var onTileNavigate: ((UUID, String) -> Void)?
    @ObservationIgnored package var onTileBack: ((UUID) -> Void)?
    @ObservationIgnored package var onTileForward: ((UUID) -> Void)?
    @ObservationIgnored package var onTileReload: ((UUID) -> Void)?
    @ObservationIgnored package var onTileClose: ((UUID) -> Void)?
    @ObservationIgnored package var onTileOpenExternal: ((UUID) -> Void)?
    @ObservationIgnored package var onClearAll: (() -> Void)?

    @ObservationIgnored package var existingCanvasMaxY: () -> CGFloat = { 0 }

    package init() {}

    package var hasContent: Bool {
        !notes.isEmpty || !tiles.isEmpty || !activity.isEmpty || runState != .idle
    }

    package var edges: [CanvasBrowserEdge] {
        CanvasBrowserLayout.edges(notes: notes, tiles: tiles)
    }

    package func tile(id: UUID) -> CanvasBrowserTile? {
        tiles.first { $0.id == id }
    }

    package func addNote(prompt: String, at origin: CGPoint? = nil) -> CanvasBrowserNote {
        let place = origin ?? CanvasBrowserLayout.nextNoteOrigin(
            existingNotes: notes, existingTiles: tiles, existingCanvasMaxY: existingCanvasMaxY()
        )
        let note = CanvasBrowserNote(prompt: prompt, origin: place)
        notes.append(note)
        return note
    }

    package func addTile(url: URL, title: String = "", parentNoteID: UUID? = nil, parentTileID: UUID? = nil,
                         isActiveByAgent: Bool = false) -> CanvasBrowserTile {
        let note = parentNoteID.flatMap { id in notes.first { $0.id == id } }
        let origin = CanvasBrowserLayout.nextTileOrigin(
            forNote: note, existingTiles: tiles, size: CanvasBrowserTile.defaultSize,
            existingCanvasMaxY: existingCanvasMaxY()
        )
        if isActiveByAgent {
            for idx in tiles.indices { tiles[idx].isActiveByAgent = false }
        }
        let tile = CanvasBrowserTile(
            url: url, title: title, isLoading: true, origin: origin,
            parentNoteID: parentNoteID, parentTileID: parentTileID,
            isActiveByAgent: isActiveByAgent
        )
        tiles.append(tile)
        selectedTileID = tile.id
        if autoFollow {
            requestFollow(tileID: tile.id)
        }
        return tile
    }

    package func updateTile(_ id: UUID, _ mutate: (inout CanvasBrowserTile) -> Void) {
        guard let idx = tiles.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tiles[idx])
    }

    package func setActiveAgentTile(_ id: UUID?) {
        for idx in tiles.indices {
            let active = tiles[idx].id == id
            tiles[idx].isActiveByAgent = active
            if !active { tiles[idx].cursor = nil }
        }
        if let id, autoFollow {
            requestFollow(tileID: id)
        }
    }

    package func setCursor(on tileID: UUID, cursor: CanvasBrowserCursorState?) {
        guard let idx = tiles.firstIndex(where: { $0.id == tileID }) else { return }
        tiles[idx].cursor = cursor
    }

    package func removeTile(_ id: UUID) {
        tiles.removeAll { $0.id == id }
        previewImages.removeValue(forKey: id)
        if focusedTileID == id { focusedTileID = nil }
        if selectedTileID == id { selectedTileID = tiles.last?.id }
    }

    package func removeNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
    }

    package func moveTile(_ id: UUID, delta: CGSize) {
        guard let idx = tiles.firstIndex(where: { $0.id == id }) else { return }
        tiles[idx].origin.x += delta.width
        tiles[idx].origin.y += delta.height
    }

    package func moveNote(_ id: UUID, delta: CGSize) {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[idx].origin.x += delta.width
        notes[idx].origin.y += delta.height
    }

    package func resizeTile(_ id: UUID, to newSize: CGSize) {
        guard let idx = tiles.firstIndex(where: { $0.id == id }) else { return }
        let clamped = CGSize(
            width: min(max(newSize.width, CanvasBrowserTile.minSize.width), CanvasBrowserTile.maxSize.width),
            height: min(max(newSize.height, CanvasBrowserTile.minSize.height), CanvasBrowserTile.maxSize.height)
        )
        tiles[idx].size = clamped
    }

    package func appendNarration(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activity.append(.narration(id: UUID(), text: trimmed, at: Date()))
        trimActivityIfNeeded()
    }

    @discardableResult
    package func beginStep(icon: String, title: String, detail: String? = nil, tileID: UUID? = nil) -> UUID {
        let id = UUID()
        activity.append(.step(id: id, icon: icon, title: title, detail: detail, status: .running, tileID: tileID, at: Date()))
        trimActivityIfNeeded()
        return id
    }

    package func finishStep(_ id: UUID, title: String? = nil, detail: String? = nil, failed: Bool = false) {
        guard let idx = activity.firstIndex(where: { $0.id == id }) else { return }
        guard case .step(_, let icon, let oldTitle, let oldDetail, _, let tileID, let at) = activity[idx] else { return }
        activity[idx] = .step(
            id: id,
            icon: icon,
            title: title ?? oldTitle,
            detail: detail ?? oldDetail,
            status: failed ? .failed : .done,
            tileID: tileID,
            at: at
        )
    }

    package func requestFollow(tileID: UUID) {
        followTarget = (tileID: tileID, token: UUID())
    }

    package func clearActivity() {
        activity = []
        runState = .idle
        activityExpanded = true
    }

    package func resetAll() {
        notes = []
        tiles = []
        activity = []
        runState = .idle
        focusedTileID = nil
        selectedTileID = nil
        previewImages = [:]
        activityExpanded = true
        autoFollow = true
    }

    private func trimActivityIfNeeded() {
        if activity.count > 120 {
            activity.removeFirst(activity.count - 120)
        }
    }
}
#endif
