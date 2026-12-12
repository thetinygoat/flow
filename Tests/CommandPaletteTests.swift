import XCTest

final class CommandPaletteTests: XCTestCase {
    private typealias Item = CommandPalette.Item

    // MARK: Items

    func testListsEachTerminalOnceInSidebarOrder() {
        let store = TestStore()
        let a = FakeLeaf("vim", workingDirectory: "/src/api"), b = FakeLeaf(workingDirectory: "/src/api"), c = FakeLeaf("logs")
        let api = store.addWorkspace(customName: "api")
        api.add(TestTab(leaf: a))
        let split = TestTab(leaf: b)
        split.panes.split(b, direction: .right, with: c)
        api.add(split)
        let d = FakeLeaf("zsh")
        store.addWorkspace(customName: "web").add(TestTab(leaf: d))

        let items = CommandPalette.items(in: store)
        XCTAssertEqual(
            items.map { "\($0.title) | \($0.subtitle) | \($0.detail) | \($0.location)" },
            [
                "vim | api | /src/api | api › Tab 1",
                "/src/api | api |  | api › Tab 2 › Left",
                "logs | api |  | api › Tab 2 › Right",
                "zsh | web |  | web › Tab 1",
            ])
        XCTAssertEqual(items.map(\.terminal), [a, b, c, d].map(\.id))
    }

    func testFindsAWorkspacesOnlyTabByNumber() {
        let store = TestStore()
        let a = FakeLeaf("a"), b = FakeLeaf("b"), c = FakeLeaf("c"), d = FakeLeaf("d")
        let api = store.addWorkspace(customName: "api")
        api.add(TestTab(leaf: a))
        let split = TestTab(leaf: b)
        split.panes.split(b, direction: .down, with: c)
        api.add(split)
        store.addWorkspace(customName: "web").add(TestTab(leaf: d))

        let items = CommandPalette.items(in: store)
        XCTAssertEqual(items.map(\.location), ["api › Tab 1", "api › Tab 2 › Top", "api › Tab 2 › Bottom", "web › Tab 1"])
        XCTAssertEqual(CommandPalette.filter(items, query: "web tab 1").map(\.title), ["d"])
    }

    func testDetailIsTheDirectoryUnlessItIsTheTitle() {
        let store = TestStore()
        let home = NSHomeDirectory()
        store.addWorkspace(customName: "w").add(TestTab(leaf: FakeLeaf("vim", workingDirectory: home + "/src")))
        store.addWorkspace(customName: "x").add(TestTab(leaf: FakeLeaf(workingDirectory: home + "/src")))
        store.addWorkspace(customName: "y").add(TestTab(leaf: FakeLeaf()))
        XCTAssertEqual(CommandPalette.items(in: store).map { "\($0.title) | \($0.detail)" }, ["vim | ~/src", "~/src | ", "Terminal | "])
    }

    // MARK: Pane names

    /// Builds a tab's split from its first pane; each step splits an existing
    /// pane, named by letter, and adds the next letter.
    private func tree(_ splits: [(String, SplitDirection)]) -> (tree: TestTree, panes: [String: FakeLeaf]) {
        var panes = ["a": FakeLeaf("a")]
        let tree = TestTree(leaf: panes["a"]!)
        for (pane, direction) in splits {
            let added = FakeLeaf(String(UnicodeScalar(UInt8(97 + panes.count))))
            tree.split(panes[pane]!, direction: direction, with: added)
            panes[added.title] = added
        }
        return (tree, panes)
    }

    /// Each pane's name, keyed by the pane, so tests read independent of tree order.
    private func names(_ tree: TestTree) -> [String: String] {
        Dictionary(uniqueKeysWithValues: zip(tree.leaves.map(\.title), CommandPalette.positions(in: tree.root)))
    }

    func testNamesTwoPanesSideBySide() {
        XCTAssertEqual(names(tree([("a", .right)]).tree), ["a": "Left", "b": "Right"])
    }

    func testNamesTwoPanesStacked() {
        XCTAssertEqual(names(tree([("a", .down)]).tree), ["a": "Top", "b": "Bottom"])
    }

    func testNamesFollowWhereAPaneIsNotWhenItWasMade() {
        XCTAssertEqual(names(tree([("a", .left)]).tree), ["a": "Right", "b": "Left"])
        XCTAssertEqual(names(tree([("a", .up)]).tree), ["a": "Bottom", "b": "Top"])
    }

