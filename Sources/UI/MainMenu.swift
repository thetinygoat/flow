import AppKit

/// The menu bar. Items without a target go to the responder chain, which
/// ends at the app delegate that implements `Actions`.
@MainActor
struct MainMenu {
    /// What the app delegate does for its items.
    struct Actions {
        var about: Selector
        /// Sent to the updater.
        var checkForUpdates: Selector
        var settings: Selector
        var reloadConfig: Selector
        var secureKeyboardEntry: Selector
        var newWindow: Selector
        var newWorkspace: Selector
        var newTab: Selector
        var closePane: Selector
        var closeTab: Selector
        var splitRight: Selector
        var splitDown: Selector
        var showWorkspaces: Selector
        var showAgents: Selector
        var previousWorkspace: Selector
        var nextWorkspace: Selector
        var renameWorkspace: Selector
        var selectWorkspace: Selector
        var selectTab: Selector

        /// Commands on the front terminal window, or the last one used when
        /// another window is in front. Find, font size and zoom go to the
        /// terminal itself, so AppKit already greys them out without one.
        var needingTerminalWindow: Set<Selector> { [splitRight, splitDown, previousWorkspace, nextWorkspace] }
        /// Commands only for a terminal window that is the key window, such as
        /// the palettes, which open in it.
        var needingKeyTerminalWindow: Set<Selector> { [renameWorkspace, showWorkspaces, showAgents] }
        /// Close a pane or tab of a terminal window, or close the key window
        /// when it is another one, such as Settings.
        var closing: Set<Selector> { [closePane, closeTab] }

        /// What Flow has open when a menu item is checked.
        struct Windows {
            var terminalWindows: Int
            var keyIsTerminalWindow: Bool
            /// Any window, such as Settings or About.
            var hasKeyWindow: Bool
            var keyHasSelectedWorkspace: Bool
        }

        /// Whether one of the delegate's commands can act. Commands it
        /// doesn't know are left enabled.
        func isEnabled(_ action: Selector, with windows: Windows) -> Bool {
            if action == renameWorkspace { return windows.keyIsTerminalWindow && windows.keyHasSelectedWorkspace }
            if needingKeyTerminalWindow.contains(action) { return windows.keyIsTerminalWindow }
            if needingTerminalWindow.contains(action) { return windows.terminalWindows > 0 }
            if closing.contains(action) { return windows.terminalWindows > 0 || windows.hasKeyWindow }
            return true
        }
    }

    let menu = NSMenu()
    let workspaceMenu: WorkspaceMenu
    let servicesMenu = NSMenu(title: "Services")
    let windowMenu = NSMenu(title: "Window")
    /// The items whose key Settings can change, with their `keybind` action.
    private(set) var changeableItems: [(item: NSMenuItem, action: String)] = []

