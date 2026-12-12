import XCTest

final class ChromeMetricsTests: XCTestCase {
    func testTheMetricsKeepTheirValues() {
        XCTAssertEqual(ChromeMetrics.gap, 5)
        XCTAssertEqual(ChromeMetrics.borderWidth, 1.5)
        XCTAssertEqual(ChromeMetrics.margin, 6.5)
        XCTAssertEqual(ChromeMetrics.headerHeight, 28)
        XCTAssertEqual(ChromeMetrics.headerPadding, 8)
        XCTAssertEqual(ChromeMetrics.rowHeight, 41)
        XCTAssertEqual(ChromeMetrics.cornerRadius, 9.5)
        XCTAssertEqual(ChromeMetrics.listRowHeight, 44)
        XCTAssertEqual(ChromeMetrics.tallListRowHeight, 58)
        XCTAssertEqual(ChromeMetrics.selectionCornerRadius, 8)
        XCTAssertEqual(WindowChrome.windowButtonsLeading, 13.5)
        XCTAssertEqual(TabBarView.height, 28)
    }

    func testAHairlineIsOneDevicePixel() {
        XCTAssertEqual(NSView().hairlineWidth, 0.5, "a view not in a window assumes a Retina display")
    }
}