    func testNamesAPaneBesideASplitColumn() {
        XCTAssertEqual(names(tree([("a", .right), ("b", .down)]).tree), ["a": "Left", "b": "Top right", "c": "Bottom right"])
        XCTAssertEqual(names(tree([("a", .right), ("a", .down)]).tree), ["a": "Top left", "c": "Bottom left", "b": "Right"])
    }

    func testNamesAPaneBelowASplitRow() {
        XCTAssertEqual(names(tree([("a", .down), ("a", .right)]).tree), ["a": "Top left", "c": "Top right", "b": "Bottom"])
        XCTAssertEqual(names(tree([("a", .down), ("b", .right)]).tree), ["a": "Top", "b": "Bottom left", "c": "Bottom right"])
    }

    func testNamesEveryCornerOfAGridWhicheverWayItWasSplit() {
        let corners = ["Top left", "Top right", "Bottom left", "Bottom right"]
        let columnsFirst = names(tree([("a", .right), ("a", .down), ("b", .down)]).tree)
        XCTAssertEqual(columnsFirst, ["a": "Top left", "c": "Bottom left", "b": "Top right", "d": "Bottom right"])
        let rowsFirst = names(tree([("a", .down), ("a", .right), ("b", .right)]).tree)
        XCTAssertEqual(rowsFirst, ["a": "Top left", "c": "Top right", "b": "Bottom left", "d": "Bottom right"])
        XCTAssertEqual(Set(columnsFirst.values), Set(corners))
    }

    func testNamesIgnoreHowFarADividerIsDragged() {
        let (tree, _) = tree([("a", .right), ("b", .down)])
        tree.root.setRatio(0.9)
        tree.root.children?.second.setRatio(0.1)
        XCTAssertEqual(names(tree), ["a": "Left", "b": "Top right", "c": "Bottom right"])
    }

    func testNamesIgnoreZoom() {
        let (tree, panes) = tree([("a", .right)])
        tree.toggleZoom(panes["b"]!)
        XCTAssertEqual(names(tree), ["a": "Left", "b": "Right"])
    }

    func testNumbersPanesInTreeOrderWhenTheirSidesRepeat() {
        XCTAssertEqual(CommandPalette.positions(in: tree([("a", .right), ("b", .right)]).tree.root), ["Pane 1", "Pane 2", "Pane 3"])
        XCTAssertEqual(CommandPalette.positions(in: tree([("a", .down), ("b", .down)]).tree.root), ["Pane 1", "Pane 2", "Pane 3"])
    }

    func testOneRepeatNumbersEveryPaneInTheTab() {
        let (tree, _) = tree([("a", .right), ("b", .down), ("c", .right)])
        XCTAssertEqual(names(tree), ["a": "Pane 1", "b": "Pane 2", "c": "Pane 3", "d": "Pane 4"])
    }

    func testNamesComeBackWhenTheRepeatCloses() {
        let (tree, panes) = tree([("a", .right), ("b", .right)])
        XCTAssertEqual(names(tree), ["a": "Pane 1", "b": "Pane 2", "c": "Pane 3"])
        _ = tree.remove(panes["b"]!)
        XCTAssertEqual(names(tree), ["a": "Left", "c": "Right"])
    }

    func testEachItemCarriesItsOwnPanesName() {
        let store = TestStore()
        let (tree, panes) = tree([("a", .left), ("a", .down)])
        store.addWorkspace(customName: "api").add(TestTab(panes: tree, focused: panes["a"]!))
        let locations = Dictionary(uniqueKeysWithValues: CommandPalette.items(in: store).map { ($0.title, $0.location) })
        XCTAssertEqual(locations, ["b": "api › Tab 1 › Left", "a": "api › Tab 1 › Top right", "c": "api › Tab 1 › Bottom right"])
    }

    // MARK: Workspaces

