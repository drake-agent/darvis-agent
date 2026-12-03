import AppKit
import DarvisUI

struct NotchScreenInputs {
    var frame: CGRect
    var visibleFrame: CGRect
    var safeTop: CGFloat
    var auxiliaryLeftWidth: CGFloat?
    var auxiliaryRightWidth: CGFloat?
    var isBuiltIn: Bool
    var statusBarThickness: CGFloat
}

extension NotchScreenInputs {
    @MainActor
    init(screen: NSScreen) {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let builtIn = number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
        self.init(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeTop: screen.safeAreaInsets.top,
            auxiliaryLeftWidth: screen.auxiliaryTopLeftArea?.width,
            auxiliaryRightWidth: screen.auxiliaryTopRightArea?.width,
            isBuiltIn: builtIn,
            statusBarThickness: NSStatusBar.system.thickness
        )
    }

    @MainActor
    static func owningScreen(of panel: NSWindow?) -> NSScreen? {
        if let panel, panel.isVisible, let screen = panel.screen {
            return screen
        }
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return screen
        }
        return NSScreen.main
    }
}

struct NotchScreenReading {
    let frame: CGRect
    let safeTop: CGFloat
    let hardwareWidth: CGFloat
    let topClearance: CGFloat
    let menuBarHeight: CGFloat
    let display: DarvisNotchLookTiles.Display
    var blackBandHeight: CGFloat {
        hardwareWidth > 0 ? min(topClearance, max(safeTop, menuBarHeight)) : topClearance
    }

    init(_ inputs: NotchScreenInputs, preview: CGSize? = nil) {
        frame = inputs.frame
        safeTop = preview?.height ?? inputs.safeTop

        if let preview {
            hardwareWidth = preview.width
        } else if let left = inputs.auxiliaryLeftWidth, let right = inputs.auxiliaryRightWidth {
            hardwareWidth = inputs.frame.width - left - right
        } else {
            hardwareWidth = 0
        }

        topClearance = max(12, safeTop + 6)

        let barGap = inputs.frame.maxY - inputs.visibleFrame.maxY
        menuBarHeight = barGap > 0 ? barGap : inputs.statusBarThickness

        if hardwareWidth > 0 {
            display = .notched
        } else if preview != nil {
            display = .external
        } else {
            display = inputs.isBuiltIn ? .plain : .external
        }
    }
}

enum NotchShellGeometry {
    static let expandedWidth: CGFloat = 700
    static let expandedHeight: CGFloat = 580
    static let decisionHeight: CGFloat = 760
    static let bareWidth: CGFloat = 120

    static func frame(
        screenFrame: CGRect,
        safeTopInset: CGFloat,
        hardwareWidth: CGFloat = 0,
        expanded: Bool,
        minimal: Bool = false,
        breathing: Bool = false,
        stripWidth: CGFloat? = nil,
        decision: Bool = false,
        menuBarHeight: CGFloat = 24
    ) -> CGRect {
        let hasHousing = hardwareWidth > 0

        let smallWidth: CGFloat
        if breathing {
            smallWidth = hasHousing ? hardwareWidth : bareWidth
        } else if let stripWidth {
            smallWidth = stripWidth
        } else {
            smallWidth = hasHousing ? hardwareWidth + 112 : 164
        }
        let compactWidth = minimal ? smallWidth : max(380, hardwareWidth + 100)
        let width = min(expanded ? expandedWidth : compactWidth, max(0, screenFrame.width - 16))
            .rounded(.down)

        let compactHeight: CGFloat
        if minimal {
            compactHeight = hasHousing ? safeTopInset : menuBarHeight
        } else {
            compactHeight = safeTopInset + 64
        }
        let openHeight = decision ? decisionHeight : expandedHeight
        let height = min(expanded ? openHeight : compactHeight, max(0, screenFrame.height - 16))
            .rounded(.down)

        let x = (screenFrame.midX - width / 2).rounded(.toNearestOrAwayFromZero)
        let y = screenFrame.maxY - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func seedRect(hostSize: CGSize, shellSize: CGSize) -> CGRect {
        CGRect(x: (hostSize.width - shellSize.width) / 2, y: 0,
               width: shellSize.width, height: shellSize.height)
    }
}

struct NotchPanelLayout {
    let hostFrame: CGRect
    let shellSize: CGSize
    let foldedHeight: CGFloat
    let topClearance: CGFloat
    let hardwareWidth: CGFloat
    let display: DarvisNotchLookTiles.Display
    let menuBarHeight: CGFloat
    let blackBandHeight: CGFloat

    init(
        reading: NotchScreenReading,
        expanded: Bool,
        minimal: Bool,
        breathing: Bool,
        decision: Bool,
        stripWidth: CGFloat?
    ) {
        let hasHousing = reading.hardwareWidth > 0

        hostFrame = NotchShellGeometry.frame(
            screenFrame: reading.frame,
            safeTopInset: reading.topClearance,
            expanded: true,
            decision: decision
        )

        shellSize = NotchShellGeometry.frame(
            screenFrame: reading.frame,
            safeTopInset: (minimal && hasHousing) ? reading.safeTop : reading.topClearance,
            hardwareWidth: reading.hardwareWidth,
            expanded: expanded,
            minimal: minimal,
            breathing: breathing,
            stripWidth: stripWidth,
            menuBarHeight: reading.menuBarHeight
        ).size

        foldedHeight = NotchShellGeometry.frame(
            screenFrame: reading.frame,
            safeTopInset: hasHousing ? reading.safeTop : reading.topClearance,
            hardwareWidth: reading.hardwareWidth,
            expanded: false,
            minimal: true,
            menuBarHeight: reading.menuBarHeight
        ).height

        topClearance = reading.topClearance
        hardwareWidth = reading.hardwareWidth
        display = reading.display
        menuBarHeight = reading.menuBarHeight
        blackBandHeight = reading.blackBandHeight
    }
}
