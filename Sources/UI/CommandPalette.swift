import Foundation

/// What the command palette lists: a window's workspaces, or the terminals
/// with agents. Choosing an item goes to its terminal; a workspace's is the
/// one it shows.
enum CommandPalette {
    /// The workspaces, most recently used first, or the agents in order of
    /// how long they have needed the user.
    enum Mode {
        case workspaces, agents

        var placeholder: String {
            switch self {
            case .workspaces: "Go to workspace"
            case .agents: "Go to agent"
            }
        }

        /// Shown when there is nothing to list before any search.
        var emptyMessage: String {
            switch self {
            case .workspaces: "No workspaces"
            case .agents: "No running agents"
            }
        }

        /// Working agents are listed for completeness but don't need the user yet.
        var dimsWorkingAgents: Bool {
            self == .agents
        }
    }

    struct Item: Equatable {
        /// What the row stands for: the workspace for a workspace row, the
        /// terminal for the others.
        var id: UUID
        var terminal: UUID
        /// Every terminal the row stands for, whose agents its dot sums up.
        var terminals: [UUID]
        var title: String
        /// The row's second line: a tab or pane's workspace, or a workspace's
        /// selected tab's title, as the sidebar shows.
        var subtitle: String
        /// A tab or pane's directory, which a search matches though the row
        /// doesn't show it. Left out when it is already the title.
        var detail = ""
        /// The workspace, tab and pane, which a search matches, so "tab 1"
        /// and "left" find terminals. A workspace row has nothing to add.
        var location = ""
        /// The agent running in the terminal.
        var agent: String?

        init(
            id: UUID? = nil, terminal: UUID, terminals: [UUID], title: String, subtitle: String, detail: String = "", location: String = "",
            agent: String? = nil
        ) {
            self.id = id ?? terminal
            self.terminal = terminal
            self.terminals = terminals
            self.title = title
            self.subtitle = subtitle
            self.detail = detail
            self.location = location
            self.agent = agent
        }
    }

    /// What an open palette is refreshed from: the workspaces palette from
    /// its own window, the agents palette from every window's terminals,
    /// unfiltered, so a row whose agent has just ended stays until it closes.
    static func current<Leaf>(
        for mode: Mode, in own: WorkspaceStoreModel<Leaf>, all: [WorkspaceStoreModel<Leaf>], agent: (UUID) -> String? = { _ in nil }
    ) -> [Item] {
        switch mode {
        case .workspaces: workspaces(in: own)
        case .agents: all.flatMap { items(in: $0, agent: agent) }
        }
    }

    /// `items` as they are now in `current`, in their own order. Rows whose
    /// id is no longer in `current` are dropped; rows `current` adds are not
    /// shown, so the list does not move under the user.
    static func refreshed(_ items: [Item], with current: [Item]) -> [Item] {
        let byID = Dictionary(current.map { ($0.id, $0) }) { first, _ in first }
        return items.compactMap { byID[$0.id] }
    }

    // MARK: Items

    /// In sidebar order: each workspace's tabs, a split tab as its panes.
    static func items<Leaf>(in store: WorkspaceStoreModel<Leaf>, agent: (UUID) -> String? = { _ in nil }) -> [Item] {
        store.workspaces.flatMap { workspace in
            workspace.tabs.enumerated().flatMap { index, tab in
                let location = "\(workspace.name) › Tab \(index + 1)"
                let panes = tab.panes.leaves
                guard panes.count > 1 else {
                    return [
                        Item(
                            terminal: tab.focusedLeaf.id, terminals: [tab.focusedLeaf.id], title: tab.title, subtitle: workspace.name,
                            detail: directory(of: tab.focusedLeaf), location: location, agent: agent(tab.focusedLeaf.id))
                    ]
                }
                return zip(panes, positions(in: tab.panes.root)).map { leaf, position in
                    Item(
                        terminal: leaf.id, terminals: [leaf.id], title: leaf.displayTitle, subtitle: workspace.name,
                        detail: directory(of: leaf), location: "\(location) › \(position)", agent: agent(leaf.id))
                }
            }
        }
    }

    /// In sidebar order.
    static func workspaces<Leaf>(in store: WorkspaceStoreModel<Leaf>) -> [Item] {
        store.workspaces.compactMap { workspace in
            guard let tab = workspace.selectedTab else { return nil }
            return Item(
                id: workspace.id, terminal: tab.focusedLeaf.id, terminals: workspace.tabs.flatMap { $0.panes.leaves.map(\.id) },
                title: workspace.name, subtitle: tab.title)
        }
    }

    private static func directory(of leaf: some PaneLeaf) -> String {
        guard let directory = leaf.workingDirectory?.abbreviatingHome, directory != leaf.displayTitle else { return "" }
        return directory
    }

