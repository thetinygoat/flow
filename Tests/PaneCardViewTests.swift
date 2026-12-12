import AppKit
import XCTest

@MainActor
final class PaneCardViewTests: XCTestCase {
    func testTheCardFillsAroundItsTerminalWithoutABitmap() throws {
        let runtime = try TestGhostty.runtime(config: "confirm-close-surface = false\n")
        try autoreleasepool {
            let surface = TerminalSurfaceView(runtime: runtime, startImmediately: false)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let card = PaneCardView(surface: surface)
            card.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
            window.contentView = card
            card.colors = WindowColors(background: .black, foreground: .white, opacity: 0.8)
            card.dimColor = NSColor.black.withAlphaComponent(0.3)
            card.layoutSubtreeIfNeeded()
            card.display()
            XCTAssertNil(card.layer?.contents, "no backing bitmap")
            let fill = try XCTUnwrap(card.subviews.first)
            XCTAssertNil(fill.hitTest(NSPoint(x: 1, y: 1)), "clicks go to the card")
            let shapes = try XCTUnwrap(fill.layer?.sublayers as? [CAShapeLayer])
            XCTAssertEqual(shapes.count, 2)
            for shape in shapes {
                XCTAssertEqual(shape.fillRule, .evenOdd)
                XCTAssertEqual(shape.path?.boundingBox, card.bounds)
                XCTAssertTrue(try XCTUnwrap(shape.path).contains(NSPoint(x: 1, y: 1), using: .evenOdd), "around the terminal")
                XCTAssertFalse(
                    try XCTUnwrap(shape.path).contains(NSPoint(x: surface.frame.midX, y: surface.frame.midY), using: .evenOdd), "not under it")
            }
            XCTAssertNotNil(shapes[1].fillColor, "dimmed")
            card.dimColor = nil
            XCTAssertNil(shapes[1].fillColor)
            _ = try XCTUnwrap(try XCTUnwrap(shapes[0].fillColor).alpha == 0.8 ? shapes[0] : nil, "the pane colour, translucent")
        }
    }
}
