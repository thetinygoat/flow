import AppKit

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

    /// Stays opaque even when the terminal is translucent, so tab titles stay readable.
    var backgroundColor: NSColor {
        get { tabBar.backgroundColor }
        set { tabBar.backgroundColor = newValue }
    }
    let paneTreeView = PaneTreeView()
    private var workspace: Workspace?

    private var paneTreeBelowTabs: NSLayoutConstraint!
    private var paneTreeAtTop: NSLayoutConstraint!

    /// Where the window's own buttons end, in window coordinates, while they
    /// sit over the terminal area. Its top row starts after them.
    var titlebarInset: CGFloat = 0 {
        didSet {
            tabBar.leadingInset = max(0, titlebarInset - PaneTreeView.gap)
            paneTreeView.titlebarInset = titlebarInset
        }
    }

    /// The tabs share the window's top row with the window buttons, centred
    /// on it, and the panes go up into that row when there are no tabs.
    override func loadView() {
        tabBar.delegate = self
        let view = NSView()
        for child in [paneTreeView, tabBar] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        let tabBarTop = (WindowChrome.rowHeight - TabBarView.height) / 2
        paneTreeBelowTabs = paneTreeView.topAnchor.constraint(equalTo: view.topAnchor, constant: WindowChrome.rowHeight - PaneTreeView.gap)
        paneTreeAtTop = paneTreeView.topAnchor.constraint(equalTo: view.topAnchor)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.topAnchor, constant: tabBarTop),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PaneTreeView.gap),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PaneTreeView.gap),
            paneTreeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            paneTreeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            paneTreeView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            paneTreeAtTop,
        ])
        self.view = view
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
        tabBar.reload(titles: tabs.map(\.title), indicators: tabs.map(agentIndicator), selectedIndex: selectedIndex)
        tabBar.isHidden = tabs.count < 2
        let (inactive, active) = tabBar.isHidden ? (paneTreeBelowTabs, paneTreeAtTop) : (paneTreeAtTop, paneTreeBelowTabs)
        inactive?.isActive = false
        active?.isActive = true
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
