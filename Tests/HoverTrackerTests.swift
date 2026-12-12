import AppKit
import XCTest

@MainActor
final class HoverTrackerTests: XCTestCase {
    func testItTracksTheViewsVisiblePartOnlyWhileTheWindowIsKey() throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        let hover = HoverTracker()
        hover.track(view) {}
        let area = try XCTUnwrap(view.trackingAreas.first)
        XCTAssertTrue(area.owner === hover)
        XCTAssertEqual(area.options, [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect])
    }

    func testItReportsEachChange() throws {
        let hover = HoverTracker()
        var changes: [Bool] = []
        hover.track(NSView()) { [unowned hover] in changes.append(hover.isHovered) }
        let event = try XCTUnwrap(
            NSEvent.enterExitEvent(
                with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                trackingNumber: 0, userData: nil))
        hover.mouseEntered(with: event)
        hover.mouseEntered(with: event)
        hover.mouseExited(with: event)
        XCTAssertEqual(changes, [true, false])
    }
}
