import AppKit
import GhosttyKit

@MainActor
protocol TerminalWindowDelegate: AnyObject {
    func terminalWindowDidChange(_ window: TerminalWindow)
    func terminalWindowWillClose(_ window: TerminalWindow)
    /// Something saved changed without a store change: a divider or the
    /// window's frame.
    func terminalWindowNeedsSave(_ window: TerminalWindow)
}

/// One window and the workspaces in it. Everything that happens inside a
/// window — tabs, splits, zoom, switching and closing — goes through here.
@MainActor
final class TerminalWindow: NSObject, NSWindowDelegate {
    let store = WorkspaceStore()
    let controller: MainWindowController
    /// What this window shows of the app's repositories.
    let repositories: RepositoryMonitor.Client
    weak var delegate: TerminalWindowDelegate?
    /// What the agents in a group of terminals show, for the sidebar, the
    /// tab bar and the palettes.
    var agentIndicator: @MainActor ([UUID]) -> AgentIndicator? = { _ in nil }
    private let config: () -> GhosttyConfig
    private let surfaceFactory: SurfaceFactory

    /// Makes a terminal with the given id, in a directory and workspace.
    typealias SurfaceFactory = @MainActor (_ id: UUID, _ directory: String?, _ workspace: UUID, _ startImmediately: Bool) -> TerminalSurfaceView

    /// Without `repositories`, the window has a monitor of its own.
    init(
        frame: CGRect?, repositories monitor: RepositoryMonitor? = nil, config: @escaping () -> GhosttyConfig,
        makeSurface: @escaping SurfaceFactory
    ) {
        self.config = config
        surfaceFactory = makeSurface
        repositories = (monitor ?? RepositoryMonitor()).client()
        store.resolveName = { [repositories] in repositories.name(for: $0) }
        controller = MainWindowController(store: store, repositories: repositories, frame: frame)
        super.init()
        repositories.onUpdate = { [weak self] in self?.controller.refresh() }
        controller.window?.delegate = self
        controller.sidebar.delegate = self
        controller.terminalArea.delegate = self
        controller.terminalArea.paneTreeView.delegate = self
        controller.onNewWorkspace = { [weak self] in self?.newWorkspace() }
        controller.sidebar.agentIndicator = { [weak self] workspace in self?.agentIndicator(workspace.surfaces.map(\.id)) }
        controller.terminalArea.agentIndicator = { [weak self] tab in self?.agentIndicator(tab.panes.surfaces.map(\.id)) }
        store.onChange = { [weak self] in
            guard let self else { return }
            self.controller.refresh()
            self.delegate?.terminalWindowDidChange(self)
        }
        store.onLayoutChange = { [weak self] in
            guard let self else { return }
            self.delegate?.terminalWindowNeedsSave(self)
        }
    }

    var window: NSWindow? { controller.window }

    func show() {
        controller.showWindow(nil)
        controller.terminalArea.focusSelectedSurface()
    }

    // MARK: Session

    func snapshot() -> Session.Window {
        store.snapshot(frame: window?.frame)
    }

    func restore(_ saved: Session.Window) {
        store.restore(saved) { makeSurface(id: $0, in: $1, workspace: $2, startImmediately: false) }
    }

    // MARK: Lookup

    func contains(_ surface: TerminalSurfaceView) -> Bool {
        store.workspace(containing: surface) != nil
    }

    func surface(withID id: UUID) -> TerminalSurfaceView? {
        store.workspaces.lazy.flatMap(\.tabs).flatMap(\.panes.surfaces).first { $0.id == id }
    }

    var focusedSurface: TerminalSurfaceView? {
        store.selected?.selectedTab?.focusedSurface
    }

    /// True when the user is looking at this terminal right now.
    func isInView(_ surface: TerminalSurfaceView) -> Bool {
        NSApp.isActive && window?.isKeyWindow == true && surface.focused
    }

    // MARK: Workspaces and tabs

    /// Without a directory the workspace starts where the shell's own default is.
    func newWorkspace(in directory: String? = nil) {
        cancelCommandPalette()
        store.performBatch {
            let workspace = store.addWorkspace()
            workspace.add(TerminalTab(leaf: makeSurface(in: directory, workspace: workspace.id)))
        }
        controller.terminalArea.focusSelectedSurface()
    }