    func testListsEachWorkspaceAsTheTerminalItShows() {
        let store = TestStore()
        let a = FakeLeaf("vim", workingDirectory: "/src/api"), b = FakeLeaf("logs"), c = FakeLeaf("tail", workingDirectory: "/var/log")
        let api = store.addWorkspace(customName: "api")
        api.add(TestTab(leaf: a))
        let split = TestTab(leaf: b)
        split.panes.split(b, direction: .right, with: c)
        split.focus(c)
        api.add(split)
        api.select(api.tabs[0])
        let web = store.addWorkspace(customName: "web")
        web.add(TestTab(leaf: FakeLeaf("zsh")))
        let items = CommandPalette.workspaces(in: store)
        XCTAssertEqual(items.map { "\($0.title) | \($0.subtitle)" }, ["api | vim", "web | zsh"])
        XCTAssertEqual(items[0].terminal, a.id)
        XCTAssertEqual(items[0].terminals, [a, b, c].map(\.id))

        api.select(split)
        XCTAssertEqual(CommandPalette.workspaces(in: store)[0].terminal, c.id)
    }

    func testAWorkspaceRanksByItsMostRecentlyFocusedTerminal() {
        let store = TestStore()
        let a = FakeLeaf(), b = FakeLeaf(), c = FakeLeaf()
        let api = store.addWorkspace(customName: "api")
        api.add(TestTab(leaf: a))
        api.add(TestTab(leaf: b))
        api.select(api.tabs[0])
        store.addWorkspace(customName: "web").add(TestTab(leaf: c))
        store.noteFocus(a)
        store.noteFocus(c)
        store.noteFocus(b)
        let items = CommandPalette.recentFirst(CommandPalette.workspaces(in: store), recentlyFocused: store.recentlyFocused)
        XCTAssertEqual(items.map(\.title), ["api", "web"])
    }

    // MARK: Recency

    func testMostRecentlyFocusedComeFirst() {
        let items = ["a", "b", "c", "d"].map { item($0) }
        XCTAssertEqual(CommandPalette.recentFirst(items, recentlyFocused: [items[3], items[1]].map(\.terminal)).map(\.title), ["d", "b", "a", "c"])
    }

    func testRecencyIgnoresClosedTerminals() {
        let items = ["a", "b"].map { item($0) }
        XCTAssertEqual(CommandPalette.recentFirst(items, recentlyFocused: [UUID(), items[1].terminal]).map(\.title), ["b", "a"])
    }

    func testStoreKeepsEachOpenTerminalOnceMostRecentFirst() {
        let store = TestStore()
        let a = FakeLeaf(), b = FakeLeaf(), c = FakeLeaf()
        let workspace = store.addWorkspace()
        let tab = TestTab(leaf: a)
        tab.panes.split(a, direction: .right, with: b)
        tab.panes.split(b, direction: .down, with: c)
        workspace.add(tab)
        [a, b, c, a].forEach(store.noteFocus)
        XCTAssertEqual(store.recentlyFocused, [a.id, c.id, b.id])

        tab.removePane(c)
        store.noteFocus(b)
        XCTAssertEqual(store.recentlyFocused, [b.id, a.id])
    }

    // MARK: Agents

    /// The terminals named in `statuses` or `idle` run an agent.
    private func agents(
        _ items: [Item], current: Item? = nil, idle: Set<String> = [],
        _ statuses: [String: (AgentIndicator, TimeInterval)]
    ) -> [String] {
        let items = items.map { item in
            var item = item
            item.agent = statuses[item.title] != nil || idle.contains(item.title) ? "agent" : nil
            return item
        }
        let byTitle = Dictionary(uniqueKeysWithValues: items.map { ($0.title, $0.terminal) })
        let statuses = Dictionary(
            uniqueKeysWithValues: statuses.map { title, status in
                (byTitle[title]!, AgentStatus(indicator: status.0, since: Date(timeIntervalSince1970: status.1)))
            })
        return CommandPalette.agents(items, current: current?.terminal, statuses: statuses).map(\.title)
    }

    func testAgentsWaitingComeFirstThenFinishedThenWorking() {
        let items = ["a", "b", "c", "d"].map { item($0) }
        XCTAssertEqual(agents(items, ["a": (.working, 1), "b": (.done, 2), "c": (.waiting, 3)]), ["c", "b", "a"])
    }

    func testAgentsInTheSameStateComeLongestFirst() {
        let items = ["a", "b", "c", "d"].map { item($0) }
        XCTAssertEqual(agents(items, ["a": (.waiting, 30), "b": (.waiting, 10), "c": (.waiting, 20), "d": (.done, 0)]), ["b", "c", "a", "d"])
    }

