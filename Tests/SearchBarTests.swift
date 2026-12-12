import AppKit
import XCTest

@MainActor
final class SearchBarTests: XCTestCase {
    private func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? textFields(in: $0) }
    }

    func testALongCountStaysClearOfTheText() throws {
        _ = NSApplication.shared
        let bar = SearchBarView(frame: .zero)
        bar.total = 200_000
        bar.selected = 199_999
        bar.frame.size = bar.fittingSize
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(bar)
        bar.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(textFields(in: bar).first { $0.isEditable })
        let count = try XCTUnwrap(textFields(in: bar).first { !$0.isEditable })
        XCTAssertEqual(count.stringValue, "200000/200000")
        XCTAssertGreaterThanOrEqual(count.frame.minX, field.frame.maxX)
        XCTAssertGreaterThanOrEqual(count.frame.width, count.intrinsicContentSize.width)
    }

    func testTheBarKeepsItsWidthWhateverTheCount() {
        let bar = SearchBarView(frame: .zero)
        let usual = bar.fittingSize.width
        for (selected, total) in [(0, 1), (11, 99), (999, 1000), (199_999, 200_000)] {
            bar.total = total
            bar.selected = selected
            XCTAssertEqual(bar.fittingSize.width, usual, "\(total)")
        }
        bar.total = nil
        XCTAssertEqual(bar.fittingSize.width, usual)
    }
}
