import AppKit
import XCTest

final class MainWindowControllerTests: XCTestCase {
    private let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)

    func testANewWindowCascadesFromTheFrontOne() {
        let front = NSRect(x: 100, y: 100, width: 1100, height: 700)
        XCTAssertEqual(MainWindowController.cascaded(from: front, in: visible), NSRect(x: 124, y: 76, width: 1100, height: 700))
    }

    func testACascadeStaysOnTheScreen() {
        let atTheCorner = NSRect(x: 340, y: 0, width: 1100, height: 700)
        XCTAssertEqual(MainWindowController.cascaded(from: atTheCorner, in: visible), NSRect(x: 340, y: 0, width: 1100, height: 700))
        let onASecondScreen = NSRect(x: 2000, y: 300, width: 1100, height: 700)
        let second = NSRect(x: 1440, y: 200, width: 1600, height: 900)
        XCTAssertEqual(MainWindowController.cascaded(from: onASecondScreen, in: second), NSRect(x: 1940, y: 276, width: 1100, height: 700))
    }

    func testAWindowTallerThanTheScreenKeepsItsTopOnIt() {
        let tall = NSRect(x: 0, y: 0, width: 600, height: 1000)
        let frame = MainWindowController.cascaded(from: tall, in: visible)
        XCTAssertEqual(frame.maxY, visible.maxY)
        XCTAssertEqual(frame.minX, 24)
    }
}