    func testIdleAgentsComeAfterFinishedAndBeforeWorkingInListedOrder() {
        let items = ["a", "b", "c", "d", "e"].map { item($0) }
        XCTAssertEqual(agents(items, idle: ["d", "b"], ["a": (.working, 1), "c": (.done, 2)]), ["c", "b", "d", "a"])
    }

    func testAgentsThatStartedTogetherKeepTheirListedOrder() {
        let items = ["a", "b", "c"].map { item($0) }
        XCTAssertEqual(agents(items, ["c": (.done, 5), "a": (.done, 5), "b": (.done, 5)]), ["a", "b", "c"])
    }

    func testAgentsPutTheTerminalInViewFirst() {
        let items = ["a", "b", "c"].map { item($0) }
        XCTAssertEqual(agents(items, current: items[2], ["a": (.waiting, 2), "b": (.waiting, 1), "c": (.working, 0)]), ["c", "b", "a"])
        XCTAssertEqual(agents(items, current: items[0], ["a": (.waiting, 1)]), ["a"])
        XCTAssertEqual(agents(items, current: items[0], ["b": (.waiting, 1)]), ["b"], "the terminal in view has no agent")
        XCTAssertEqual(agents(items, current: items[1], idle: ["b"], ["a": (.waiting, 1)]), ["b", "a"], "even an idle one")
    }

    // MARK: Search

    func testEmptyQueryKeepsEveryItemInOrder() {
        let items = ["a", "b", "c"].map { item($0) }
        XCTAssertEqual(CommandPalette.filter(items, query: "  "), items)
    }

    func testMatchesCharactersInOrderIgnoringCase() {
        let items = ["Flow", "wolf", "shell"].map { item($0) }
        XCTAssertEqual(CommandPalette.filter(items, query: "FW").map(\.title), ["Flow"])
        XCTAssertEqual(CommandPalette.filter(items, query: "zz"), [])
    }

    func testWordStartsAndRunsRankFirst() {
        let items = ["selfless", "my flow", "fl"].map { item($0) }
        XCTAssertEqual(CommandPalette.filter(items, query: "fl").map(\.title), ["fl", "my flow", "selfless"])
    }

    func testTitleMatchesOutrankLocationMatches() {
        let items = [item("zsh", location: "api"), item("api docs", location: "web")]
        XCTAssertEqual(CommandPalette.filter(items, query: "api").map(\.title), ["api docs", "zsh"])
    }

    func testQueryCanNameTheLocationAndTitle() {
        let items = [item("zsh", location: "api"), item("zsh", location: "web")]
        XCTAssertEqual(CommandPalette.filter(items, query: "web zsh").map(\.location), ["web"])
    }

    func testMatchesTheDirectory() {
        var vim = item("vim")
        vim.detail = "~/src/api"
        XCTAssertEqual(CommandPalette.filter([vim, item("zsh")], query: "src api").map(\.title), ["vim"])
    }

    func testEveryWordHasToMatchInAnyOrder() {
        let items = [
            item("~/C/any2any", location: "any2any › Tab 1"),
            item("~/C/flow", location: "flow › Tab 2"),
            item("~/C/getflowterm", location: "getflowterm › Tab 12"),
        ]
        XCTAssertEqual(CommandPalette.filter(items, query: "tab flow").map(\.location), ["flow › Tab 2", "getflowterm › Tab 12"])
        XCTAssertEqual(CommandPalette.filter(items, query: "term").map(\.location), ["getflowterm › Tab 12"])
    }

    func testLettersInOrderStayWithinOneField() {
        let items = [
            item("~/Code/any2any", location: "any2any › Tab 1"),
            item("~/Code/segment", location: "segment › Tab 1"),
        ]
        XCTAssertEqual(CommandPalette.filter(items, query: "an").map(\.title), ["~/Code/any2any"])
        XCTAssertEqual(CommandPalette.filter(items, query: "sgmt").map(\.title), ["~/Code/segment"])
    }

    func testFindsTabsAndPanesByTheirNames() {
        let items = [
            item("zsh", location: "flow › Tab 1 › Left"),
            item("vim", location: "flow › Tab 1 › Right"),
            item("zsh", location: "api › Tab 2 › Left"),
        ]
        XCTAssertEqual(CommandPalette.filter(items, query: "tab 1").map(\.title), ["zsh", "vim"])
        XCTAssertEqual(CommandPalette.filter(items, query: "right").map(\.title), ["vim"])
        XCTAssertEqual(CommandPalette.filter(items, query: "flow lef").map(\.location), ["flow › Tab 1 › Left"])
    }

