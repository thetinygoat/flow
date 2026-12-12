import AppKit

@MainActor
protocol TerminalAreaViewControllerDelegate: AnyObject {
    func terminalArea(_ area: TerminalAreaViewController, didSelect tab: TerminalTab, in workspace: Workspace)
    func terminalArea(_ area: TerminalAreaViewController, didClose tab: TerminalTab, in workspace: Workspace)
}

/// The right side of the window: a tab bar for the current workspace, shown
/// once it has more than one tab, and the selected tab's panes below it.
final class TerminalAreaViewController: NSViewController, TabBarViewDelegate {
    weak var delegate: TerminalAreaViewControllerDelegate?
    var agentIndicator: @MainActor (TerminalTab) -> AgentIndicator? = { _ in nil }

    private let tabBar = TabBarView()

    var colors: WindowColors? {
        didSet {
            tabBar.colors = colors
            paneTreeView.colors = colors
        }
    }
    let paneTreeView = PaneTreeView()
    private var workspace: Workspace?

    /// Where the window's own buttons end, in window coordinates, while they
    /// sit over the terminal area. Its top row starts after them.
    var titlebarInset: CGFloat = 0 {
        didSet {
            paneTreeView.titlebarInset = titlebarInset
            updateInsets()
        }
    }

    /// False while the sidebar is hidden and the area runs to the window's edge.
    var isBesideSidebar = true {
        didSet { updateInsets() }
    }

    private var tabBarLeading: NSLayoutConstraint?

    /// The tabs share the window's top row with the window buttons, centred
    /// on it, and the panes go up into that row when there are no tabs.
    override func loadView() {
        tabBar.delegate = self
        let view = NSView()
        for child in [paneTreeView, tabBar] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        let tabBarLeading = tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        self.tabBarLeading = tabBarLeading
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.topAnchor, constant: ChromeMetrics.margin),
            tabBarLeading,
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -ChromeMetrics.margin),
            paneTreeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            paneTreeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            paneTreeView.topAnchor.constraint(equalTo: view.topAnchor),
            paneTreeView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.view = view
        updateInsets()
    }

    private func updateInsets() {
        let leading = isBesideSidebar ? ChromeMetrics.gap : ChromeMetrics.margin
        tabBarLeading?.constant = leading
        tabBar.leadingInset = max(0, titlebarInset - leading)
        let top = tabBar.isHidden ? ChromeMetrics.margin : ChromeMetrics.margin + TabBarView.height + ChromeMetrics.gap
        paneTreeView.reachesTitlebarRow = tabBar.isHidden
        paneTreeView.insets = NSEdgeInsets(top: top, left: leading, bottom: ChromeMetrics.margin, right: ChromeMetrics.margin)
    }

    func show(_ workspace: Workspace?) {
        self.workspace = workspace
        reloadTabs()
        paneTreeView.show(workspace?.selectedTab?.panes)
        paneTreeView.updateFocus(workspace?.selectedTab?.focusedSurface)
    }

    func reloadTabs() {
        let tabs = workspace?.tabs ?? []
        let selectedIndex = workspace?.selectedTab.flatMap { selected in tabs.firstIndex { $0 === selected } }
        tabBar.reload(tabs.map { TabBarItem(title: $0.title, indicator: agentIndicator($0)) }, selectedIndex: selectedIndex)
        tabBar.isHidden = tabs.count < 2
        updateInsets()
        paneTreeView.updateTitles()
    }

    func updateAgentIndicator(for tab: TerminalTab) {
        guard let index = workspace?.tabs.firstIndex(where: { $0 === tab }) else { return }
        tabBar.updateIndicator(agentIndicator(tab), at: index)
    }

    func focusSelectedSurface() {
        guard let surface = workspace?.selectedTab?.focusedSurface else { return }
        view.window?.makeFirstResponder(surface)
    }

    // MARK: TabBarViewDelegate

    func tabBar(_ tabBar: TabBarView, didSelectTabAt index: Int) {
        guard let workspace, index < workspace.tabs.count else { return }
        delegate?.terminalArea(self, didSelect: workspace.tabs[index], in: workspace)
    }

    func tabBar(_ tabBar: TabBarView, didCloseTabAt index: Int) {
        guard let workspace, index < workspace.tabs.count else { return }
        delegate?.terminalArea(self, didClose: workspace.tabs[index], in: workspace)
    }
}
