import AppKit
import XCTest

@MainActor
final class SymbolButtonTests: XCTestCase {
    func testAMissingSymbolGivesABlankImage() {
        let image = NSImage.symbol("no.such.symbol.anywhere", description: "Nothing")
        XCTAssertEqual(image.size, NSSize(width: 16, height: 16))
        XCTAssertEqual(image.accessibilityDescription, "Nothing")
    }

    func testAButtonShowsOnlyItsSymbol() {
        let button = NSButton.symbol("xmark", description: "Close", toolTip: true, configuration: .init(pointSize: 9, weight: .semibold))
        XCTAssertFalse(button.isBordered)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.toolTip, "Close")
        XCTAssertEqual(button.image?.accessibilityDescription, "Close")
        XCTAssertNotNil(button.symbolConfiguration)
        XCTAssertNil(NSButton.symbol("xmark", description: "Close").toolTip, "a tooltip only when asked")
    }
}
