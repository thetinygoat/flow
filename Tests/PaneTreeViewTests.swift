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

    func testOnlyPanesAlongTheTopAreInTheTopRow() {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c"), d = FakeLeaf("d")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .down, with: b)
        tree.split(b, direction: .down, with: c)
        tree.node(for: a)?.parent?.setRatio(0.37)
        XCTAssertEqual(PaneTreeView.topRow(of: tree).map(\.title), ["a"])
        tree.split(a, direction: .right, with: d)
        XCTAssertEqual(PaneTreeView.topRow(of: tree).map(\.title), ["a", "d"])
        tree.toggleZoom(c)
        XCTAssertEqual(PaneTreeView.topRow(of: tree).map(\.title), ["c"])
    }

    func testOnlyTheTopCardIsInTheTitlebarRowAndNoneBelowATabBar() throws {
        let runtime = try TestGhostty.runtime()
        autoreleasepool {
            let panes = (0..<3).map { _ in TerminalSurfaceView(runtime: runtime, startImmediately: false) }
            let tree = PaneTree(leaf: panes[0])
            tree.split(panes[0], direction: .down, with: panes[1])
            tree.split(panes[1], direction: .down, with: panes[2])
            let view = PaneTreeView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            view.show(tree)
            @MainActor func rows() -> [Bool] {
                panes.map { surface in (surface.superview as? PaneCardView)?.isInTitlebarRow ?? false }
            }
            XCTAssertNotNil(panes[0].superview as? PaneCardView)
            XCTAssertEqual(rows(), [true, false, false])
            view.reachesTitlebarRow = false
            XCTAssertEqual(rows(), [false, false, false])
            view.reachesTitlebarRow = true
            XCTAssertEqual(rows(), [true, false, false])
        }
        withExtendedLifetime(runtime) {}
    }

    func testATabBarTakesTheTopRowFromThePanes() throws {
        let runtime = try TestGhostty.runtime()
        autoreleasepool {
            let area = TerminalAreaViewController()
            area.loadView()
            let workspace = Workspace()
            workspace.add(TerminalTab(leaf: TerminalSurfaceView(runtime: runtime, startImmediately: false)))
            area.show(workspace)
            XCTAssertTrue(area.paneTreeView.reachesTitlebarRow)
            workspace.add(TerminalTab(leaf: TerminalSurfaceView(runtime: runtime, startImmediately: false)))
            area.show(workspace)
            XCTAssertFalse(area.paneTreeView.reachesTitlebarRow)
        }
        withExtendedLifetime(runtime) {}
    }
}
