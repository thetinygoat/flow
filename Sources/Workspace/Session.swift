import Foundation

/// What survives a relaunch: each window's position and workspaces, the
/// workspaces' names, their tabs' working directories and zoomed and focused panes, the
/// ids of workspaces and terminals, and which of each is selected. Shell
/// processes and screen contents do not.
struct Session: Codable, Equatable {
    struct Window: Codable, Equatable {
        var workspaces: [Workspace]
        var selectedWorkspace: Int
        var frame: CGRect?
    }

    struct Workspace: Codable, Equatable {
        /// Agents running in a terminal are told these ids, so they must stay
        /// the same across relaunches.
        var id: UUID
        var customName: String?
        var tabs: [Tab]
        var selectedTab: Int
    }

    struct Tab: Codable, Equatable {
        var layout: Layout
        /// Index of the zoomed pane among the layout's terminals, in order.
        var zoomedPane: Int?
        /// Index of the focused pane, counted the same way. Missing from
        /// files saved before it was kept.
        var focusedPane: Int? = nil
    }

    indirect enum Layout: Codable, Equatable {
        case terminal(id: UUID, workingDirectory: String?)
        case split(axis: SplitAxis, ratio: Double, first: Layout, second: Layout)

        init<Leaf>(node: PaneNode<Leaf>) {
            switch node.content {
            case .leaf(let leaf):
                self = .terminal(id: leaf.id, workingDirectory: leaf.workingDirectory)
            case .split(let axis, let first, let second):
                self = .split(axis: axis, ratio: node.ratio, first: Layout(node: first), second: Layout(node: second))
            }
        }

        func makeNode<Leaf>(_ makeLeaf: (UUID, String?) -> Leaf) -> PaneNode<Leaf> {
            switch self {
            case .terminal(let id, let workingDirectory):
                return PaneNode(leaf: makeLeaf(id, workingDirectory))
            case .split(let axis, let ratio, let first, let second):
                return PaneNode(axis: axis, first: first.makeNode(makeLeaf), second: second.makeNode(makeLeaf), ratio: ratio)
            }
        }
    }

    var windows: [Window]

    static let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(AppFolder.name, isDirectory: true).appendingPathComponent("session.json")
    }()

    /// A file that cannot be read is copied to `session.json.unreadable`
    /// first, since the next save replaces it.
    static func load(from url: URL = fileURL) -> Session? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(Session.self, from: data)
        } catch {
            logger.error("could not read the saved session, keeping a copy: \(error)")
            let copy = URL(fileURLWithPath: url.path + ".unreadable")
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: url, to: copy)
            return nil
        }
    }

    @discardableResult
    func save(to url: URL = fileURL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(self).write(to: url, options: .atomic)
            return true
        } catch {
            logger.error("failed to save session: \(error)")
            return false
        }
    }
}

extension WorkspaceStoreModel {
    func snapshot(frame: CGRect? = nil) -> Session.Window {
        Session.Window(
            workspaces: workspaces.map { workspace in
                Session.Workspace(
                    id: workspace.id,
                    customName: workspace.customName,
                    tabs: workspace.tabs.map { tab in
                        Session.Tab(
                            layout: Session.Layout(node: tab.panes.root),
                            zoomedPane: tab.panes.zoomed.flatMap { zoomed in tab.panes.leaves.firstIndex { $0 === zoomed } },
                            focusedPane: tab.panes.leaves.firstIndex { $0 === tab.focusedLeaf })
                    },
                    selectedTab: workspace.tabs.firstIndex { $0 === workspace.selectedTab } ?? 0)
            },
            selectedWorkspace: workspaces.firstIndex { $0 === selected } ?? 0,
            frame: frame)
    }

    /// Rebuilds one window's workspaces. `makeLeaf` recreates a terminal from
    /// its saved id and working directory, given the id of its workspace.
    /// Workspaces whose tabs were all lost are skipped.
    func restore(_ window: Session.Window, makeLeaf: (_ id: UUID, _ workingDirectory: String?, _ workspace: UUID) -> Leaf) {
        performBatch {
            var selectedWorkspace: WorkspaceModel<Leaf>?
            for (workspaceIndex, saved) in window.workspaces.enumerated() {
                let workspace = addWorkspace(id: saved.id, customName: saved.customName)
                var selectedTab: TabModel<Leaf>?
                for (tabIndex, tab) in saved.tabs.enumerated() {
                    let root = tab.layout.makeNode { makeLeaf($0, $1, workspace.id) }
                    let leaves = root.leaves
                    guard let first = leaves.first else { continue }
                    let panes = PaneTreeModel(root: root)
                    func leaf(at index: Int?) -> Leaf? {
                        index.flatMap { leaves.indices.contains($0) ? leaves[$0] : nil }
                    }
                    let zoomed = leaf(at: tab.zoomedPane)
                    if let zoomed { panes.toggleZoom(zoomed) }
                    let restored = TabModel(panes: panes, focused: zoomed ?? leaf(at: tab.focusedPane) ?? first)
                    workspace.add(restored)
                    if tabIndex == saved.selectedTab { selectedTab = restored }
                }
                if let selectedTab { workspace.select(selectedTab) }
                if workspace.tabs.isEmpty {
                    remove(workspace)
                } else if workspaceIndex == window.selectedWorkspace {
                    selectedWorkspace = workspace
                }
            }
            if let selectedWorkspace { select(selectedWorkspace) }
        }
    }
}

extension Session.Window {
    /// A saved frame whose title bar would land on no connected screen, as
    /// when the display it was on is unplugged, is fitted and centred on the
    /// first screen instead. `screens` are visible frames, the menu bar
    /// screen first.
    static func placing(_ frame: CGRect, on screens: [CGRect]) -> CGRect {
        let titleBar = CGRect(x: frame.minX, y: frame.maxY - 28, width: frame.width, height: 28)
        guard let screen = screens.first,
            !screens.contains(where: { $0.intersection(titleBar).width >= 80 })
        else { return frame }
        let size = CGSize(width: min(frame.width, screen.width), height: min(frame.height, screen.height))
        return CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// Slow storage must not stall input or accumulate obsolete session snapshots.
final class SessionWriter {
    private let queue = DispatchQueue(label: "dev.thetinygoat.flow.session", qos: .utility)
    private let lock = NSLock()
    private var pending: Session?
    private var isWriting = false
    private var lastSaved: Session?
    private let write: (Session) -> Bool

    init(write: @escaping (Session) -> Bool = { $0.save() }) {
        self.write = write
    }

    func save(_ session: Session) {
        lock.lock()
        defer { lock.unlock() }
        pending = session
        guard !isWriting else { return }
        isWriting = true
        queue.async { self.drain() }
    }

    func flush(_ session: Session) {
        save(session)
        queue.sync {}
    }

    private func drain() {
        while true {
            lock.lock()
            guard let session = pending else {
                isWriting = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            if session != lastSaved, write(session) {
                lastSaved = session
            }
        }
    }
}
