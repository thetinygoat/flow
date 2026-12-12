import AppKit
import XCTest

final class PaneSplitSizesTests: XCTestCase {
    func testEverySplitKeepsTheGapAndWholePoints() {
        for length in stride(from: CGFloat(171), through: 1501, by: 37) {
            for ratio in [0, 0.1, 0.333, 0.5, 0.618, 0.9, 1] as [CGFloat] {
                let sizes = PaneTreeView.splitSizes(length: length, ratio: ratio)
                XCTAssertEqual(sizes.first + ChromeMetrics.gap + sizes.second, length, "length \(length) ratio \(ratio)")
                XCTAssertEqual(sizes.first, sizes.first.rounded())
                XCTAssertEqual(sizes.second, sizes.second.rounded())
                XCTAssertGreaterThanOrEqual(sizes.first, 0)
                XCTAssertGreaterThanOrEqual(sizes.second, 0)
            }
        }
    }

    func testAnEvenSplitIsEvenOrOnePointApart() {
        for length in [CGFloat(1000), 1001, 1002, 1003] {
            let sizes = PaneTreeView.splitSizes(length: length, ratio: 0.5)
            XCTAssertLessThanOrEqual(abs(sizes.first - sizes.second), 1)
            if (length - ChromeMetrics.gap).truncatingRemainder(dividingBy: 2) == 0 {
                XCTAssertEqual(sizes.first, sizes.second)
            }
        }
    }

    func testAFractionalLengthGivesUpItsFraction() {
        let sizes = PaneTreeView.splitSizes(length: 1000.75, ratio: 0.5)
        XCTAssertEqual(sizes.first + ChromeMetrics.gap + sizes.second, 1000)
    }

    func testNestedSplitsStayOnWholePoints() {
        let outer = PaneTreeView.splitSizes(length: 1237, ratio: 0.42)
        let inner = PaneTreeView.splitSizes(length: outer.second, ratio: 0.618)
        let innermost = PaneTreeView.splitSizes(length: inner.first, ratio: 0.333)
        for size in [outer.first, outer.second, inner.first, inner.second, innermost.first, innermost.second] {
            XCTAssertEqual(size, size.rounded())
        }
        XCTAssertEqual(innermost.first + ChromeMetrics.gap + innermost.second, inner.first)
    }

    func testDividerRangeIsNeverEmptyOrNegative() {
        XCTAssertEqual(PaneTreeView.dividerRange(available: 300), 80...220)
        XCTAssertEqual(PaneTreeView.dividerRange(available: 100), 50...50)
        XCTAssertEqual(PaneTreeView.dividerRange(available: 0), 0...0)
        XCTAssertEqual(PaneTreeView.dividerRange(available: 161), 80...81)
        XCTAssertEqual(PaneTreeView.dividerRange(available: 1713), 86...1627, "no closer to an edge than a ratio can hold")
        XCTAssertEqual(PaneTreeView.dividerRange(available: 1), 0...1)
    }
}
