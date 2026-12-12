import AppKit
import XCTest

@MainActor
final class AgentMarkViewTests: XCTestCase {
    private func window(with view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    func testAHiddenMarkDoesNotSpin() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is on")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let mark = AgentMarkView()
        container.addSubview(mark)
        container.isHidden = true
        let window = window(with: container)
        defer { window.close() }
        mark.indicator = .working
        XCTAssertFalse(mark.isSpinning)
        container.isHidden = false
        XCTAssertTrue(mark.isSpinning)
        container.isHidden = true
        XCTAssertFalse(mark.isSpinning)
    }

    func testTheBadgeIsMadeOnlyWhenItShows() {
        let mark = AgentMarkView()
        mark.indicator = .working
        mark.indicator = nil
        XCTAssertFalse(mark.subviews.contains { $0 is NSGlassEffectView })
        mark.indicator = .waiting
        XCTAssertEqual(mark.subviews.filter { $0 is NSGlassEffectView }.count, 1)
        mark.indicator = .done
        mark.indicator = nil
        XCTAssertEqual(mark.subviews.filter { $0 is NSGlassEffectView }.count, 1, "made once")
        XCTAssertTrue(mark.subviews.first { $0 is NSGlassEffectView }?.isHidden == true)
    }
}
