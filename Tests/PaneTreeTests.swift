import XCTest

final class PaneTreeTests: XCTestCase {
    func testSplitRightPutsNewLeafSecond() {
        let a = FakeLeaf("a"), b = FakeLeaf("b")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)

        XCTAssertEqual(tree.root.axis, .horizontal)
        XCTAssertTrue(tree.root.children?.first.leaf === a)
        XCTAssertTrue(tree.root.children?.second.leaf === b)
        XCTAssertTrue(tree.root.children?.first.parent === tree.root)
        XCTAssertEqual(tree.leaves.map(\.title), ["a", "b"])
    }

    func testSplitLeftAndUpPutNewLeafFirst() {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .left, with: b)
        XCTAssertEqual(tree.root.axis, .horizontal)
        XCTAssertEqual(tree.leaves.map(\.title), ["b", "a"])

        tree.split(a, direction: .up, with: c)
        let aNode = tree.node(for: a)
        XCTAssertEqual(aNode?.parent?.axis, .vertical)
        XCTAssertEqual(tree.leaves.map(\.title), ["b", "c", "a"])
    }

    func testSplitBumpsVersion() {
        let a = FakeLeaf("a")
        let tree = TestTree(leaf: a)
        let before = tree.version
        tree.split(a, direction: .down, with: FakeLeaf("b"))
        XCTAssertEqual(tree.version, before + 1)
    }

    func testRemoveCollapsesSiblingIntoParent() {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        tree.split(b, direction: .down, with: c)

        let next = tree.remove(b)
        XCTAssertTrue(next === c)
        XCTAssertEqual(tree.leaves.map(\.title), ["a", "c"])
        XCTAssertTrue(tree.root.children?.second.leaf === c)
        XCTAssertTrue(tree.root.children?.second.parent === tree.root)
    }

    func testRemoveNestedSplitReparentsChildren() {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        tree.split(b, direction: .down, with: c)

        _ = tree.remove(a)
        XCTAssertEqual(tree.root.axis, .vertical)
        XCTAssertTrue(tree.root.children?.first.leaf === b)
        XCTAssertTrue(tree.root.children?.second.leaf === c)
        XCTAssertTrue(tree.root.children?.first.parent === tree.root)
        XCTAssertTrue(tree.root.children?.second.parent === tree.root)
    }

    func testSplitThenRemoveLeavesASingleLeaf() {
        let a = FakeLeaf("a"), b = FakeLeaf("b")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .down, with: b)
        _ = tree.remove(b)
        XCTAssertTrue(tree.root.leaf === a)
        XCTAssertNil(tree.root.axis)
        XCTAssertNil(tree.root.children)
        XCTAssertNil(tree.node(for: b))
    }

    func testRatiosStayClearOfTheEdges() {
        let a = FakeLeaf("a")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: FakeLeaf("b"))
        for (value, expected) in [(0.0, 0.05), (-3, 0.05), (1, 0.95), (7, 0.95), (.nan, 0.5), (.infinity, 0.5), (0.3, 0.3)] as [(CGFloat, CGFloat)] {
            tree.root.setRatio(value)
            XCTAssertEqual(tree.root.ratio, expected, "\(value)")
        }
    }

    func testRemoveLastLeafReturnsNil() {
        let a = FakeLeaf("a")
        let tree = TestTree(leaf: a)
        XCTAssertNil(tree.remove(a))
        XCTAssertTrue(tree.contains(a))
    }

    func testEqualizeResetsRatios() {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        tree.split(b, direction: .down, with: c)
        tree.root.setRatio(0.2)
        tree.root.children?.second.setRatio(0.9)

        tree.equalize()
        XCTAssertEqual(tree.root.ratio, 0.5)
        XCTAssertEqual(tree.root.children?.second.ratio, 0.5)
    }

    func testPreviousAndNextWrapAround() {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        tree.split(b, direction: .right, with: c)

        XCTAssertTrue(tree.neighbor(of: c, direction: .next) === a)
        XCTAssertTrue(tree.neighbor(of: a, direction: .previous) === c)
        XCTAssertTrue(tree.neighbor(of: a, direction: .next) === b)
    }

    /// a b
    /// c d
    private func grid() -> (TestTree, a: FakeLeaf, b: FakeLeaf, c: FakeLeaf, d: FakeLeaf) {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c"), d = FakeLeaf("d")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        tree.split(a, direction: .down, with: c)
        tree.split(b, direction: .down, with: d)
        return (tree, a, b, c, d)
    }

    private func assertGridNavigation(_ tree: TestTree, _ a: FakeLeaf, _ b: FakeLeaf, _ c: FakeLeaf, _ d: FakeLeaf) {
        let expected: [(FakeLeaf, PaneNavigation, FakeLeaf?)] = [
            (a, .right, b), (a, .down, c), (a, .left, nil), (a, .up, nil),
            (b, .left, a), (b, .down, d), (b, .right, nil), (b, .up, nil),
            (c, .right, d), (c, .up, a), (c, .left, nil), (c, .down, nil),
            (d, .left, c), (d, .up, b), (d, .right, nil), (d, .down, nil),
        ]
        for (from, direction, to) in expected {
            XCTAssertTrue(tree.neighbor(of: from, direction: direction) === to, "\(from.title) \(direction)")
        }
    }

    func testAGridNavigatesInEveryDirection() {
        let (tree, a, b, c, d) = grid()
        assertGridNavigation(tree, a, b, c, d)
    }

    func testZoomDoesNotChangeWhereNavigationGoes() {
        let (tree, a, b, c, d) = grid()
        tree.toggleZoom(d)
        assertGridNavigation(tree, a, b, c, d)
    }

    func testATallPaneBesideTwoStackedOnes() {
        let tall = FakeLeaf("tall"), top = FakeLeaf("top"), bottom = FakeLeaf("bottom")
        let tree = TestTree(leaf: tall)
        tree.split(tall, direction: .right, with: top)
        tree.split(top, direction: .down, with: bottom)
        tree.node(for: top)?.parent?.setRatio(0.7)

        XCTAssertTrue(tree.neighbor(of: top, direction: .left) === tall)
        XCTAssertTrue(tree.neighbor(of: bottom, direction: .left) === tall)
        XCTAssertTrue(tree.neighbor(of: tall, direction: .right) === top, "the larger overlap")
        XCTAssertTrue(tree.neighbor(of: top, direction: .down) === bottom)
        XCTAssertTrue(tree.neighbor(of: bottom, direction: .up) === top)
        XCTAssertNil(tree.neighbor(of: tall, direction: .left))
    }

    func testFramesFillTheUnitSquare() {
        let tall = FakeLeaf("tall"), top = FakeLeaf("top"), bottom = FakeLeaf("bottom")
        let tree = TestTree(leaf: tall)
        tree.split(tall, direction: .right, with: top)
        tree.split(top, direction: .down, with: bottom)
        tree.root.setRatio(0.25)
        tree.node(for: top)?.parent?.setRatio(0.75)
        let frames = tree.frames()
        XCTAssertEqual(frames.map(\.leaf.title), ["tall", "top", "bottom"])
        XCTAssertEqual(
            frames.map(\.frame),
            [
                CGRect(x: 0, y: 0, width: 0.25, height: 1),
                CGRect(x: 0.25, y: 0.25, width: 0.75, height: 0.75),
                CGRect(x: 0.25, y: 0, width: 0.75, height: 0.25),
            ])
    }

    func testSingleLeafHasNoNeighbors() {
        let a = FakeLeaf("a")
        let tree = TestTree(leaf: a)
        XCTAssertNil(tree.neighbor(of: a, direction: .next))
        XCTAssertNil(tree.neighbor(of: a, direction: .right))
    }

    func testToggleZoomNeedsSplits() {
        let a = FakeLeaf("a")
        let tree = TestTree(leaf: a)
        tree.toggleZoom(a)
        XCTAssertNil(tree.zoomed)
    }

    func testToggleZoomZoomsAndUnzooms() {
        let a = FakeLeaf("a"), b = FakeLeaf("b")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        let before = tree.version

        tree.toggleZoom(b)
        XCTAssertTrue(tree.zoomed === b)
        XCTAssertEqual(tree.version, before + 1)

        tree.toggleZoom(a)
        XCTAssertTrue(tree.zoomed === a, "zooming another pane moves the zoom")

        tree.toggleZoom(a)
        XCTAssertNil(tree.zoomed)
    }

    func testToggleZoomIgnoresForeignLeaf() {
        let a = FakeLeaf("a"), b = FakeLeaf("b")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        tree.toggleZoom(FakeLeaf("elsewhere"))
        XCTAssertNil(tree.zoomed)
    }

    func testLayoutChangesClearZoom() {
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)

        tree.toggleZoom(a)
        tree.split(b, direction: .down, with: c)
        XCTAssertNil(tree.zoomed, "splitting unzooms")

        tree.toggleZoom(a)
        _ = tree.remove(c)
        XCTAssertNil(tree.zoomed, "closing a pane unzooms")
    }

    func testUnzoom() {
        let a = FakeLeaf("a"), b = FakeLeaf("b")
        let tree = TestTree(leaf: a)
        tree.split(a, direction: .right, with: b)
        tree.toggleZoom(a)
        let before = tree.version
        tree.unzoom()
        XCTAssertNil(tree.zoomed)
        XCTAssertEqual(tree.version, before + 1)
        tree.unzoom()
        XCTAssertEqual(tree.version, before + 1, "unzooming twice changes nothing")
    }
}
