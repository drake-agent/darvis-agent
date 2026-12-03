import Foundation
import DarvisHost

extension SelfTest {
    typealias CaptureRule = @Sendable (_ listed: [MomentApp], _ ownPID: Int32) -> (Int32) -> Bool

    static let captureAllowList: CaptureRule = { listed, own in
        let shown = CaptureSelection.shownPIDs(listed, ownPID: own, ownBundleID: "app.darvis")
        return { shown.contains($0) }
    }
    static let captureOwnPIDOnly: CaptureRule = { _, own in { $0 != own } }

    static func captureSelectionModeCheck() throws {
        let arguments = CommandLine.arguments
        try captureSelectionCheck(arguments.contains("--main-rule") ? captureOwnPIDOnly : captureAllowList,
                                  menuBar: arguments.contains("--no-menu-bar") ? false : CaptureSelection.includesMenuBar)
        print("DARVIS_CAPTURE_SELECTION_OK")
    }

    static func captureSelectionCheck(_ rule: CaptureRule = captureAllowList,
                                      menuBar: Bool = CaptureSelection.includesMenuBar) throws {
        try require(menuBar, "capture selection: the menu bar is in the screen picture")
        let own: Int32 = 500
        let listed = [MomentApp(name: "1Password", bundleID: "com.1password.1password", pid: 101),
                      MomentApp(name: "Bitwarden", bundleID: "com.bitwarden.desktop", pid: 102),
                      MomentApp(name: "Keychain Access", bundleID: "com.apple.keychainaccess", pid: 103),
                      MomentApp(name: "Passwords", bundleID: "com.apple.Passwords", pid: 104),
                      MomentApp(name: "KeePassXC", bundleID: "", pid: 105),
                      MomentApp(name: "Darvis", bundleID: "com.example.renamed", pid: own),
                      MomentApp(name: "Safari", bundleID: "com.apple.Safari", pid: 106)]
        let shows = rule(listed, own)
        for app in listed where app.name != "Safari" {
            try require(!shows(app.pid ?? -1), "capture selection: \(app.name) is not in the screen picture")
        }
        try require(shows(106), "capture selection: Safari is in the screen picture")
        try require(!shows(107), "capture selection: a Bitwarden pid not in the list (relaunched after the read) is not shown")
        try require(!shows(108), "capture selection: any process not in the list is not shown")
    }
}
