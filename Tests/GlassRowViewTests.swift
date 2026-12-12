import AppKit
import XCTest

@MainActor
final class GlassRowViewTests: XCTestCase {
    private func selected(_ row: GlassRowView) -> NSRect? {
        row.frame = NSRect(x: 0, y: 0, width: 200, height: 44)
        row.isSelected = true
        row.layoutSubtreeIfNeeded()
        return row.selectionFrame
    }

    func testTheSidebarsSelectionKeepsItsPlace() {
        XCTAssertEqual(selected(WorkspaceRowView()), NSRect(x: 6.5, y: 1, width: 193.5, height: 42))
    }

    func testThePalettesSelectionKeepsItsPlace() {
        XCTAssertEqual(selected(PaletteRowView()), NSRect(x: 5, y: 0, width: 190, height: 44))
    }

    func testAnUnselectedRowHasNoGlass() {
        let row = PaletteRowView()
        _ = selected(row)
        row.isSelected = false
        XCTAssertNil(row.selectionFrame)
    }
}