    /// Each pane named for its side of the outermost split along each axis,
    /// such as "Left" or "Top right". When that leaves two panes with the
    /// same name, the panes are numbered instead.
    static func positions<Leaf>(in root: PaneNode<Leaf>) -> [String] {
        var names: [String] = []
        func visit(_ node: PaneNode<Leaf>, vertical: String?, horizontal: String?) {
            guard let first = node.first, let second = node.second else {
                let name = [vertical, horizontal].compactMap { $0 }.joined(separator: " ")
                return names.append(name.prefix(1).uppercased() + name.dropFirst())
            }
            if node.axis == .horizontal {
                visit(first, vertical: vertical, horizontal: horizontal ?? "left")
                visit(second, vertical: vertical, horizontal: horizontal ?? "right")
            } else {
                visit(first, vertical: vertical ?? "top", horizontal: horizontal)
                visit(second, vertical: vertical ?? "bottom", horizontal: horizontal)
            }
        }
        visit(root, vertical: nil, horizontal: nil)
        guard Set(names).count < names.count else { return names }
        return names.indices.map { "Pane \($0 + 1)" }
    }

    // MARK: Order

    /// Most recently focused first, so the place in view leads and the one
    /// before it follows. An item ranks by its most recently focused terminal,
    /// and items with none focused yet keep their order.
    static func recentFirst(_ items: [Item], recentlyFocused: [UUID]) -> [Item] {
        let rank = Dictionary(recentlyFocused.enumerated().map { ($1, $0) }) { first, _ in first }
        return items.enumerated()
            .map { (item: $0.element, key: ($0.element.terminals.compactMap { rank[$0] }.min() ?? .max, $0.offset)) }
            .sorted { $0.key < $1.key }
            .map(\.item)
    }

    /// The agent in view, then the ones waiting for input, the finished
    /// ones, the idle ones and the working ones. Each state comes longest
    /// first, except idle agents, which have no time to go by and keep the
    /// sidebar's order. Terminals without a running agent are left out.
    static func agents(_ items: [Item], current: UUID?, statuses: [UUID: AgentStatus]) -> [Item] {
        func rank(_ indicator: AgentIndicator?) -> Int {
            switch indicator {
            case .waiting: 0
            case .done: 1
            // An idle agent can take its next prompt, which one still working can't.
            case nil: 2
            case .working: 3
            }
        }
        return items.enumerated()
            .compactMap { index, item -> (item: Item, key: (Int, Int, Date, Int))? in
                guard item.agent != nil else { return nil }
                let status = statuses[item.terminal]
                return (item, (item.terminal == current ? 0 : 1, rank(status?.indicator), status?.since ?? .distantPast, index))
            }
            .sorted { $0.key < $1.key }
            .map(\.item)
    }

    // MARK: Search

    /// The items matching the query, best first. Ties keep their listed order.
    static func filter(_ items: [Item], query: String) -> [Item] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        return items.enumerated()
            .compactMap { index, item in score(words, in: item).map { (item: item, score: $0, index: index) } }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.item)
    }

    /// A query found in the title alone outranks one that needs the location,
    /// directory or agent too.
    private static func score(_ words: [String], in item: Item) -> Int? {
        if let score = score(words, in: [item.title]) { return score + 1000 }
        return score(words, in: [item.location, item.title, item.subtitle, item.detail] + [item.agent].compactMap { $0 })
    }

    /// Nil unless every word of the query is found in one of the texts, in
    /// any order, ignoring case. A word counts for most as a whole word of a
    /// text, then as the start of one, then anywhere in a text, and least as
    /// its letters in order within one text, so "an" doesn't take its "a" from
    /// the location and its "n" from the title. A number has to be a whole
    /// word, so "2" finds "Tab 2" but not "any2any" or "Tab 12".
    private static func score(_ words: [String], in texts: [String]) -> Int? {
        let texts = texts.map { $0.lowercased() }
        let textWords = texts.flatMap { $0.split { !$0.isLetter && !$0.isNumber } }
        var total = 0
        for word in words {
            if textWords.contains(where: { $0 == word }) {
                total += 40
            } else if word.allSatisfy(\.isNumber) {
                return nil
            } else if textWords.contains(where: { $0.hasPrefix(word) }) {
                total += 30
            } else if texts.contains(where: { $0.contains(word) }) {
                total += 20
            } else if texts.contains(where: { isSubsequence(word, of: $0) }) {
                total += 10
            } else {
                return nil
            }
        }
        return total
    }

    private static func isSubsequence(_ word: String, of text: String) -> Bool {
        var remaining = text[...]
        for character in word {
            guard let match = remaining.firstIndex(of: character) else { return false }
            remaining = remaining[remaining.index(after: match)...]
        }
        return true
    }
}
