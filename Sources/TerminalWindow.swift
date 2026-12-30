import AppKit

class TerminalWindow: NSWindow {
  // Selection survives loss of key status and temporary focus in a sheet.
  private(set) weak var selectedTerminal: TerminalView? {
    didSet {
      if oldValue !== selectedTerminal { panes?.selectionChanged() }
    }
  }
  private(set) var panes: PaneCanvas?

  func install(_ canvas: PaneCanvas) {
    panes = canvas
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    titlebarSeparatorStyle = .none
    styleMask.insert(.fullSizeContentView)
    tabbingMode = .disallowed
    isRestorable = false
    appearance = WindowMaterial.appearance(for: canvas.material.color)
    contentView = canvas
    // A behind-window material can order the content above AppKit's controls.
    // Raise their existing container only when the two views are siblings.
    if let holder = standardWindowButton(.closeButton)?.superview?.superview,
      let parent = canvas.superview, holder.superview === parent
    {
      parent.addSubview(holder, positioned: .above, relativeTo: canvas)
    }
    alignWindowButtons()
  }

  // Keep the native controls together, including the screen-sharing indicator.
  // Use system placement if AppKit removes the private height property.
  func alignWindowButtons(fullScreen: Bool = false) {
    guard let frameView = contentView?.superview,
      frameView.responds(to: NSSelectorFromString("setCustomTitlebarHeight:"))
    else { return }
    frameView.setValue(fullScreen ? -1 : ChromeMetrics.windowHeader, forKey: "customTitlebarHeight")
    frameView.layoutSubtreeIfNeeded()
    let buttons = [ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
      standardWindowButton($0)
    }
    let group = buttons.first?.superview
    group?.layoutSubtreeIfNeeded()
    // AppKit resets individual frames on resize. The group offset survives it.
    // macOS 27 exposes this as stoplightOffset on the window's frame view.
    if let close = buttons.first, let canvas = panes,
      let key = ["standardWindowButtonGroupOffset", "stoplightOffset"].first(where: {
        frameView.responds(to: NSSelectorFromString($0))
          && frameView.responds(
            to: NSSelectorFromString("set" + $0.prefix(1).uppercased() + $0.dropFirst() + ":"))
      }), let value = frameView.value(forKey: key) as? NSValue
    {
      let center = close.convert(close.bounds, to: canvas).midX
      let x = fullScreen ? 0 : value.pointValue.x + ChromeMetrics.closeButtonCenterX - center
      frameView.setValue(NSValue(point: NSPoint(x: x, y: 0)), forKey: key)
      frameView.layoutSubtreeIfNeeded()
    }
    group?.updateTrackingAreas()
    buttons.forEach { $0.updateTrackingAreas() }
    panes?.needsLayout = true
  }

  @objc func showKeyboardShortcuts(_ sender: Any?) {
    KeyboardShortcuts.show(in: self)
  }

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
