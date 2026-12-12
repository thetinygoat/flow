import UserNotifications
import XCTest

@MainActor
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

    func testWhatIsPostedIsWhatArrives() {
        let posted = DesktopNotifications.userInfo(from: terminal, evenIfInView: false)
        XCTAssertEqual(DesktopNotifications.presentation(for: posted) { $0 == self.terminal }, [])
        let always = DesktopNotifications.userInfo(from: terminal, evenIfInView: true)
        XCTAssertEqual(DesktopNotifications.presentation(for: always) { _ in true }, [.banner, .sound, .list])
        XCTAssertEqual(DesktopNotifications.presentation(for: [:]) { _ in true }, [.banner, .sound, .list])
    }
}
