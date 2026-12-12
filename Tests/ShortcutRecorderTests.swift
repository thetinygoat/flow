import AppKit
import XCTest

@MainActor
final class ShortcutRecorderTests: XCTestCase {
    func testStopsRecordingWhenItsWindowStopsBeingKey() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let recorder = ShortcutRecorderView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        window.contentView?.addSubview(recorder)
        XCTAssertTrue(window.makeFirstResponder(recorder))
        XCTAssertTrue(recorder.isRecording)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertFalse(window.firstResponder === recorder)
    }

    func testAnotherWindowResigningIsIgnored() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let recorder = ShortcutRecorderView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        window.contentView?.addSubview(recorder)
        window.makeFirstResponder(recorder)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: NSWindow())
        XCTAssertTrue(recorder.isRecording)
    }
}
