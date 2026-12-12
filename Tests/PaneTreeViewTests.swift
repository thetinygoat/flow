import AppKit
import XCTest

@MainActor
final class PaneTreeViewTests: XCTestCase, @preconcurrency PaneTreeViewDelegate {
    private var resized = 0

    func paneTree(_ view: PaneTreeView, split surface: TerminalSurfaceView, direction: SplitDirection) {}
    func paneTree(_ view: PaneTreeView, toggleZoomOf surface: TerminalSurfaceView) {}
    func paneTree(_ view: PaneTreeView, close surface: TerminalSurfaceView) {}
    func paneTreeDidResizeSplit(_ view: PaneTreeView) { resized += 1 }

    func testAKeyboardResizeChangesTheRatioAndAsksForASave() throws {
        let runtime = try TestGhostty.runtime()
        let left = TerminalSurfaceView(runtime: runtime, startImmediately: false)
        let right = TerminalSurfaceView(runtime: runtime, startImmediately: false)
        let tree = PaneTree(leaf: left)
        tree.split(left, direction: .right, with: right)
        let view = PaneTreeView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.delegate = self
        view.show(tree)
        view.layoutSubtreeIfNeeded()
        let before = tree.root.ratio
        XCTAssertEqual(resized, 0, "laying the panes out is not a change")

        view.resize(left, direction: .right, amount: 40)
        XCTAssertNotEqual(tree.root.ratio, before)
        XCTAssertEqual(resized, 1)

        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(resized, 1)
    }
}
