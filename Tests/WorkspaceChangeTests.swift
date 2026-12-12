import XCTest

/// Every change to a workspace, tab or pane tree reaches the store's
/// `onChange` once, and no one has to fire it by hand.
final class WorkspaceChangeTests: XCTestCase {
    private var store: TestStore!
    private var workspace: WorkspaceModel<FakeLeaf>!
    private var tab: TestTab!
    private let a = FakeLeaf("a"), b = FakeLeaf("b")
    private var changes = 0
    private var layoutChanges = 0

    override func setUp() {
        store = TestStore()
        workspace = store.addWorkspace()
        tab = TestTab(leaf: a)
        workspace.add(tab)
        tab.split(a, direction: .right, with: b)
        store.onChange = { [unowned self] in changes += 1 }
        store.onLayoutChange = { [unowned self] in layoutChanges += 1 }
    }

    private func assertOneChange(_ name: String, _ mutate: () -> Void) {
        changes = 0
        mutate()
        XCTAssertEqual(changes, 1, name)
    }

    func testEveryMutatorReportsOnce() {
        let other = TestTab(leaf: FakeLeaf("c"))
        let c = FakeLeaf("d")
        let second = store.addWorkspace()
        assertOneChange("add tab") { workspace.add(other) }
        assertOneChange("select tab") { workspace.select(tab) }
        assertOneChange("remove tab") { workspace.remove(other) }
        assertOneChange("focus") { tab.focus(a) }
        assertOneChange("split") { tab.split(b, direction: .down, with: c) }
        assertOneChange("remove focused pane") { tab.removePane(c) }
        assertOneChange("remove other pane") {
            tab.split(b, direction: .down, with: c)
            tab.focus(a)
            changes = 0
            tab.removePane(c)
        }
        XCTAssertTrue(tab.focusedLeaf === a, "a pane closing in the background leaves focus where it was")
        assertOneChange("toggle zoom") { tab.panes.toggleZoom(a) }
        assertOneChange("unzoom") { tab.panes.unzoom() }
        tab.panes.root.setRatio(0.3)
        assertOneChange("equalize") { tab.panes.equalize() }
        assertOneChange("rename") { workspace.rename(to: "api") }
        assertOneChange("clear name") { workspace.rename(to: nil) }
        assertOneChange("move") { store.move(second, toInsertionIndex: 0) }
        assertOneChange("select workspace") { store.select(workspace) }
        assertOneChange("add workspace") { store.addWorkspace() }
        assertOneChange("remove workspace") { store.remove(second) }
    }

    func testChangingNothingReportsNothing() {
        tab.focus(b)
        changes = 0
        tab.focus(b)
        workspace.select(tab)
        store.select(workspace)
        workspace.rename(to: nil)
        tab.panes.unzoom()
        tab.panes.equalize()
        tab.focus(FakeLeaf("elsewhere"))
        _ = tab.panes.remove(FakeLeaf("elsewhere"))
        XCTAssertEqual(changes, 0)
    }

    func testABatchReportsOnceAtTheEndOfTheOutermost() {
        changes = 0
        store.performBatch {
            tab.focus(a)
            tab.panes.toggleZoom(a)
            workspace.rename(to: "api")
            store.performBatch {
                tab.panes.unzoom()
                store.addWorkspace()
            }
            XCTAssertEqual(changes, 0)
        }
        XCTAssertEqual(changes, 1)
        store.performBatch {}
        XCTAssertEqual(changes, 1)
    }

    func testAMovedDividerIsALayoutChangeOnly() {
        tab.panes.root.setRatio(0.3)
        XCTAssertEqual(layoutChanges, 1)
        XCTAssertEqual(changes, 0)
        tab.panes.root.setRatio(0.3)
        XCTAssertEqual(layoutChanges, 1, "the same ratio again")
        let c = FakeLeaf("c")
        tab.split(b, direction: .down, with: c)
        tab.panes.node(for: c)?.parent?.setRatio(0.8)
        XCTAssertEqual(layoutChanges, 2, "a nested divider")
    }

    func testARemovedTabOrWorkspaceNoLongerReports() {
        let removedTab = TestTab(leaf: FakeLeaf("c"))
        workspace.add(removedTab)
        workspace.remove(removedTab)
        let second = store.addWorkspace()
        let inSecond = TestTab(leaf: FakeLeaf("d"))
        second.add(inSecond)
        store.remove(second)
        changes = 0
        layoutChanges = 0
        removedTab.panes.split(removedTab.focusedLeaf, direction: .right, with: FakeLeaf("e"))
        removedTab.panes.root.setRatio(0.2)
        second.rename(to: "gone")
        inSecond.split(inSecond.focusedLeaf, direction: .down, with: FakeLeaf("f"))
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(layoutChanges, 0)
    }
}
