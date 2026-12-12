import AppKit
import XCTest

final class MainWindowControllerTests: XCTestCase {
    private let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)

    func testANewWindowCascadesFromTheFrontOne() {
        let front = NSRect(x: 100, y: 100, width: 1100, height: 700)
        XCTAssertEqual(MainWindowController.cascaded(from: front, in: visible), NSRect(x: 124, y: 76, width: 1100, height: 700))
    }

    func testACascadeStaysOnTheScreen() {
        let atTheCorner = NSRect(x: 340, y: 0, width: 1100, height: 700)
        XCTAssertEqual(MainWindowController.cascaded(from: atTheCorner, in: visible), NSRect(x: 340, y: 0, width: 1100, height: 700))
        let onASecondScreen = NSRect(x: 2000, y: 300, width: 1100, height: 700)
        let second = NSRect(x: 1440, y: 200, width: 1600, height: 900)
        XCTAssertEqual(MainWindowController.cascaded(from: onASecondScreen, in: second), NSRect(x: 1940, y: 276, width: 1100, height: 700))
    }

    func testAWindowTallerThanTheScreenKeepsItsTopOnIt() {
        let tall = NSRect(x: 0, y: 0, width: 600, height: 1000)
        let frame = MainWindowController.cascaded(from: tall, in: visible)
        XCTAssertEqual(frame.maxY, visible.maxY)
        XCTAssertEqual(frame.minX, 24)
    }
}

@MainActor
final class MainWindowTitlebarTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        _ = NSApplication.shared
        suite = "flow-titlebar-test-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        defaults.set(true, forKey: "SidebarHidden")
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
    }

    func testFullScreenStartsTheTopRowWhereTheWindowButtonsWere() throws {
        let controller = MainWindowController(store: WorkspaceStore(), repositories: RepositoryMonitor().client(), frame: nil, defaults: defaults)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let windowed = controller.terminalArea.titlebarInset
        XCTAssertGreaterThan(windowed, window.windowButtonsMaxX)

        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        XCTAssertEqual(controller.terminalArea.titlebarInset, WindowChrome.windowButtonsLeading + 28)
        XCTAssertNotNil(window.toolbar)

        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        XCTAssertEqual(controller.terminalArea.titlebarInset, windowed)
        XCTAssertNil(window.toolbar)
    }

    func testAFailedFullScreenLeavesTheTopRowAsItWas() throws {
        let controller = MainWindowController(store: WorkspaceStore(), repositories: RepositoryMonitor().client(), frame: nil, defaults: defaults)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let windowed = controller.terminalArea.titlebarInset
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        controller.setFullScreen(false)
        XCTAssertEqual(controller.terminalArea.titlebarInset, windowed)
        XCTAssertNil(window.toolbar)
    }

    func testTheTopRowStartsAtTheEdgeBesideTheSidebarInFullScreen() throws {
        defaults.set(false, forKey: "SidebarHidden")
        let controller = MainWindowController(store: WorkspaceStore(), repositories: RepositoryMonitor().client(), frame: nil, defaults: defaults)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        XCTAssertEqual(controller.terminalArea.titlebarInset, 0)
        XCTAssertTrue(controller.terminalArea.isBesideSidebar)
    }

    func testTheBarLetsClicksThroughUntilItComesDown() throws {
        let controller = MainWindowController(store: WorkspaceStore(), repositories: RepositoryMonitor().client(), frame: nil, defaults: defaults)
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let frame = window.frame
        let bar = NSWindow(
            contentRect: NSRect(x: frame.minX, y: frame.maxY - 40, width: frame.width, height: 40),
            styleMask: .borderless, backing: .buffered, defer: true)
        bar.isReleasedWhenClosed = false
        defer { bar.close() }
        let titlebar = controller.fullScreenTitlebar!

        titlebar.attach(to: bar)
        XCTAssertFalse(titlebar.isShowingButtons)
        XCTAssertTrue(bar.ignoresMouseEvents)

        bar.setFrameOrigin(NSPoint(x: bar.frame.minX, y: bar.frame.minY - 30))
        titlebar.barDidMove()
        XCTAssertTrue(titlebar.isShowingButtons)
        XCTAssertFalse(bar.ignoresMouseEvents)

        titlebar.exit()
        XCTAssertNil(titlebar.bar)
        XCTAssertFalse(bar.ignoresMouseEvents)
    }
}