    func newTab() {
        guard let workspace = store.selected else { return newWorkspace() }
        addTab(to: workspace)
    }

    func newTab(nextTo surface: TerminalSurfaceView) {
        guard let (workspace, _) = store.workspace(containing: surface) else { return newTab() }
        addTab(to: workspace)
    }

    func closeFocusedPane() {
        guard let surface = focusedSurface else { return }
        close(surface)
    }

    func closeSelectedTab() {
        guard let tab = store.selected?.selectedTab else { return }
        close(tab)
    }

    /// Ghostty's close_tab: the surface's own tab, every other tab in its
    /// workspace, or the tabs to its right. One confirmation covers them all.
    func closeTabs(_ mode: TabCloseMode, from surface: TerminalSurfaceView) {
        guard let (workspace, tab) = store.workspace(containing: surface) else { return }
        let closing = workspace.tabs(closing: mode, from: tab)
        close(tabs: closing, in: workspace, what: closing.count == 1 ? "tab" : "tabs")
    }

    func selectWorkspace(at index: Int) {
        guard index >= 0, index < store.workspaces.count else { return }
        store.select(store.workspaces[index])
        controller.terminalArea.focusSelectedSurface()
    }

    func renameSelectedWorkspace() {
        guard let workspace = store.selected else { return }
        controller.beginRename(of: workspace)
    }

    func cycleWorkspace(by offset: Int) {
        guard let selected = store.selected,
            let index = store.workspaces.firstIndex(where: { $0 === selected })
        else { return }
        let count = store.workspaces.count
        selectWorkspace(at: ((index + offset) % count + count) % count)
    }

    /// Ghostty's tab bindings (cmd+1..9, cmd+shift+[ and ]) drive workspaces,
    /// since workspaces are Flow's top-level unit.
    func gotoWorkspace(_ target: ghostty_action_goto_tab_e) {
        switch target {
        case GHOSTTY_GOTO_TAB_PREVIOUS: cycleWorkspace(by: -1)
        case GHOSTTY_GOTO_TAB_NEXT: cycleWorkspace(by: 1)
        case GHOSTTY_GOTO_TAB_LAST: selectWorkspace(at: store.workspaces.count - 1)
        default: selectWorkspace(at: Int(target.rawValue) - 1)
        }
    }

    func selectTab(at index: Int) {
        guard let workspace = store.selected, index < workspace.tabs.count else { return }
        workspace.select(workspace.tabs[index])
        controller.terminalArea.focusSelectedSurface()
    }

    /// Switches to the workspace and tab holding the surface and focuses it,
    /// showing every pane if another one is zoomed.
    func reveal(_ surface: TerminalSurfaceView) {
        guard let (_, tab) = store.workspace(containing: surface) else { return }
        cancelCommandPalette()
        store.performBatch {
            if let zoomed = tab.panes.zoomed, zoomed !== surface {
                tab.panes.unzoom()
            }
            show(surface)
        }
        controller.showWindow(nil)
        NSApp.activate()
        controller.terminalArea.focusSelectedSurface()
    }

    /// Switches to the workspace and tab holding the surface and makes it the
    /// tab's focused pane, without moving keyboard focus there.
    private func show(_ surface: TerminalSurfaceView) {
        guard let (workspace, tab) = store.workspace(containing: surface) else { return }
        store.performBatch {
            workspace.select(tab)
            tab.focus(surface)
            store.select(workspace)
        }
    }

    // MARK: Command palette

    /// Opens the palette, or steps to its next item when one of the same mode
    /// is open; one of another mode is cancelled first. `reveal` goes to the
    /// chosen item, in whichever window holds it.
    func showCommandPalette(
        _ mode: CommandPalette.Mode, items: @autoclosure () -> [CommandPalette.Item],
        reveal: @escaping (CommandPalette.Item) -> Void
    ) {
        if let open = controller.commandPalette {
            guard open.mode != mode else { return open.selectNext() }
            open.cancel()
        }
        let palette = CommandPaletteView(mode, items: items(), current: focusedSurface?.id, agentIndicator: { [weak self] in self?.agentIndicator($0) })
        palette.commandTarget = focusedSurface
        palette.onChoose = { [weak self] item in
            guard let self else { return }
            controller.closeCommandPalette()
            reveal(item)
            controller.terminalArea.focusSelectedSurface()
        }
        palette.onCancel = { [weak self] in
            guard let self else { return }
            controller.closeCommandPalette()
            controller.terminalArea.focusSelectedSurface()
        }
        controller.showCommandPalette(palette)
    }

