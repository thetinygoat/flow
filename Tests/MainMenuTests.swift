import AppKit
import XCTest

/// The menu and the Keyboard Shortcuts window must list the same keys.
@MainActor
final class MainMenuTests: XCTestCase {
    private static let placeholder = NSSelectorFromString("placeholder:")
    private let actions = MainMenu.Actions(
        about: placeholder, checkForUpdates: placeholder, settings: placeholder, reloadConfig: placeholder, secureKeyboardEntry: placeholder,
        newWindow: NSSelectorFromString("newWindow"), newWorkspace: placeholder, newTab: placeholder,
        closePane: NSSelectorFromString("closePane"), closeTab: NSSelectorFromString("closeTab"),
        splitRight: NSSelectorFromString("splitRight"), splitDown: NSSelectorFromString("splitDown"),
        showWorkspaces: NSSelectorFromString("showWorkspaces"), showAgents: NSSelectorFromString("showAgents"),
        previousWorkspace: NSSelectorFromString("previousWorkspace"), nextWorkspace: NSSelectorFromString("nextWorkspace"),
        renameWorkspace: NSSelectorFromString("renameWorkspace"), selectWorkspace: placeholder, selectTab: placeholder)

    /// Standard macOS items, which the window leaves out.
    private let standard: Set = ["Hide Flow", "Hide Others", "Quit Flow", "Copy", "Paste", "Select All", "Minimize"]
    /// Keys the window lists that no menu item has: the Workspace menu's
    /// numbered items exist only with a window, and the palettes take the rest.
    private let notInTheMenu: Set = [
        "Switch workspace", "Last workspace", "Switch tab", "Step up the list, going there on letting go of ⌘",
        "Step down the list, going there on letting go of ⌘",
    ]

    private func menu() -> MainMenu {
        _ = NSApplication.shared
        return MainMenu(actions: actions, target: NSObject(), updater: NSObject()) { nil }
    }

    private func keyedItems(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in (item.submenu.map(keyedItems(in:)) ?? []) + (item.keyEquivalent.isEmpty ? [] : [item]) }
    }

    /// The keycaps the window shows for an item, modifiers in Apple's order.
    private func keys(of item: NSMenuItem) -> [String] {
        let mask = item.keyEquivalentModifierMask
        let modifiers = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].compactMap { flag, symbol in
            mask.contains(flag) ? symbol : nil
        }
        let key = ["\r": "↩"][item.keyEquivalent] ?? item.keyEquivalent.uppercased()
        return modifiers + [key]
    }

    func testEveryMenuShortcutIsInTheShortcutsWindow() {
        let listed = Set(KeyboardShortcuts.all.flatMap(\.shortcuts).map(\.keys))
        for item in keyedItems(in: menu().menu) where !standard.contains(item.title) {
            XCTAssertTrue(listed.contains(keys(of: item)), "\(item.title) (\(keys(of: item).joined())) is not in KeyboardShortcuts.all")
        }
    }

    func testEveryListedShortcutIsInTheMenu() {
        let menu = menu()
        let inMenu = Set(keyedItems(in: menu.menu).map(keys(of:)))
        let changeable = Set(menu.changeableItems.map(\.action))
        for shortcut in KeyboardShortcuts.all.flatMap(\.shortcuts) where !notInTheMenu.contains(shortcut.title) {
            if let action = shortcut.action {
                XCTAssertTrue(changeable.contains(action), "\(shortcut.title): no menu item runs \(action)")
            } else {
                XCTAssertTrue(inMenu.contains(shortcut.keys), "\(shortcut.title) (\(shortcut.keys.joined())) has no menu item with those keys")
            }
        }
    }

    func testTheChangeableItemsAreTheCommandsSettingsCanChange() {
        XCTAssertEqual(Set(menu().changeableItems.map(\.action)), Set(KeyboardShortcuts.changeable.map(\.action)))
    }

    func testEachWindowCommandIsCheckedForTheWindowItUses() {
        func names(_ selectors: Set<Selector>) -> Set<String> { Set(selectors.map(NSStringFromSelector)) }
        XCTAssertEqual(names(actions.needingTerminalWindow), ["splitRight", "splitDown", "previousWorkspace", "nextWorkspace"])
        XCTAssertEqual(names(actions.needingKeyTerminalWindow), ["renameWorkspace", "showWorkspaces", "showAgents"])
        XCTAssertEqual(names(actions.closing), ["closePane", "closeTab"], "⌘W also closes Settings or About when in front")
        let all = [actions.needingTerminalWindow, actions.needingKeyTerminalWindow, actions.closing]
        XCTAssertEqual(all.map(\.count).reduce(0, +), Set(all.joined()).count, "each command in one set")
    }
}
