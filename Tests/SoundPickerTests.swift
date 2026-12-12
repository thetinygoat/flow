import AppKit
import SwiftUI
import XCTest

@MainActor
final class SoundPickerTests: XCTestCase {
    @Observable
    final class Model {
        var sound = "Ping"
    }

    func testASoundChangedOutsideThePickerIsNotPlayed() {
        _ = NSApplication.shared
        let model = Model()
        var played: [String] = []
        let picker = SoundPicker(selection: Binding(get: { model.sound }, set: { model.sound = $0 }), play: { played.append($0) })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: picker)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        model.sound = "Glass"
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(played, [])
    }

    func testAPickInThePickerIsPlayedOnce() {
        var sound = "Ping"
        var played: [String] = []
        let picked = SoundPicker.picking(Binding(get: { sound }, set: { sound = $0 })) { played.append($0) }
        picked.wrappedValue = "Glass"
        picked.wrappedValue = "Glass"
        XCTAssertEqual(sound, "Glass")
        XCTAssertEqual(played, ["Glass"])
    }
}
