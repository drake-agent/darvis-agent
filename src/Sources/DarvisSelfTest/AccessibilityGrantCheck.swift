import Foundation
import DarvisCore

extension SelfTest {
    static func accessibilityGrantCheck() throws {
        var watch = AccessibilityGrantWatch(trusted: false)
        try require(watch.update(trusted: true), "a: off, then on re-installs")
        try require(!watch.update(trusted: true), "b: on again does not re-install")
        try require(!watch.update(trusted: false), "c: turning off does not re-install")
        try require(watch.update(trusted: true), "c: on again after off re-installs")
        var granted = AccessibilityGrantWatch(trusted: true)
        try require(!granted.update(trusted: true), "d: on at launch, still on, does not re-install")
        print("ACCESSIBILITY_GRANT_OK")
    }
}