    /// `target` gets the workspace menu's own items.
    init(actions: Actions, target: AnyObject, updater: AnyObject, workspaceContents: @escaping () -> WorkspaceMenu.Contents?) {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Flow", action: actions.about, keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates…", action: actions.checkForUpdates, keyEquivalent: "").target = updater
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: actions.settings, keyEquivalent: ",")
        appMenu.addItem(withTitle: "Reload Configuration", action: actions.reloadConfig, keyEquivalent: ",", modifiers: [.command, .shift])
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Secure Keyboard Entry", action: actions.secureKeyboardEntry, keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(submenu: servicesMenu, title: "Services")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Flow", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h", modifiers: [.command, .option])
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Flow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(submenu: appMenu, title: "Flow")

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New Window", action: actions.newWindow, keyEquivalent: "n", modifiers: [.command, .shift])
        fileMenu.addItem(withTitle: "New Workspace", action: actions.newWorkspace, keyEquivalent: "n")
        fileMenu.addItem(withTitle: "New Tab", action: actions.newTab, keyEquivalent: "t")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close", action: actions.closePane, keyEquivalent: "w")
        fileMenu.addItem(withTitle: "Close Tab", action: actions.closeTab, keyEquivalent: "w", modifiers: [.command, .option])
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w", modifiers: [.command, .shift])
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Split Right", action: actions.splitRight, keyEquivalent: "d")
        fileMenu.addItem(withTitle: "Split Down", action: actions.splitDown, keyEquivalent: "d", modifiers: [.command, .shift])
        menu.addItem(submenu: fileMenu, title: "File")

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let findMenu = NSMenu(title: "Find")
        findMenu.addItem(withTitle: "Find…", action: #selector(TerminalSurfaceView.findInScrollback(_:)), keyEquivalent: "f")
        findMenu.addItem(withTitle: "Find Next", action: #selector(TerminalSurfaceView.findNext(_:)), keyEquivalent: "g")
        findMenu.addItem(
            withTitle: "Find Previous", action: #selector(TerminalSurfaceView.findPrevious(_:)), keyEquivalent: "g", modifiers: [.command, .shift])
        findMenu.addItem(withTitle: "Use Selection for Find", action: #selector(TerminalSurfaceView.useSelectionForFind(_:)), keyEquivalent: "e")
        editMenu.addItem(submenu: findMenu, title: "Find")
        menu.addItem(submenu: editMenu, title: "Edit")

        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Increase Font Size", action: #selector(TerminalSurfaceView.increaseFontSize(_:)), keyEquivalent: "=")
        viewMenu.addItem(withTitle: "Decrease Font Size", action: #selector(TerminalSurfaceView.decreaseFontSize(_:)), keyEquivalent: "-")
        viewMenu.addItem(withTitle: "Reset Font Size", action: #selector(TerminalSurfaceView.resetFontSize(_:)), keyEquivalent: "0")
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            withTitle: "Zoom Split", action: #selector(TerminalSurfaceView.toggleSplitZoom(_:)), keyEquivalent: "\r", modifiers: [.command, .shift])
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Toggle Sidebar", action: #selector(MainWindowController.toggleWorkspaceSidebar(_:)), keyEquivalent: "b")
        changeableItems += [
            (viewMenu.addItem(withTitle: "Go to Workspace", action: actions.showWorkspaces, keyEquivalent: ""), "toggle_workspace_palette"),
            (viewMenu.addItem(withTitle: "Go to Agent", action: actions.showAgents, keyEquivalent: ""), "toggle_agent_palette"),
        ]
        viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f", modifiers: [.command, .control])
        menu.addItem(submenu: viewMenu, title: "View")

        // Ghostty's previous/next tab bindings switch workspaces; plain ⌘[ and ⌘]
        // belong to split navigation.
        let previousWorkspaceItem = NSMenuItem(title: "Previous Workspace", action: actions.previousWorkspace, keyEquivalent: "[")
        previousWorkspaceItem.keyEquivalentModifierMask = [.command, .shift]
        let nextWorkspaceItem = NSMenuItem(title: "Next Workspace", action: actions.nextWorkspace, keyEquivalent: "]")
        nextWorkspaceItem.keyEquivalentModifierMask = [.command, .shift]
        let renameItem = NSMenuItem(title: "Rename Workspace", action: actions.renameWorkspace, keyEquivalent: "")
        changeableItems.append((renameItem, "rename_workspace"))
        workspaceMenu = WorkspaceMenu(
            title: "Workspace",
            fixedItems: [previousWorkspaceItem, nextWorkspaceItem, .separator(), renameItem],
            target: target,
            selectWorkspace: actions.selectWorkspace,
            selectTab: actions.selectTab)
        workspaceMenu.contents = workspaceContents
        menu.addItem(submenu: workspaceMenu.menu, title: "Workspace")

        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        menu.addItem(submenu: windowMenu, title: "Window")
    }
}

extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }

    @discardableResult
    func addItem(withTitle title: String, action: Selector?, keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
