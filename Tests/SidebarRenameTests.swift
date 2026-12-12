import AppKit
import XCTest

@MainActor
final class SidebarRenameTests: XCTestCase, @preconcurrency SidebarViewControllerDelegate {
    private var runtime: GhosttyRuntime!
    private var store: WorkspaceStore!
    private var workspace: Workspace!
    private var sidebar: SidebarViewController!
    private var window: NSWindow!
    private var outcomes: [RenameOutcome] = []

    override func setUpWithError() throws {
        runtime = try TestGhostty.runtime()
        store = WorkspaceStore()
        workspace = store.addWorkspace(customName: "old")
        workspace.add(TerminalTab(leaf: TerminalSurfaceView(runtime: runtime, startImmediately: false)))
        sidebar = SidebarViewController(store: store)
        sidebar.delegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = sidebar.view
        window.layoutIfNeeded()
        outcomes = []
    }

    override func tearDown() {
        window.contentView = nil
        window.close()
        sidebar = nil
        store = nil
        runtime = nil
        super.tearDown()
    }

    func sidebar(_ sidebar: SidebarViewController, didSelect workspace: Workspace) {}
    func sidebar(_ sidebar: SidebarViewController, wantsClose workspace: Workspace) {}
    func sidebar(_ sidebar: SidebarViewController, didFinishRenaming workspace: Workspace, with outcome: RenameOutcome) {
        outcomes.append(outcome)
    }

    private func field() throws -> NSTextField {
        func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ([$0 as? NSTextField].compactMap { $0 }.filter(\.isEditable)) + fields(in: $0) }
        }
        return try XCTUnwrap(fields(in: sidebar.view).first, "no field being edited")
    }

    private func renamingCell() throws -> NSTableCellView {
        var view: NSView? = try field()
        while let current = view, !(current is NSTableCellView) { view = current.superview }
        return try XCTUnwrap(view as? NSTableCellView)
    }

    private func type(_ text: String) throws {
        let editor = try XCTUnwrap(try field().currentEditor() as? NSTextView)
        editor.string = text
    }

    func testReturnKeepsTheNewName() throws {
        sidebar.beginRename(of: workspace)
        try type("api")
        window.makeFirstResponder(nil)
        XCTAssertEqual(outcomes, [.renamed("api")])
    }

    func testAnEmptyNameClearsTheCustomName() throws {
        sidebar.beginRename(of: workspace)
        try type("  ")
        window.makeFirstResponder(nil)
        XCTAssertEqual(outcomes, [.cleared])
    }

    func testEscapeCancels() throws {
        sidebar.beginRename(of: workspace)
        try type("api")
        let editor = try XCTUnwrap(try field().currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(outcomes, [.cancelled])
    }

    /// AppKit ends the editing as the field leaves its window, which keeps
    /// what was typed. What matters is that the rename ends exactly once and
    /// the next one is not refused.
    func testLeavingTheWindowEndsTheRenameOnceAndAllowsTheNext() throws {
        sidebar.beginRename(of: workspace)
        try type("ap")
        window.contentView = nil
        XCTAssertEqual(outcomes, [.renamed("ap")])

        window.contentView = sidebar.view
        window.layoutIfNeeded()
        sidebar.beginRename(of: workspace)
        try type("api")
        window.makeFirstResponder(nil)
        XCTAssertEqual(outcomes, [.renamed("ap"), .renamed("api")])
    }

    func testRemovingTheSidebarFromItsWindowEndsTheRenameOnce() throws {
        sidebar.beginRename(of: workspace)
        sidebar.view.removeFromSuperview()
        window.makeFirstResponder(nil)
        XCTAssertEqual(outcomes.count, 1)
        window.contentView = sidebar.view
        window.layoutIfNeeded()
        sidebar.beginRename(of: workspace)
        XCTAssertNoThrow(try field())
    }

    func testACellLeavingItsWindowMidRenameCancelsOnce() throws {
        sidebar.beginRename(of: workspace)
        try type("ap")
        let cell = try renamingCell()
        cell.viewWillMove(toWindow: nil)
        cell.viewWillMove(toWindow: nil)
        XCTAssertEqual(outcomes, [.cancelled])

        sidebar.beginRename(of: workspace)
        try type("api")
        window.makeFirstResponder(nil)
        XCTAssertEqual(outcomes, [.cancelled, .renamed("api")])
    }

    func testAReusedCellMidRenameCancels() throws {
        sidebar.beginRename(of: workspace)
        let cell = try renamingCell()
        cell.prepareForReuse()
        XCTAssertEqual(outcomes, [.cancelled])
    }
}

@MainActor
final class TerminalWindowDelegateTests: XCTestCase, @preconcurrency TerminalWindowDelegate {
    private var changes = 0
    private var saves = 0
    private var window: TerminalWindow!
    private var workspace: Workspace!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        XCTAssertTrue(TestGhostty.initialized)
        let config = try GhosttyConfig(file: nil)
        window = TerminalWindow(frame: nil, config: { config })
        window.delegate = self
        workspace = window.store.addWorkspace(customName: "old")
        changes = 0
    }

    override func tearDown() {
        window.window?.close()
        window = nil
        super.tearDown()
    }

    func terminalWindow(_ window: TerminalWindow, makeSurface id: UUID, in directory: String?, workspace: UUID, startImmediately: Bool)
        -> TerminalSurfaceView
    {
        fatalError("not used")
    }
    func terminalWindowDidChange(_ window: TerminalWindow) { changes += 1 }
    func terminalWindowWillClose(_ window: TerminalWindow) {}
    func terminalWindowNeedsSave(_ window: TerminalWindow) { saves += 1 }

    func testACancelledRenameChangesNothing() {
        window.sidebar(window.controller.sidebar, didFinishRenaming: workspace, with: .cancelled)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(workspace.customName, "old")
    }

    func testRenamingAndClearingNotifyOnce() {
        window.sidebar(window.controller.sidebar, didFinishRenaming: workspace, with: .renamed("api"))
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(workspace.customName, "api")
        window.sidebar(window.controller.sidebar, didFinishRenaming: workspace, with: .cleared)
        XCTAssertEqual(changes, 2)
        XCTAssertNil(workspace.customName)
    }

    func testMovingOrResizingTheWindowAsksForASave() throws {
        let nsWindow = try XCTUnwrap(window.window)
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: nsWindow)
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: nsWindow)
        XCTAssertEqual(saves, 2)
        XCTAssertEqual(changes, 0)
    }

    func testAMovedDividerAsksForASaveWithoutAChange() {
        window.store.onLayoutChange?()
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(changes, 0)
    }
}
