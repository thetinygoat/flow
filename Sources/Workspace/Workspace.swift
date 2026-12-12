import Foundation

extension String {
    /// "/Users/me/Code" becomes "~/Code".
    var abbreviatingHome: String {
        let home = NSHomeDirectory()
        guard self == home || hasPrefix(home + "/") else { return self }
        return "~" + dropFirst(home.count)
    }

    /// "/Users/me/Code/flow" becomes "flow"; home and the root keep "~" and "/".
    var folderName: String {
        let path = abbreviatingHome
        guard path != "~", path != "/" else { return path }
        return (path as NSString).lastPathComponent
    }
}

extension PaneLeaf {
    /// The terminal's own title, or else where it is.
    var displayTitle: String {
        if !title.isEmpty { return title }
        guard let workingDirectory, !workingDirectory.isEmpty else { return "Terminal" }
        return workingDirectory.abbreviatingHome
    }
}

/// Notifications from a model and the models inside it, coalesced while
/// one of its own methods runs so each method reports once. The model calls
/// `onChange` itself, outside any access to this.
private struct ChangeReporter {
    var onChange: (() -> Void)?
    var onLayoutChange: (() -> Void)?
    private var depth = 0
    private var pending = false

    /// Whether to report the change now, rather than when the outermost
    /// method ends.
    mutating func noteChange() -> Bool {
        guard depth > 0 else { return true }
        pending = true
        return false
    }

    mutating func begin() {
        depth += 1
    }

    /// Whether the outermost method has finished with a change to report.
    mutating func end() -> Bool {
        depth -= 1
        guard depth == 0, pending else { return false }
        pending = false
        return true
    }
}

final class TabModel<Leaf: PaneLeaf> {
    let id = UUID()
    let panes: PaneTreeModel<Leaf>
    private(set) var focusedLeaf: Leaf
    private var reporter = ChangeReporter()

    /// After each change to the tab, its panes included.
    var onChange: (() -> Void)? {
        get { reporter.onChange }
        set { reporter.onChange = newValue }
    }

    /// After a divider in the tab moves.
    var onLayoutChange: (() -> Void)? {
        get { reporter.onLayoutChange }
        set { reporter.onLayoutChange = newValue }
    }

    convenience init(leaf: Leaf) {
        self.init(panes: PaneTreeModel(leaf: leaf), focused: leaf)
    }

    init(panes: PaneTreeModel<Leaf>, focused: Leaf) {
        self.panes = panes
        focusedLeaf = focused
        panes.onChange = { [weak self] in self?.changed() }
        panes.onLayoutChange = { [weak self] in self?.reporter.onLayoutChange?() }
    }

    var title: String {
        focusedLeaf.displayTitle
    }

    private func changed() {
        if reporter.noteChange() { reporter.onChange?() }
    }

    private func mutate(_ changes: () -> Void) {
        reporter.begin()
        changes()
        if reporter.end() { reporter.onChange?() }
    }

    func focus(_ leaf: Leaf) {
        guard panes.contains(leaf), focusedLeaf !== leaf else { return }
        focusedLeaf = leaf
        changed()
    }

    /// Removes a pane that is not the tab's last. Focus only moves when the
    /// removed pane had it, so a pane closing in the background leaves the
    /// user typing where they were.
    func removePane(_ leaf: Leaf) {
        mutate {
            guard let next = panes.remove(leaf), focusedLeaf === leaf else { return }
            focusedLeaf = next
            changed()
        }
    }

    /// Splits a pane and focuses the new one.
    func split(_ leaf: Leaf, direction: SplitDirection, with newLeaf: Leaf) {
        mutate {
            panes.split(leaf, direction: direction, with: newLeaf)
            focus(newLeaf)
        }
    }
}

/// Which tabs a close-tab request closes, relative to the tab it came from.
enum TabCloseMode {
    case this, others, right
}

final class WorkspaceModel<Leaf: PaneLeaf> {
    let id: UUID
    /// Set when the user renames the workspace. Otherwise the name follows
    /// the focused pane's directory.
    private(set) var customName: String?
    private(set) var tabs: [TabModel<Leaf>] = []
    private(set) var selectedTab: TabModel<Leaf>?
    private var reporter = ChangeReporter()

    /// After each change to the workspace, its tabs included.
    var onChange: (() -> Void)? {
        get { reporter.onChange }
        set { reporter.onChange = newValue }
    }

    /// After a divider in one of its tabs moves.
    var onLayoutChange: (() -> Void)? {
        get { reporter.onLayoutChange }
        set { reporter.onLayoutChange = newValue }
    }
    /// By directory, so going back to a tab or pane looks nothing up again.
    private var derivedNames: [String: String] = [:]
    private let resolveName: (String) -> String

    init(
        id: UUID = UUID(), customName: String? = nil,
        resolveName: @escaping (String) -> String = { WorkspaceModel<Leaf>.name(forDirectory: $0) }
    ) {
        self.id = id
        self.customName = customName
        self.resolveName = resolveName
    }

    var name: String {
        if let customName { return customName }
        guard let directory = selectedTab?.focusedLeaf.workingDirectory else { return "~" }
        if let name = derivedNames[directory] { return name }
        let name = resolveName(directory)
        derivedNames[directory] = name
        return name
    }

    func invalidateDerivedNames() {
        derivedNames.removeAll()
    }

