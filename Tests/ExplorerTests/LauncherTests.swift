import XCTest
import AppKit
import Carbon.HIToolbox
import ExplorerHotKey

final class LauncherTests: XCTestCase {
    @MainActor func testRegisteredShortcutRecognisesItsEventAndReleasesRegistration() throws {
        _ = NSApplication.shared
        let flags = UInt32(shiftKey | cmdKey | controlKey | optionKey)
        let code = UInt32(kVK_F18)
        var calls = 0
        var key = GlobalShortcut(code: code, modifiers: flags) { calls += 1 }
        guard key != nil else { throw XCTSkip("The test key is in use on this Mac") }
        // Deliver the handler's Carbon event to this test process only.
        var event: EventRef?
        XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event), noErr)
        let message = try XCTUnwrap(event)
        defer { ReleaseEvent(message) }
        var id = EventHotKeyID(signature: 0x45787072, id: 1)
        XCTAssertEqual(SetEventParameter(message, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id), noErr)
        XCTAssertEqual(SendEventToEventTarget(message, GetApplicationEventTarget()), noErr)
        XCTAssertEqual(calls, 1)
        key = nil
        XCTAssertNotNil(GlobalShortcut(code: code, modifiers: flags) { })
    }
}
