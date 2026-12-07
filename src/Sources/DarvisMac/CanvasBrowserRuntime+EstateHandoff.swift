import Foundation
import WebKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
extension CanvasBrowserRuntime {
    func makeEstateBrowserDriver(config: EstateBrowserConfig, startedAt: Date) -> any CanvasBrowserDriver {
        activeRemoteStartedAt = startedAt
        let callbacks = EstateBrowserCallbacks(
            onViewerReady: { [weak self] driverTileID, sessionID, viewerURL in
                await MainActor.run {
                    guard let self else { return }
                    self.remoteSessionByDriverTile[driverTileID] = sessionID
                    let tile = self.spawnTile(url: viewerURL, parentNoteID: self.currentNoteID, parentTileID: nil, byAgent: true)
                    self.canvasTileByDriverTile[driverTileID] = tile.id
                }
            },
            onHandoffRequested: { [weak self] driverTileID, host, _ in
                await MainActor.run {
                    guard let self else { return }
                    let canvasTileID = self.canvasTileByDriverTile[driverTileID] ?? driverTileID
                    let sessionID = self.remoteSessionByDriverTile[driverTileID]
                    self.activeRemoteHandoffSessionID = sessionID
                    self.activeRemoteHandoffTileID = canvasTileID
                    self.workspace.updateTile(canvasTileID) { $0.needsLogin = true }
                    self.workspace.runState = .waitingForLogin(tileID: canvasTileID, host: host, startedAt: startedAt)
                    if let sessionID {
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            let helper = PhoneLiveBrowserModel()
                            if let controlURL = await helper.mintControlViewerURL(sessionID: sessionID, deviceID: "darvis-mac-canvas"),
                               let web = self.webViews[canvasTileID] {
                                web.load(URLRequest(url: controlURL))
                            } else {
                                let reason = helper.notice ?? "사람용 브라우저 접속 키가 없어 제어 화면을 열지 못했습니다"
                                self.workspace.appendNarration(reason)
                                self.workspace.runState = .waitingForLogin(
                                    tileID: canvasTileID,
                                    host: "\(host) · 접속 키 확인 필요",
                                    startedAt: startedAt
                                )
                            }
                        }
                    }
                }
            },
            onNarration: { [weak self] text in
                await MainActor.run {
                    self?.workspace.appendNarration(text)
                }
            },
            onHeadline: { [weak self] text in
                await MainActor.run {
                    self?.workspace.runState = .running(headline: text, startedAt: startedAt)
                }
            }
        )
        return EstateBrowserDriver(config: config, callbacks: callbacks)
    }

    func resumeRemoteHandoffIfNeeded() -> Bool {
        guard let remoteSID = activeRemoteHandoffSessionID else { return false }
        let tileID = activeRemoteHandoffTileID
        let startedAt = activeRemoteStartedAt ?? Date()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let helper = PhoneLiveBrowserModel()
            let ok = await helper.handback(remoteSID)
            guard ok else {
                self.workspace.appendNarration(helper.notice ?? "제어권 반납을 확인하지 못했습니다")
                return
            }
            self.activeRemoteHandoffSessionID = nil
            self.activeRemoteHandoffTileID = nil
            if let tileID {
                self.workspace.updateTile(tileID) { $0.needsLogin = false }
            }
            self.workspace.runState = .running(headline: "이어서 진행 중", startedAt: startedAt)
        }
        return true
    }
}