    func testFindsTerminalsByTheirAgent() {
        var claude = item("~/Code/flow"), codex = item("~/Code/api")
        claude.agent = "claude"
        codex.agent = "codex"
        let items = [claude, codex, item("zsh")]
        XCTAssertEqual(CommandPalette.filter(items, query: "claude").map(\.title), ["~/Code/flow"])
        XCTAssertEqual(CommandPalette.filter(items, query: "cod api").map(\.title), ["~/Code/api"])
    }

    func testItemsCarryTheirTerminalsAgent() {
        let store = TestStore()
        let a = FakeLeaf("a"), b = FakeLeaf("b")
        store.addWorkspace().add(TestTab(leaf: a))
        store.addWorkspace().add(TestTab(leaf: b))
        let items = CommandPalette.items(in: store) { $0 == b.id ? "claude" : nil }
        XCTAssertEqual(items.map(\.agent), [nil, "claude"])
    }

    func testNumbersMatchWholeNumbersOnly() {
        let items = [
            item("~/C/any2any", location: "any2any › Tab 1"),
            item("~/C/flow", location: "flow › Tab 2"),
            item("~/C/getflowterm", location: "getflowterm › Tab 12"),
        ]
        XCTAssertEqual(CommandPalette.filter(items, query: "any tab 2"), [])
        XCTAssertEqual(CommandPalette.filter(items, query: "tab 2").map(\.location), ["flow › Tab 2"])
    }

    // MARK: Refreshing

    func testAWorkspaceRowStaysAWorkspaceRow() {
        let store = TestStore()
        let leaf = FakeLeaf("vim")
        store.addWorkspace(customName: "api").add(TestTab(leaf: leaf))
        let rows = CommandPalette.workspaces(in: store)
        let current = CommandPalette.items(in: store) + CommandPalette.workspaces(in: store)
        XCTAssertEqual(rows[0].terminal, CommandPalette.items(in: store)[0].terminal, "the pane row shares the terminal")
        XCTAssertEqual(CommandPalette.refreshed(rows, with: current).map(\.title), ["api"])
        XCTAssertEqual(CommandPalette.refreshed(rows, with: current).map(\.subtitle), ["vim"])
    }

    func testEachModeIsRefreshedFromWhatItLists() {
        let own = TestStore(), other = TestStore()
        let vim = FakeLeaf("vim"), logs = FakeLeaf("logs")
        own.addWorkspace(customName: "api").add(TestTab(leaf: vim))
        other.addWorkspace(customName: "web").add(TestTab(leaf: logs))
        let workspaces = CommandPalette.current(for: .workspaces, in: own, all: [own, other])
        XCTAssertEqual(workspaces.map(\.title), ["api"])
        XCTAssertEqual(workspaces.map(\.subtitle), ["vim"])
        let agents = CommandPalette.current(for: .agents, in: own, all: [own, other]) { $0 == vim.id ? "claude" : nil }
        XCTAssertEqual(agents.map(\.title), ["vim", "logs"], "every window's terminals, with or without an agent")
        XCTAssertEqual(agents.map(\.agent), ["claude", nil])
    }

    /// What the old refresh did: replace each row by the tab or pane row
    /// with the same terminal.
    func testMatchingByTerminalTurnedAWorkspaceRowIntoAPaneRow() {
        let store = TestStore()
        store.addWorkspace(customName: "api").add(TestTab(leaf: FakeLeaf("vim")))
        let rows = CommandPalette.workspaces(in: store)
        let byTerminal = Dictionary(uniqueKeysWithValues: CommandPalette.items(in: store).map { ($0.terminal, $0) })
        XCTAssertEqual(rows.compactMap { byTerminal[$0.terminal] }.map(\.title), ["vim"])
        XCTAssertEqual(CommandPalette.refreshed(rows, with: CommandPalette.current(for: .workspaces, in: store, all: [store])).map(\.title), ["api"])
    }

    func testRefreshingKeepsOrderUpdatesAndDrops() {
        var a = item("a"), b = item("b")
        let c = item("c"), d = item("d")
        let rows = [a, b, c]
        a.title = "a2"
        b.subtitle = "moved"
        XCTAssertEqual(CommandPalette.refreshed(rows, with: [d, b, a]), [a, b])
    }

