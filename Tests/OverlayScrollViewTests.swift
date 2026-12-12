import AppKit
import XCTest

@MainActor
final class OverlayScrollViewTests: XCTestCase {
    func testTheScrollerStaysAnOverlayWhenTheSystemPrefersLegacy() {
        let scrollView = OverlayScrollView()
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
        scrollView.scrollerStyle = .legacy
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
    }

    func testAHairlineIsOneDevicePixelTall() {
        XCTAssertEqual(FillView(hairline: true).intrinsicContentSize.height, 0.5)
        XCTAssertEqual(FillView().intrinsicContentSize.height, NSView.noIntrinsicMetric)
    }
}
