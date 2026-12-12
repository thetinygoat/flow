import AppKit

/// One window: workspace sidebar on the left, terminal area on the right.
final class MainWindowController: NSWindowController {
    let sidebar: SidebarViewController
    let terminalArea = TerminalAreaViewController()
    private let store: WorkspaceStore
    private let content: WindowContentViewController
    private(set) var commandPalette: CommandPaletteView?
    private var colors: WindowColors?
    var agentIndicator: @MainActor ([UUID]) -> AgentIndicator? = { _ in nil }
    var onNewWorkspace: (() -> Void)?
    private var titlebarButtons: [NSButton] = []

    /// Without a saved frame the window opens offset from the frontmost one.
    init(store: WorkspaceStore, frame: CGRect?) {
        self.store = store
        self.sidebar = SidebarViewController(store: store)

        self.content = WindowContentViewController(sidebar: sidebar, content: terminalArea)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = content
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.minSize = NSSize(width: 600, height: 400)
        window.isReleasedWhenClosed = false
        if let frame {
            window.setFrame(Session.Window.placing(frame, on: NSScreen.screens.map(\.visibleFrame)), display: false)
        } else if let front = NSApp.keyWindow ?? NSApp.mainWindow {
            let visible = (front.screen ?? NSScreen.main)?.visibleFrame ?? front.frame
            window.setFrame(Self.cascaded(from: front.frame, in: visible), display: false)
        } else {
            window.center()
        }

        window.placeWindowButtons()

        super.init(window: window)

        sidebar.setTitlebarButtons([
            titlebarButton(symbol: "plus", description: "New workspace", action: #selector(newWorkspaceTapped), fitsSymbol: true),
            titlebarButton(symbol: "questionmark.circle", description: "Help", action: #selector(showHelpMenu(_:)), fitsSymbol: true),
        ])
        // Over the sidebar rather than in it, so the toggle is still there
        // to bring the sidebar back once it is collapsed.
        let toggle = titlebarButton(symbol: "sidebar.left", description: "Toggle sidebar", action: #selector(toggleWorkspaceSidebar))
        let toggleLeading = window.windowButtonsMaxX + 8
        content.view.addSubview(toggle)
        NSLayoutConstraint.activate([
            toggle.leadingAnchor.constraint(equalTo: content.view.leadingAnchor, constant: toggleLeading),
            toggle.centerYAnchor.constraint(equalTo: content.view.topAnchor, constant: WindowChrome.rowHeight / 2),
        ])
        // With the sidebar hidden, the window buttons and the toggle sit
        // over the terminal area's top row, which starts after them.
        let titlebarInset = toggleLeading + Self.titlebarButtonSize + 4
        content.onSidebarHiddenChange = { [weak self] hidden in
            self?.terminalArea.isBesideSidebar = !hidden
            self?.terminalArea.titlebarInset = hidden ? titlebarInset : 0
        }
        content.onSidebarHiddenChange?(content.isSidebarHidden)
    }

    /// A button that fits its symbol lets the symbol itself line up with
    /// the edge the button is placed on.
    private func titlebarButton(symbol: String, description: String, action: Selector, fitsSymbol: Bool = false) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)!
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.toolTip = description
        button.translatesAutoresizingMaskIntoConstraints = false
        titlebarButtons.append(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: fitsSymbol ? image.size.width : Self.titlebarButtonSize),
            button.heightAnchor.constraint(equalToConstant: Self.titlebarButtonSize),
        ])
        return button
    }

    private static let titlebarButtonSize: CGFloat = 24

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The window itself is never opaque, for its frosted backdrop. Ghostty
    /// renders the terminal background with `background-opacity` over it.
    func applyAppearance(config: GhosttyConfig) {
        guard let window else { return }
        let colors = WindowColors(config: config)
        self.colors = colors
        window.appearance = config.windowAppearance
        content.backdropColor = colors.canvas
        sidebar.colors = colors
        terminalArea.colors = colors
        commandPalette?.colors = colors
        for button in titlebarButtons {
            button.contentTintColor = colors.secondaryText
        }
        let dim = config.unfocusedSplitDimming
        terminalArea.paneTreeView.unfocusedFill = dim > 0.001 ? config.unfocusedSplitFill.withAlphaComponent(dim) : nil
        terminalArea.show(store.selected)
    }

    /// Re-reads the store and updates the sidebar, tab strip, and window title.
    func refresh() {
        sidebar.reload()
        terminalArea.show(store.selected)
        updateWindowTitle()
    }

    func agentsDidChange(in workspace: Workspace, tab: TerminalTab) {
        sidebar.updateAgentIndicator(for: workspace)
        terminalArea.updateAgentIndicator(for: tab)
    }

    func titleDidChange(of surface: TerminalSurfaceView) {
        guard
            let workspace = store.workspaces.first(where: { workspace in
                workspace.tabs.contains { $0.panes.surfaces.contains { $0 === surface } }
            })
        else { return }
        sidebar.updateTitle(for: workspace)
        guard workspace === store.selected else { return }
        terminalArea.reloadTabs()
        updateWindowTitle()
    }

    /// Offset from the front window, and kept on its screen when the offset
    /// would push it off.
    static func cascaded(from front: NSRect, in visible: NSRect) -> NSRect {
        var frame = front.offsetBy(dx: 24, dy: -24)
        frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
        frame.origin.y = min(visible.maxY - frame.height, max(frame.minY, visible.minY))
        return frame
    }

    private func updateWindowTitle() {
        let workspace = store.selected?.name ?? "Flow"
        let tab = store.selected?.selectedTab?.title
        window?.title = tab.map { "\(workspace) — \($0)" } ?? workspace
    }

    /// A rename is typed into the workspace's row, so a hidden sidebar is
    /// brought back for it.
    func beginRename(of workspace: Workspace) {
        if content.isSidebarHidden {
            content.isSidebarHidden = false
            window?.layoutIfNeeded()
        }
        sidebar.beginRename(of: workspace)
    }

    /// Covers the whole window, so a click anywhere outside the palette cancels it.
    func showCommandPalette(_ palette: CommandPaletteView) {
        closeCommandPalette()
        commandPalette = palette
        palette.colors = colors
        palette.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(palette)
        NSLayoutConstraint.activate([
            palette.leadingAnchor.constraint(equalTo: content.view.leadingAnchor),
            palette.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
            palette.topAnchor.constraint(equalTo: content.view.topAnchor),
            palette.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),
        ])
        palette.focusField()
    }

    func closeCommandPalette() {
        commandPalette?.removeFromSuperview()
        commandPalette = nil
    }

    @objc func toggleWorkspaceSidebar(_ sender: Any?) {
        content.toggleSidebar()
    }

    /// Opens just below the button.
    @objc private func showHelpMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Keyboard Shortcuts", action: #selector(AppDelegate.showKeyboardShortcuts(_:)), keyEquivalent: "")
        menu.popUp(positioning: nil, at: NSPoint(x: sender.frame.minX, y: sender.frame.minY - 4), in: sender.superview)
    }

    @objc private func newWorkspaceTapped() {
        onNewWorkspace?()
    }
}
