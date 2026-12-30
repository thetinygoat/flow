import AppKit

@MainActor
enum KeyboardShortcuts {
  struct Shortcut {
    let title: String
    let key: String
    let action: Selector
  }

  static let all: [(String, [Shortcut])] = [
    (
      "Flow",
      [
        Shortcut(title: "Hide Flow", key: "h", action: #selector(NSApplication.hide(_:))),
        Shortcut(title: "Quit Flow", key: "q", action: #selector(NSApplication.terminate(_:))),
      ]
    ),
    (
      "Edit",
      [
        Shortcut(title: "Copy", key: "c", action: #selector(TerminalInputView.copy(_:))),
        Shortcut(title: "Paste", key: "v", action: #selector(TerminalInputView.paste(_:))),
      ]
    ),
    (
      "Window",
      [
        Shortcut(title: "Minimize", key: "m", action: #selector(NSWindow.performMiniaturize(_:))),
        Shortcut(title: "Close", key: "w", action: #selector(NSWindow.performClose(_:))),
      ]
    ),
  ]

  static func menu() -> NSMenu {
    let bar = NSMenu()
    for (title, shortcuts) in all {
      let menu = NSMenu(title: title)
      for shortcut in shortcuts {
        menu.addItem(
          withTitle: shortcut.title, action: shortcut.action, keyEquivalent: shortcut.key)
      }
      let item = NSMenuItem()
      item.submenu = menu
      bar.addItem(item)
    }
    return bar
  }
}
