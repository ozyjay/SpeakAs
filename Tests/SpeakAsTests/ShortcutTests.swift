import Carbon
import XCTest
@testable import SpeakAs

final class ShortcutTests: XCTestCase {
    func testShortcutTogglesOncePerPress() {
        var shortcut = ShortcutPress()
        XCTAssertFalse(shortcut.shouldToggle(kind: UInt32(kEventRawKeyDown)))
        XCTAssertTrue(shortcut.shouldToggle(kind: UInt32(kEventHotKeyPressed)))
        XCTAssertFalse(shortcut.shouldToggle(kind: UInt32(kEventHotKeyPressed)))
        XCTAssertFalse(shortcut.shouldToggle(kind: UInt32(kEventHotKeyReleased)))
        XCTAssertTrue(shortcut.shouldToggle(kind: UInt32(kEventHotKeyPressed)))
    }
}