    /// A palette open while something outside it adds, closes or reveals a
    /// terminal would list terminals that are gone, or leave the keyboard
    /// with the palette once another terminal is in view.
    private func cancelCommandPalette() {
        controller.commandPalette?.cancel()
    }

    private func makeSurface(id: UUID = UUID(), in directory: String?, workspace: UUID, startImmediately: Bool = true) -> TerminalSurfaceView {
        surfaceFactory(id, directory, workspace, startImmediately)
    }

    private func addTab(to workspace: Workspace) {
        let surface = makeSurface(in: workspace.selectedTab?.focusedSurface.workingDirectory, workspace: workspace.id)
        workspace.add(TerminalTab(leaf: surface))
        controller.terminalArea.focusSelectedSurface()
    }

    // MARK: Splits

    func split(_ surface: TerminalSurfaceView, direction: SplitDirection) {
        guard let (workspace, tab) = store.workspace(containing: surface) else { return }
        tab.split(surface, direction: direction, with: makeSurface(in: surface.workingDirectory, workspace: workspace.id))
        controller.terminalArea.focusSelectedSurface()
    }

    func splitFocused(_ direction: SplitDirection) {
        guard let surface = focusedSurface else { return }
        split(surface, direction: direction)
    }

    /// From a zoomed pane, the neighbour is zoomed in its place when
    /// `split-preserve-zoom` includes navigation, and the tab unzooms
    /// otherwise. With no neighbour nothing changes.
    func gotoSplit(_ direction: PaneNavigation, from surface: TerminalSurfaceView) {
        guard let (_, tab) = store.workspace(containing: surface), let target = tab.panes.neighbor(of: surface, direction: direction) else {
            controller.terminalArea.focusSelectedSurface()
            return
        }
        store.performBatch {
            let wasZoomed = tab.panes.zoomed != nil
            tab.focus(target)
            if wasZoomed {
                if config().zoomFollowsNavigation {
                    tab.panes.toggleZoom(target)
                } else {
                    tab.panes.unzoom()
                }
            }
        }
        controller.terminalArea.focusSelectedSurface()
    }

    func toggleZoom(_ surface: TerminalSurfaceView) {
        guard let (_, tab) = store.workspace(containing: surface) else { return }
        store.performBatch {
            tab.panes.toggleZoom(surface)
            tab.focus(surface)
        }
        controller.terminalArea.focusSelectedSurface()
    }

    func resizeSplit(_ surface: TerminalSurfaceView, direction: ResizeDirection, amount: Int) {
        controller.terminalArea.paneTreeView.resize(surface, direction: direction, amount: CGFloat(amount))
    }

    func equalizeSplits(from surface: TerminalSurfaceView) {
        guard let (_, tab) = store.workspace(containing: surface) else { return }
        tab.panes.equalize()
        controller.terminalArea.focusSelectedSurface()
    }

    func directoryDidChange() {
        repositories.directoriesMayHaveChanged()
        controller.refresh()
    }

    func surfaceDidFocus(_ surface: TerminalSurfaceView) {
        guard let (_, tab) = store.workspace(containing: surface) else { return }
        store.noteFocus(surface)
        tab.focus(surface)
    }

    // MARK: Closing

    private var allSurfaces: [TerminalSurfaceView] {
        store.workspaces.flatMap(\.tabs).flatMap(\.panes.surfaces)
    }

