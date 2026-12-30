import AppKit

@MainActor
enum KeyboardShortcuts {
  private static let helpTitle = "Keyboard Shortcuts"
  struct Shortcut {
    let title: String
    let key: String
    let action: Selector
    var modifiers: NSEvent.ModifierFlags = .command
    var binding: String?

    var displayKey: String {
      let glyphs = ["\r": "↩", "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→"]
      return (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
        + (modifiers.contains(.shift) ? "⇧" : "") + "⌘" + (glyphs[key] ?? key.uppercased())
    }
  }

  enum PaneAction: String, CaseIterable {
    case best = "new_split:auto"
    case right = "new_split:right"
    case down = "new_split:down"
    case zoom = "toggle_split_zoom"
    case close = "close_surface"

    var symbol: String {
      switch self {
      case .best: "plus"
      case .right: "rectangle.split.2x1"
      case .down: "rectangle.split.1x2"
      case .zoom: "arrow.up.left.and.arrow.down.right"
      case .close: "xmark"
      }
    }

    var title: String {
      switch self {
      case .best: "Split Best Fit"
      case .right: "Split Right"
      case .down: "Split Down"
      case .zoom: "Zoom Pane"
      case .close: "Close Pane"
      }
    }

    var shortcut: Shortcut {
      let key =
        switch self {
        case .best, .zoom: "\r"
        case .right, .down: "d"
        case .close: "w"
        }
      return Shortcut(
        title: title, key: key, action: #selector(TerminalInputView.runBinding(_:)),
        modifiers: self == .zoom || self == .down ? [.command, .shift] : .command, binding: rawValue
      )
    }
  }

  private static var paneShortcuts: [Shortcut] {
    let run = #selector(TerminalInputView.runBinding(_:))
    var shortcuts = PaneAction.allCases.map(\.shortcut)
    shortcuts += [
      Shortcut(title: "Previous Pane", key: "[", action: run, binding: "goto_split:previous"),
      Shortcut(title: "Next Pane", key: "]", action: run, binding: "goto_split:next"),
      Shortcut(
        title: "Equalize Panes", key: "=", action: run, modifiers: [.command, .control],
        binding: "equalize_splits"),
    ]
    for (direction, key) in [
      ("left", "\u{F702}"), ("right", "\u{F703}"), ("up", "\u{F700}"), ("down", "\u{F701}"),
    ] {
      shortcuts.append(
        Shortcut(
          title: "Focus Pane \(direction.capitalized)", key: key, action: run,
          modifiers: [.command, .option], binding: "goto_split:\(direction)"))
      shortcuts.append(
        Shortcut(
          title: "Resize Pane \(direction.capitalized)", key: key, action: run,
          modifiers: [.command, .control], binding: "resize_split:\(direction),10"))
    }
    return shortcuts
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
    ("Pane", paneShortcuts),
    (
      "Window",
      [
        Shortcut(title: "Minimize", key: "m", action: #selector(NSWindow.performMiniaturize(_:))),
        Shortcut(
          title: "Close Window", key: "w", action: #selector(NSWindow.performClose(_:)),
          modifiers: [.command, .shift]),
        Shortcut(
          title: "Toggle Full Screen", key: "f", action: #selector(NSWindow.toggleFullScreen(_:)),
          modifiers: [.command, .control]),
      ]
    ),
  ]

  static func menu() -> NSMenu {
    let bar = NSMenu()
    for (title, shortcuts) in all {
      let menu = NSMenu(title: title)
      for shortcut in shortcuts {
        let entry = menu.addItem(
          withTitle: shortcut.title, action: shortcut.action, keyEquivalent: shortcut.key)
        entry.keyEquivalentModifierMask = shortcut.modifiers
        entry.representedObject = shortcut.binding
      }
      let item = NSMenuItem()
      item.submenu = menu
      bar.addItem(item)
    }
    let help = NSMenu(title: "Help")
    help.addItem(
      withTitle: helpTitle, action: #selector(TerminalWindow.showKeyboardShortcuts(_:)),
      keyEquivalent: "")
    bar.addItem(withTitle: help.title, action: nil, keyEquivalent: "").submenu = help
    return bar
  }

  static func show(in window: NSWindow) {
    let alert = NSAlert()
    alert.messageText = helpTitle
    let columns = NSStackView()
    columns.alignment = .top
    columns.spacing = 28
    for sections in [all.filter { $0.0 != "Pane" }, all.filter { $0.0 == "Pane" }] {
      let grid = NSGridView()
      grid.rowSpacing = 4
      grid.columnSpacing = 18
      for (section, keys) in sections {
        let heading = NSTextField(labelWithString: section)
        heading.font = .boldSystemFont(ofSize: 13)
        grid.addRow(with: [heading, NSGridCell.emptyContentView])
        for item in keys {
          let key = NSTextField(labelWithString: item.displayKey)
          key.alignment = .right
          key.textColor = .secondaryLabelColor
          grid.addRow(with: [NSTextField(labelWithString: item.title), key])
        }
      }
      columns.addArrangedSubview(grid)
    }
    columns.frame.size = columns.fittingSize
    alert.accessoryView = columns
    alert.addButton(withTitle: "Done")
    alert.beginSheetModal(for: window)
  }
}

extension TerminalInputView {
  @objc func runBinding(_ item: NSMenuItem) {
    if let binding = item.representedObject as? String { perform(binding) }
  }
}