    /// Nil gives the workspace its automatic name back.
    func rename(to name: String?) {
        guard name != customName else { return }
        customName = name
        changed()
    }

    private func changed() {
        if reporter.noteChange() { reporter.onChange?() }
    }

    /// Inside a repository the workspace is named after it, so it keeps its
    /// name in a subdirectory. A repository at home holds dotfiles rather than
    /// a project, so it names nothing.
    static func name(forDirectory directory: String, home: String? = GitRepository.home) -> String {
        guard let repository = GitRepository(containing: directory), repository.workTree != home else {
            return directory.folderName
        }
        return (repository.workTree as NSString).lastPathComponent
    }

    /// The tab is added at the end and selected.
    func add(_ tab: TabModel<Leaf>) {
        tab.onChange = { [weak self] in self?.changed() }
        tab.onLayoutChange = { [weak self] in self?.reporter.onLayoutChange?() }
        tabs.append(tab)
        selectedTab = tab
        changed()
    }

    func remove(_ tab: TabModel<Leaf>) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.onChange = nil
        tab.onLayoutChange = nil
        tabs.remove(at: index)
        if selectedTab === tab {
            selectedTab = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)]
        }
        changed()
    }

    func select(_ tab: TabModel<Leaf>) {
        guard selectedTab !== tab, tabs.contains(where: { $0 === tab }) else { return }
        selectedTab = tab
        changed()
    }

    func tabs(closing mode: TabCloseMode, from tab: TabModel<Leaf>) -> [TabModel<Leaf>] {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return [] }
        switch mode {
        case .this: return [tab]
        case .others: return tabs.filter { $0 !== tab }
        case .right: return Array(tabs[(index + 1)...])
        }
    }

    func tab(containing leaf: Leaf) -> TabModel<Leaf>? {
        tabs.first { $0.panes.contains(leaf) }
    }
}

/// All workspaces plus which one is selected. Observers get `onChange` after
/// each mutation, or once at the end of the outermost nonempty batch.
final class WorkspaceStoreModel<Leaf: PaneLeaf> {
    private(set) var workspaces: [WorkspaceModel<Leaf>] = []
    private(set) var selected: WorkspaceModel<Leaf>?
    /// Terminals by when they last had focus, most recent first.
    private(set) var recentlyFocused: [UUID] = []
    /// After each change to the store or anything in it, or once at the end
    /// of a batch.
    var onChange: (() -> Void)?
    /// After a divider moves, which is saved but changes nothing shown
    /// outside the panes.
    var onLayoutChange: (() -> Void)?
    private var batchDepth = 0
    private var hasPendingChange = false

    /// The new workspace goes right after the selected one, next to the work
    /// it was opened from, and becomes the selected one.
    @discardableResult
    func addWorkspace(id: UUID = UUID(), customName: String? = nil) -> WorkspaceModel<Leaf> {
        let workspace = WorkspaceModel<Leaf>(id: id, customName: customName)
        workspace.onChange = { [weak self] in self?.notifyChanged() }
        workspace.onLayoutChange = { [weak self] in self?.onLayoutChange?() }
        let index = selected.flatMap { selected in workspaces.firstIndex { $0 === selected } }.map { $0 + 1 } ?? workspaces.endIndex
        workspaces.insert(workspace, at: index)
        selected = workspace
        notifyChanged()
        return workspace
    }

    func remove(_ workspace: WorkspaceModel<Leaf>) {
        guard let index = workspaces.firstIndex(where: { $0 === workspace }) else { return }
        workspace.onChange = nil
        workspace.onLayoutChange = nil
        workspaces.remove(at: index)
        if selected === workspace {
            selected = workspaces.isEmpty ? nil : workspaces[min(index, workspaces.count - 1)]
        }
        notifyChanged()
    }

    func select(_ workspace: WorkspaceModel<Leaf>) {
        guard selected !== workspace, workspaces.contains(where: { $0 === workspace }) else { return }
        selected = workspace
        notifyChanged()
    }

    @discardableResult
    func move(_ workspace: WorkspaceModel<Leaf>, toInsertionIndex index: Int) -> Bool {
        guard (0...workspaces.count).contains(index),
            let source = workspaces.firstIndex(where: { $0 === workspace })
        else { return false }
        let destination = index > source ? index - 1 : index
        guard source != destination else { return true }
        workspaces.remove(at: source)
        workspaces.insert(workspace, at: destination)
        notifyChanged()
        return true
    }

    /// Closed terminals drop out here, so the list stays as long as the
    /// window has terminals.
    func noteFocus(_ leaf: Leaf) {
        let open = Set(workspaces.flatMap(\.tabs).flatMap(\.panes.leaves).map(\.id))
        recentlyFocused.removeAll { $0 == leaf.id || !open.contains($0) }
        recentlyFocused.insert(leaf.id, at: 0)
    }

    func workspace(containing leaf: Leaf) -> (WorkspaceModel<Leaf>, TabModel<Leaf>)? {
        for workspace in workspaces {
            if let tab = workspace.tab(containing: leaf) { return (workspace, tab) }
        }
        return nil
    }

    private func notifyChanged() {
        guard batchDepth == 0 else {
            hasPendingChange = true
            return
        }
        onChange?()
    }

    func performBatch(_ changes: () -> Void) {
        batchDepth += 1
        changes()
        batchDepth -= 1
        if batchDepth == 0, hasPendingChange {
            hasPendingChange = false
            notifyChanged()
        }
    }
}
