import AppKit
import XCTest

@MainActor
final class PaneTreeViewTests: XCTestCase {
    func testAKeyboardResizeIsALayoutChange() throws {
        let runtime = try TestGhostty.runtime()
        // The window and the terminals go before the runtime they belong to.
        try autoreleasepool {
            let left = TerminalSurfaceView(runtime: runtime, startImmediately: false)
            let right = TerminalSurfaceView(runtime: runtime, startImmediately: false)
            let tree = PaneTree(leaf: left)
            tree.split(left, direction: .right, with: right)
            tree.root.setRatio(0.37)
            var resized = 0
            var changes = 0
            tree.onLayoutChange = { resized += 1 }
            tree.onChange = { changes += 1 }
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = PaneTreeView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            window.contentView = view
            view.show(tree)
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(resized, 0, "laying the panes out is not a change")
            XCTAssertEqual(tree.root.ratio, 0.37)
            let before = tree.root.ratio

            view.resize(left, direction: .right, amount: 40)
            XCTAssertNotEqual(tree.root.ratio, before)
            XCTAssertEqual(resized, 1)

            let moved = tree.root.ratio
            for width in [853.0, 900, 777, 1001, 640] {
                window.setContentSize(NSSize(width: width, height: 600))
                view.layoutSubtreeIfNeeded()
            }
            XCTAssertEqual(resized, 1, "resizing the window is not a change")
            XCTAssertEqual(tree.root.ratio, moved)
            XCTAssertEqual(changes, 0)
            _ = try XCTUnwrap(view.window)
        }
        withExtendedLifetime(runtime) {}
    }
}
