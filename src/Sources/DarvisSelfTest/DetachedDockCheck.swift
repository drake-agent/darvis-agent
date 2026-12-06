import Foundation
import DarvisUI

func detachedDockCheck() throws {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 0, width: 1512, height: 945)
    let size = DetachedConversationDock.defaultSize
    let pointer = CGPoint(x: 756, y: 945 - DetachedConversationDock.tearDistance)
    let torn = DetachedConversationDock.tornFrame(pointer: pointer, size: size, headerHeight: 44, visible: visible)
    try require(torn.size == size && abs(torn.midX - pointer.x) < 0.5 && abs(torn.maxY - (pointer.y + 22)) < 0.5,
                "detached-dock: a tear puts the header's middle under the pointer")
    try require(!DetachedConversationDock.arms(window: torn, visible: visible)
                    && DetachedConversationDock.docks(window: torn, visible: visible, screen: screen) == false,
                "detached-dock: the window just torn off near the top is neither out nor docked")
    let corner = DetachedConversationDock.tornFrame(pointer: CGPoint(x: 5, y: 40), size: size, headerHeight: 44, visible: visible)
    try require(visible.contains(corner), "detached-dock: a tear at a screen corner keeps the window on the screen")
    let out = torn.offsetBy(dx: 0, dy: -200)
    try require(DetachedConversationDock.arms(window: out, visible: visible), "detached-dock: dragged down, the window is out")
    let followed = DetachedConversationDock.followedOrigin(pointer: CGPoint(x: 756, y: 2000), grab: CGPoint(x: 280, y: 658),
                                                           height: size.height, visible: visible)
    let top = CGRect(origin: followed, size: size)
    try require(abs(top.maxY - visible.maxY) < 0.5, "detached-dock: a followed window stops at the top of the usable screen")
    try require(DetachedConversationDock.docks(window: top, visible: visible, screen: screen),
                "detached-dock: back at the top under the notch, the window docks")
    try require(!DetachedConversationDock.docks(window: top.offsetBy(dx: -700, dy: 0), visible: visible, screen: screen),
                "detached-dock: at the top but off to the side (not under the notch), it stays a window")
}