    private func confirmClose(_ surfaces: [TerminalSurfaceView], what: String) -> Bool {
        guard surfaces.contains(where: \.needsConfirmQuit) else { return true }
        let alert = NSAlert()
        alert.messageText = "Close this \(what)?"
        alert.informativeText = "Closing the \(what) ends whatever is running in it."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Closes one pane. The tab closes with its last pane.
    func close(_ surface: TerminalSurfaceView) {
        guard let (_, tab) = store.workspace(containing: surface) else { return }
        cancelCommandPalette()
        guard tab.panes.surfaces.count > 1 else { return close(tab) }
        guard confirmClose([surface], what: "pane") else { return }
        tab.removePane(surface)
        controller.terminalArea.focusSelectedSurface()
    }

    func close(_ workspace: Workspace) {
        cancelCommandPalette()
        guard confirmClose(workspace.tabs.flatMap(\.panes.surfaces), what: "workspace") else { return }
        store.remove(workspace)
        closeWindowIfEmpty()
    }

    func close(_ tab: TerminalTab) {
        guard let workspace = store.workspaces.first(where: { $0.tabs.contains { $0 === tab } }) else { return }
        close(tabs: [tab], in: workspace, what: "tab")
    }

    /// One confirmation for all of them. A workspace goes with its last tab,
    /// and the window with its last workspace.
    private func close(tabs: [TerminalTab], in workspace: Workspace, what: String) {
        cancelCommandPalette()
        guard !tabs.isEmpty, confirmClose(tabs.flatMap(\.panes.surfaces), what: what) else { return }
        store.performBatch {
            tabs.forEach(workspace.remove)
            if workspace.tabs.isEmpty { store.remove(workspace) }
        }
        closeWindowIfEmpty()
    }

    private func closeWindowIfEmpty() {
        if store.workspaces.isEmpty {
            window?.close()
        } else {
            controller.terminalArea.focusSelectedSurface()
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmClose(allSurfaces, what: "window")
    }

    func windowWillClose(_ notification: Notification) {
        repositories.onUpdate = nil
        repositories.watch([])
        delegate?.terminalWindowWillClose(self)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        controller.setFullScreen(false)
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        controller.setFullScreen(true)
    }

    func windowDidMove(_ notification: Notification) {
        delegate?.terminalWindowNeedsSave(self)
    }

    /// Zoom, tiling and other apps resize windows without a live resize.
    func windowDidResize(_ notification: Notification) {
        delegate?.terminalWindowNeedsSave(self)
    }

    /// Menu commands only cancel the key window's palette, and a palette in
    /// a window the user has left would otherwise stay open.
    func windowDidResignKey(_ notification: Notification) {
        controller.commandPalette?.cancel()
    }
}

// MARK: - Sidebar and tab bar

extension TerminalWindow: SidebarViewControllerDelegate, TerminalAreaViewControllerDelegate {
    func sidebar(_ sidebar: SidebarViewController, didSelect workspace: Workspace) {
        store.select(workspace)
        controller.terminalArea.focusSelectedSurface()
    }

    func sidebar(_ sidebar: SidebarViewController, didFinishRenaming workspace: Workspace, with outcome: RenameOutcome) {
        switch outcome {
        case .renamed(let name): workspace.rename(to: name)
        case .cleared: workspace.rename(to: nil)
        case .cancelled: break
        }
        // Return ends the rename while AppKit is still closing the field, and
        // it then hands focus to the window, so the terminal takes it after.
        DispatchQueue.main.async { [weak self] in
            self?.controller.terminalArea.focusSelectedSurface()
        }
    }

    func sidebar(_ sidebar: SidebarViewController, wantsClose workspace: Workspace) {
        close(workspace)
    }

    func terminalArea(_ area: TerminalAreaViewController, didSelect tab: TerminalTab, in workspace: Workspace) {
        workspace.select(tab)
        controller.terminalArea.focusSelectedSurface()
    }

    func terminalArea(_ area: TerminalAreaViewController, didClose tab: TerminalTab, in workspace: Workspace) {
        close(tab)
    }
}

// MARK: - Pane headers

extension TerminalWindow: PaneTreeViewDelegate {
    func paneTree(_ view: PaneTreeView, split surface: TerminalSurfaceView, direction: SplitDirection) {
        split(surface, direction: direction)
    }

    func paneTree(_ view: PaneTreeView, toggleZoomOf surface: TerminalSurfaceView) {
        toggleZoom(surface)
    }

    func paneTree(_ view: PaneTreeView, close surface: TerminalSurfaceView) {
        close(surface)
    }

}
