import AppKit

class TerminalWindow: NSWindow {
  // Selection survives loss of key status and temporary focus in a sheet.
  private weak var selectedTerminal: TerminalView?

  func terminalDidAppear(_ terminal: TerminalView) {
    if selectedTerminal == nil || firstResponder === terminal { select(terminal) }
  }

  func select(_ terminal: TerminalView) {
    guard terminal.presentingWindow === self, terminal.surface != nil else { return }
    selectedTerminal = terminal
    updateTitle(from: terminal)
  }

  func updateTitle(from terminal: TerminalView) {
    guard selectedTerminal === terminal, terminal.presentingWindow === self else { return }
    title = terminal.displayTitle
    subtitle = terminal.statuses.subtitle
  }

  func deselect(_ terminal: TerminalView) {
    guard selectedTerminal === terminal else { return }
    selectedTerminal = nil
    if let contentView, let next = visibleTerminal(in: contentView, excluding: terminal) {
      select(next)
    } else if terminal.surface == nil {
      title = TerminalView.defaultTitle
      subtitle = ""
    }
  }

  private func visibleTerminal(in view: NSView, excluding old: TerminalView) -> TerminalView? {
    guard !view.isHidden else { return nil }
    if let terminal = view as? TerminalView {
      return terminal !== old && terminal.surface != nil ? terminal : nil
    }
    for child in view.subviews {
      if let terminal = visibleTerminal(in: child, excluding: old) { return terminal }
    }
    return nil
  }
}
