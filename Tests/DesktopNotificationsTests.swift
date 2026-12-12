import UserNotifications
import XCTest

final class DesktopNotificationsTests: XCTestCase {
    private let terminal = UUID()

    func testABannerForATerminalInViewIsDropped() {
        XCTAssertEqual(DesktopNotifications.presentation(from: terminal, evenIfInView: false) { _ in true }, [])
    }

    func testABannerForATerminalOutOfViewIsShown() {
        XCTAssertEqual(DesktopNotifications.presentation(from: terminal, evenIfInView: false) { _ in false }, [.banner, .sound, .list])
    }

    func testABannerFromNoKnownTerminalIsShown() {
        XCTAssertEqual(DesktopNotifications.presentation(from: nil, evenIfInView: false) { _ in true }, [.banner, .sound, .list])
    }

    func testABannerPostedEvenIfInViewIsShown() {
        XCTAssertEqual(DesktopNotifications.presentation(from: terminal, evenIfInView: true) { _ in true }, [.banner, .sound, .list])
    }
}
