import XCTest

final class AppearanceSettingsTests: XCTestCase {
    func testATypedFontSizeIsHeldToWhatTheStepperAllows() {
        XCTAssertEqual(AppearanceSettingsView.clampedFontSize(2), 6)
        XCTAssertEqual(AppearanceSettingsView.clampedFontSize(13.5), 13.5)
        XCTAssertEqual(AppearanceSettingsView.clampedFontSize(400), 72)
    }
}
