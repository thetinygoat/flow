import AppKit
import XCTest

@MainActor
final class TerminalWindowNavigationTests: XCTestCase {
    /// Four panes, a b over c d, with `d` zoomed, navigated by `navigate`.
    private func zoomedGrid(preserveZoom: Bool, navigate: (TerminalWindow, _ panes: [TerminalSurfaceView]) -> Void) throws {
        let runtime = try TestGhostty.runtime()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        try (preserveZoom ? "split-preserve-zoom = navigation\n" : "").write(to: file, atomically: true, encoding: .utf8)
        let config = try GhosttyConfig(file: file)
        autoreleasepool {
            let window = TerminalWindow(frame: nil, config: { config }) { id, _, _, _ in
                TerminalSurfaceView(runtime: runtime, id: id, startImmediately: false)
            }
            defer { window.window?.close() }
            let panes = (0..<4).map { _ in TerminalSurfaceView(runtime: runtime, startImmediately: false) }
            let tab = TabModel(leaf: panes[0])
            tab.panes.split(panes[0], direction: .right, with: panes[1])
            tab.panes.split(panes[0], direction: .down, with: panes[2])
            tab.panes.split(panes[1], direction: .down, with: panes[3])
            window.store.addWorkspace().add(tab)
            tab.focus(panes[3])
            tab.panes.toggleZoom(panes[3])
            XCTAssertNotNil(window.window)
            navigate(window, panes)
        }
        withExtendedLifetime(runtime) {}
    }

    private func tab(of window: TerminalWindow) -> TabModel<TerminalSurfaceView>? {
        window.store.selected?.selectedTab
    }

    func testLeavingAZoomedPaneUnzooms() throws {
        try zoomedGrid(preserveZoom: false) { window, panes in
            let version = tab(of: window)?.panes.version
            window.gotoSplit(.left, from: panes[3])
            XCTAssertTrue(tab(of: window)?.focusedLeaf === panes[2])
            XCTAssertNil(tab(of: window)?.panes.zoomed)
            XCTAssertEqual(tab(of: window)?.panes.version, version.map { $0 + 1 }, "one layout change, no intermediate ones")
        }
    }

    func testLeavingAZoomedPaneZoomsTheNextWhenZoomFollowsNavigation() throws {
        try zoomedGrid(preserveZoom: true) { window, panes in
            window.gotoSplit(.up, from: panes[3])
            XCTAssertTrue(tab(of: window)?.focusedLeaf === panes[1])
            XCTAssertTrue(tab(of: window)?.panes.zoomed === panes[1])
        }
    }

    func testNoNeighbourChangesNothing() throws {
        try zoomedGrid(preserveZoom: false) { window, panes in
            let version = tab(of: window)?.panes.version
            window.gotoSplit(.right, from: panes[3])
            XCTAssertTrue(tab(of: window)?.focusedLeaf === panes[3])
            XCTAssertTrue(tab(of: window)?.panes.zoomed === panes[3])
            XCTAssertEqual(tab(of: window)?.panes.version, version)
        }
    }
}
