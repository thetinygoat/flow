import AppKit
import XCTest

/// Closing tabs: one confirmation, then the workspace goes with its last tab
/// and the window with its last workspace.
@MainActor
final class TerminalWindowTests: XCTestCase, TerminalWindowDelegate {
    private var closedWindows = 0

    func terminalWindowDidChange(_ window: TerminalWindow) {}
    func terminalWindowWillClose(_ window: TerminalWindow) { closedWindows += 1 }
    func terminalWindowNeedsSave(_ window: TerminalWindow) {}

    private func withWindow(_ body: (TerminalWindow, _ newTab: () -> TerminalTab) -> Void) throws {
        // The terminals start shells once in the window; closing them must
        // not stop the run on a confirmation.
        let runtime = try TestGhostty.runtime(config: "confirm-close-surface = false\n")
        let config = try GhosttyConfig(file: nil)
        autoreleasepool {
            let window = TerminalWindow(frame: nil, config: { config }) { id, _, _, _ in
                TerminalSurfaceView(runtime: runtime, id: id, startImmediately: false)
            }
            window.delegate = self
            defer { window.window?.close() }
            body(window) { TerminalTab(leaf: TerminalSurfaceView(runtime: runtime, startImmediately: false)) }
        }
        withExtendedLifetime(runtime) {}
    }

    func testClosingTheLastTabOfTheLastWorkspaceClosesTheWindow() throws {
        try withWindow { window, newTab in
            let tab = newTab()
            window.store.addWorkspace().add(tab)
            window.close(tab)
            XCTAssertTrue(window.store.workspaces.isEmpty)
            XCTAssertEqual(closedWindows, 1)
        }
    }

    func testClosingOtherTabsKeepsTheOneTabAndItsWorkspace() throws {
        try withWindow { window, newTab in
            let workspace = window.store.addWorkspace()
            let tabs = (0..<3).map { _ in newTab() }
            tabs.forEach(workspace.add)
            window.closeTabs(.others, from: tabs[1].focusedSurface)
            XCTAssertTrue(window.store.workspaces.first === workspace)
            XCTAssertEqual(workspace.tabs.map(ObjectIdentifier.init), [ObjectIdentifier(tabs[1])])
            XCTAssertEqual(closedWindows, 0)
        }
    }

    func testClosingATabInAWorkspaceWithTwoKeepsTheWorkspace() throws {
        try withWindow { window, newTab in
            let workspace = window.store.addWorkspace()
            let (first, second) = (newTab(), newTab())
            workspace.add(first)
            workspace.add(second)
            window.closeTabs(.this, from: second.focusedSurface)
            XCTAssertEqual(window.store.workspaces.count, 1)
            XCTAssertEqual(workspace.tabs.map(ObjectIdentifier.init), [ObjectIdentifier(first)])
            XCTAssertEqual(closedWindows, 0)
        }
    }

    func testClosingTheLastTabOfOneWorkspaceKeepsTheOthers() throws {
        try withWindow { window, newTab in
            let kept = window.store.addWorkspace()
            kept.add(newTab())
            let tab = newTab()
            window.store.addWorkspace().add(tab)
            window.close(tab)
            XCTAssertEqual(window.store.workspaces.map(ObjectIdentifier.init), [ObjectIdentifier(kept)])
            XCTAssertEqual(closedWindows, 0)
        }
    }
}