    private func item(_ title: String, location: String = "") -> Item {
        let terminal = UUID()
        return Item(terminal: terminal, terminals: [terminal], title: title, subtitle: "", location: location)
    }
}

@MainActor
final class CommandPaletteViewTests: XCTestCase {
    private func items(_ count: Int) -> [CommandPalette.Item] {
        (0..<count).map { index in
            let terminal = UUID()
            return CommandPalette.Item(terminal: terminal, terminals: [terminal], title: "\(index)", subtitle: "")
        }
    }

    private func type(_ text: String, in palette: CommandPaletteView) throws {
        func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ([$0 as? NSTextField].compactMap { $0 }.filter(\.isEditable)) + fields(in: $0) }
        }
        let field = try XCTUnwrap(fields(in: palette).first)
        field.stringValue = text
        palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    func testASearchSelectsItsBestMatchOverTheTerminalInView() throws {
        var items = items(2)
        items[0].title = "apiary"
        items[1].title = "api"
        let (current, api) = (items[0], items[1])
        let palette = CommandPaletteView(.workspaces, items: items, current: current.terminal, agentIndicator: { _ in nil })
        try type("api", in: palette)
        XCTAssertEqual(palette.selectedTerminal, api.terminal, "the terminal in view matches too, but less well")
        try type("", in: palette)
        XCTAssertEqual(palette.selectedTerminal, current.terminal)
    }

    func testStartsOnTheTerminalInViewSoSteppingOnceGoesToTheNext() {
        let items = items(3)
        let palette = CommandPaletteView(.agents, items: items, current: items[0].terminal, agentIndicator: { _ in nil })
        XCTAssertEqual(palette.selectedTerminal, items[0].terminal)
        palette.selectNext()
        XCTAssertEqual(palette.selectedTerminal, items[1].terminal)
    }

    func testStartsOnNothingWhenTheTerminalInViewIsNotListed() {
        let items = items(3)
        let palette = CommandPaletteView(.agents, items: items, current: UUID(), agentIndicator: { _ in nil })
        XCTAssertNil(palette.selectedTerminal)
        palette.selectNext()
        XCTAssertEqual(palette.selectedTerminal, items[0].terminal)
    }

    func testItemsFollowOtherWindowsWithoutMovingTheSelection() {
        let items = items(3)
        var current = Dictionary(uniqueKeysWithValues: items.map { ($0.terminal, $0) })
        let palette = CommandPaletteView(.workspaces, items: items, current: items[0].terminal, agentIndicator: { _ in nil })
        palette.selectNext()
        XCTAssertEqual(palette.selectedTerminal, items[1].terminal)

        current[items[2].terminal] = nil
        current[items[1].terminal]?.location = "Tab 1"
        palette.updateItems(Array(current.values))
        XCTAssertEqual(palette.selectedTerminal, items[1].terminal, "still on its item")

        current[items[1].terminal] = nil
        palette.updateItems(Array(current.values))
        XCTAssertEqual(palette.selectedTerminal, items[0].terminal, "back on the terminal in view")
    }

    func testLettingGoOfCommandWithNothingSelectedEndsTheStep() throws {
        let items = items(3)
        let palette = CommandPaletteView(.workspaces, items: items, current: items[0].terminal, agentIndicator: { _ in nil })
        var chosen: [CommandPalette.Item] = []
        palette.onChoose = { chosen.append($0) }
        palette.modifierFlags = { .command }
        palette.selectNext()
        try type("no such thing", in: palette)
        palette.modifiersChanged(to: [])
        try type("", in: palette)
        palette.modifiersChanged(to: .shift)
        XCTAssertEqual(chosen, [])
    }

    func testLettingGoOfCommandChoosesTheStep() {
        let items = items(3)
        let palette = CommandPaletteView(.workspaces, items: items, current: items[0].terminal, agentIndicator: { _ in nil })
        var chosen: [CommandPalette.Item] = []
        palette.onChoose = { chosen.append($0) }
        palette.modifierFlags = { .command }
        palette.selectNext()
        palette.modifiersChanged(to: .command)
        XCTAssertEqual(chosen, [])
        palette.modifiersChanged(to: [])
        palette.modifiersChanged(to: [])
        XCTAssertEqual(chosen, [items[1]])
    }
}
